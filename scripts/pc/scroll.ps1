<#
.SYNOPSIS
  PDF を HDMI 側のディスプレイに1ページ目で表示してスタンバイし、Enter で一定間隔の自動スクロールを始める
  （CaptureSession の自動撮影と組み合わせて使う）

.DESCRIPTION
  1. -Pdf の PDF を Acrobat で開く（1ページ目・ページ全体を表示。開く指定は Acrobat の /A オプション）
  2. Acrobat のウィンドウを HDMI 側のディスプレイへ移して最大化する（-FullScreen でフルスクリーンにもする）
  3. スタンバイ：表示を目で確かめて、Enter を待つ。Enter を押すのと同時に、Mac 側の自動撮影を開始する
  4. 開始待ち（StartDelay）のあと、Acrobat を前面にして、Interval 秒ごとに PageDown を送る

  「単一ページ」表示は、Acrobat にコマンドラインの指定が無く、このスクリプトでは設定できない。
  スタンバイの前に、Acrobat で手動で「表示 > ページ表示 > 単一ページ表示」にしておく。
  -Pdf を指定するとページ数から回数（ページ数 - 1）を自動で求める。-Count を指定すると手入力の回数を使う。
  Windows PowerShell 5.1（標準の powershell.exe）用。PowerShell 7 ではページ数の取得が動かない。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scroll.ps1 -Pdf "C:\work\sample.pdf" -Interval 5
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scroll.ps1 -Pdf "C:\work\sample.pdf" -Display 2 -FullScreen
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scroll.ps1 -Count 49 -NoOpen
#>
param(
    [string]$Pdf,                 # PDF のフルパス（開く・ページ数の自動取得に使う）
    [int]$Count = -1,             # PageDown の回数 N。指定すると自動取得しない
    [double]$Interval = 5,        # スクロール間隔 T（秒）
    [int]$StartDelay = 10,        # Enter のあと、最初の PageDown までの待ち時間 D（秒）
    [int]$Display = 0,            # PDF を表示するディスプレイ（1 始まり。0 = メイン以外があればその最初、なければメイン）
    [switch]$FullScreen,          # 表示したあと、Ctrl+L でフルスクリーンにする
    [switch]$NoOpen,              # PDF を開かない・ウィンドウも動かさない（すでに表示を整えてある場合）
    [switch]$NoStandby            # スタンバイ（Enter 待ち）をしない
)

if ($Interval -lt 0.5) { Write-Error "-Interval は 0.5 以上にしてください"; exit 1 }
if ($StartDelay -lt 0) { Write-Error "-StartDelay は 0 以上にしてください"; exit 1 }

# ---------------------------------------------------------------- ページ数
if ($Count -lt 0) {
    if (-not $Pdf) { Write-Error "-Pdf か -Count のどちらかを指定してください"; exit 1 }
    try {
        Add-Type -AssemblyName System.Runtime.WindowsRuntime
        $null = [Windows.Storage.StorageFile, Windows.Storage, ContentType=WindowsRuntime]
        $null = [Windows.Data.Pdf.PdfDocument, Windows.Data.Pdf, ContentType=WindowsRuntime]

        $asTask = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {
            $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and
            $_.GetParameters()[0].ParameterType.Name -eq 'IAsyncOperation`1' })[0]

        function Await($op, $type) {
            $t = $asTask.MakeGenericMethod($type).Invoke($null, @($op))
            $t.Wait(-1) | Out-Null
            $t.Result
        }

        $full  = (Resolve-Path $Pdf).Path
        $file  = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync($full)) ([Windows.Storage.StorageFile])
        $doc   = Await ([Windows.Data.Pdf.PdfDocument]::LoadFromFileAsync($file)) ([Windows.Data.Pdf.PdfDocument])
        $pages = $doc.PageCount
        $Count = $pages - 1
        Write-Host "ページ数: $pages"
    } catch {
        Write-Error "ページ数を取得できません。-Count を指定してください: $_"
        exit 1
    }
}

$total = [int]($StartDelay + $Count * $Interval)
Write-Host "PageDown 回数: $Count / 間隔: $Interval 秒 / 開始待ち: $StartDelay 秒 / 所要時間の目安: $total 秒"
Write-Host "Mac 側の撮影枚数は $($Count + 1) 枚（予定枚数に設定する）"

# ---------------------------------------------------------------- 部品
function Find-AcrobatExe {
    foreach ($name in 'Acrobat.exe', 'AcroRd32.exe') {
        foreach ($root in 'HKLM:\SOFTWARE', 'HKLM:\SOFTWARE\WOW6432Node', 'HKCU:\SOFTWARE') {
            $key = "$root\Microsoft\Windows\CurrentVersion\App Paths\$name"
            $path = (Get-ItemProperty -Path $key -ErrorAction SilentlyContinue).'(default)'
            if ($path -and (Test-Path $path)) { return $path }
        }
    }
    return $null
}

# Acrobat のウィンドウを持つプロセスを探す。titleHint があれば、ウィンドウのタイトルに含まれるものだけ
function Find-AcrobatWindow([string]$titleHint, [int]$timeoutSec) {
    $limit = (Get-Date).AddSeconds($timeoutSec)
    while ((Get-Date) -lt $limit) {
        $hit = Get-Process -ErrorAction SilentlyContinue | Where-Object {
            ($_.ProcessName -eq 'Acrobat' -or $_.ProcessName -eq 'AcroRd32') -and $_.MainWindowHandle -ne 0 -and
            ((-not $titleHint) -or $_.MainWindowTitle.Contains($titleHint)) } | Select-Object -First 1
        if ($hit) { return $hit }
        Start-Sleep -Milliseconds 500
    }
    return $null
}

function Get-TargetScreen([int]$index) {
    Add-Type -AssemblyName System.Windows.Forms
    $screens = @([System.Windows.Forms.Screen]::AllScreens)
    for ($i = 0; $i -lt $screens.Count; $i++) {
        $s = $screens[$i]
        $mark = ""
        if ($s.Primary) { $mark = "（メイン）" }
        Write-Host ("  ディスプレイ {0}: {1} x {2}{3}" -f ($i + 1), $s.Bounds.Width, $s.Bounds.Height, $mark)
    }
    if ($index -ge 1 -and $index -le $screens.Count) { return $screens[$index - 1] }
    $other = $screens | Where-Object { -not $_.Primary } | Select-Object -First 1
    if ($other) { return $other }
    return $screens[0]
}

# ウィンドウを、指定のディスプレイ上に置いて最大化する（最大化は、置いたディスプレイで行われる）
function Move-WindowToScreen($proc, $screen) {
    if (-not ('Win32Window' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
public static class Win32Window {
    [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr h, IntPtr after, int x, int y, int cx, int cy, uint flags);
    [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr h);
}
"@
    }
    $h = $proc.MainWindowHandle
    $b = $screen.Bounds
    [void][Win32Window]::ShowWindow($h, 9)                                                   # SW_RESTORE
    [void][Win32Window]::SetWindowPos($h, [IntPtr]::Zero, $b.X + 100, $b.Y + 100, 800, 600, 0x44)   # SWP_NOZORDER | SWP_SHOWWINDOW
    [void][Win32Window]::ShowWindow($h, 3)                                                   # SW_MAXIMIZE
    [void][Win32Window]::SetForegroundWindow($h)
}

# ---------------------------------------------------------------- PDF を開いて、HDMI 側に表示する
$ws = New-Object -ComObject WScript.Shell
$acro = $null
if (-not $NoOpen) {
    if (-not $Pdf) {
        Write-Warning "-Pdf が無いので、PDF は開きません。Acrobat で1ページ目を表示しておいてください。"
    } else {
        $full = (Resolve-Path $Pdf).Path
        $exe = Find-AcrobatExe
        Write-Host "PDF を開きます: $full"
        try {
            if ($exe) {
                # /A：開くときの指定。1ページ目、ページ全体を表示、しおり・サムネイルのパネルは閉じる
                Start-Process -FilePath $exe -ArgumentList @('/A', '"page=1&view=Fit&pagemode=none&navpanes=0"', ('"' + $full + '"'))
            } else {
                Write-Warning "Acrobat の場所が分からないので、既定のアプリで開きます（ページ全体の表示は自動では設定できません）。"
                Start-Process -FilePath $full
            }
        } catch {
            Write-Warning "PDF を開けませんでした。手で開いてください: $_"
        }

        $acro = Find-AcrobatWindow ([IO.Path]::GetFileNameWithoutExtension($full)) 30
        if (-not $acro) {
            Write-Warning "Acrobat のウィンドウが見つかりません。手で、HDMI 側のディスプレイに1ページ目を表示してください。"
        } else {
            try {
                Write-Host "ディスプレイ:"
                $screen = Get-TargetScreen $Display
                Move-WindowToScreen $acro $screen
                if ($FullScreen) {
                    Start-Sleep -Seconds 1
                    $ws.SendKeys("^l")      # Ctrl+L：フルスクリーン（ツールバーが消える）
                }
            } catch {
                Write-Warning "ウィンドウを移動できません（制約付き言語モードなど）。手で、HDMI 側のディスプレイへ移してください: $_"
            }
        }
    }
} else {
    $acro = Find-AcrobatWindow "" 3
}

# ---------------------------------------------------------------- スタンバイ
if (-not $NoStandby) {
    Write-Host ""
    Write-Host "=== スタンバイ ==="
    Write-Host "1. HDMI 側のディスプレイに、1ページ目が表示されていることを確認する"
    Write-Host "2. Acrobat が「単一ページ」＋「ページ全体を表示」になっていることを確認する"
    Write-Host "   （単一ページ表示は、このスクリプトでは設定できない。違えば、手で直す）"
    Write-Host "3. Mac 側で、予定枚数 $($Count + 1) 枚でセッションを開始し、プレビューに1ページ目が映っていることを確認する"
    Write-Host "4. Mac 側の「自動撮影 開始」を押せる状態にして、この画面で Enter を押す（Enter と同時に Mac 側を開始する）"
    [void](Read-Host "Enter で開始（中止: Ctrl + C）")
}

# ---------------------------------------------------------------- カウントダウン
# 目標の経過秒（Enter を 0 とする）まで、残りを進捗バーと秒数で表示して待つ。時計は Stopwatch で、ずれが積もらない。
function Wait-Until($sw, [double]$target, [double]$span, [string]$activity, [string]$status) {
    while ($true) {
        $now = $sw.Elapsed.TotalSeconds
        $remain = $target - $now
        if ($remain -le 0) { break }
        $pct = [int][Math]::Min(100, [Math]::Max(0, (1 - $remain / [Math]::Max($span, 0.001)) * 100))
        Write-Progress -Activity $activity -Status ("{0}  残り {1:N1} 秒  /  経過 {2}" -f $status, $remain, (Format-Clock $now)) -PercentComplete $pct
        Start-Sleep -Milliseconds ([int][Math]::Min(100, [Math]::Max($remain * 1000, 1)))
    }
}
function Format-Clock([double]$t) { $m = [int][Math]::Floor($t / 60); "{0:00}:{1:00.0}" -f $m, ($t - $m * 60) }

# ---------------------------------------------------------------- 自動スクロール
if ($acro) {
    [void]$ws.AppActivate($acro.Id)         # Acrobat を前面にする（キー入力は前面のウィンドウに届く）
} else {
    Write-Host "Acrobat を前面にできません。開始待ちの間に、Acrobat をクリックして前面にしてください。"
}
# 進捗バーの色。Mac 側の「PC 次の PageDown」の青に合わせる。
# 変えるときは、ここの ProgressBackgroundColor（バーの地の色）と ProgressForegroundColor（文字の色）を ConsoleColor の名前で指定する。
$pd = $Host.PrivateData
$oldBg = $null; $oldFg = $null
if ($pd -and $pd.PSObject.Properties['ProgressBackgroundColor']) {
    $oldBg = $pd.ProgressBackgroundColor; $oldFg = $pd.ProgressForegroundColor
    $pd.ProgressBackgroundColor = 'Blue'
    $pd.ProgressForegroundColor = 'White'
}

# Enter を押した時刻を 0 とする。Mac 側の「自動撮影 開始」を押した時刻と同じ。Mac 側の画面にも同じ経過時間が出る。
$sw = [Diagnostics.Stopwatch]::StartNew()
Write-Host "開始（経過 0）。Mac 側の「自動撮影 開始」をいま押す。$StartDelay 秒後に PageDown を始めます。（中止: Ctrl + C）"
for ($i = 1; $i -le $Count; $i++) {
    $at = $StartDelay + ($i - 1) * $Interval            # i 回目の PageDown の経過秒（Mac 側の撮影は、これより T/2 早い）
    $span = if ($i -eq 1) { $StartDelay } else { $Interval }
    Wait-Until $sw $at $span "PC: 次の PageDown ($i / $Count)" "PageDown $i 回目"
    $ws.SendKeys("{PGDN}")        # 前面のウィンドウに送られる
    Write-Host ("PageDown {0} / {1}  経過 {2}" -f $i, $Count, (Format-Clock $sw.Elapsed.TotalSeconds))
}
Write-Progress -Activity "PC: 次の PageDown" -Completed
if ($null -ne $oldBg) { $pd.ProgressBackgroundColor = $oldBg; $pd.ProgressForegroundColor = $oldFg }
Write-Host "完了（経過 $(Format-Clock $sw.Elapsed.TotalSeconds)）。Mac 側が予定枚数まで撮れるのを待つ。"
