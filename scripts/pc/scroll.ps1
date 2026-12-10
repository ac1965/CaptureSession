<#
.SYNOPSIS
  PDF を一定間隔で自動スクロールする（CaptureSession の自動撮影と組み合わせて使う）

.DESCRIPTION
  開始待ち（StartDelay）のあと、Interval 秒ごとに PageDown を送る。
  Acrobat を「単一ページ」＋「ページ全体を表示」にして、1ページ目から始めること。
  -Pdf を指定するとページ数から回数（ページ数 - 1）を自動で求める。-Count を指定すると手入力の回数を使う。
  Windows PowerShell 5.1（標準の powershell.exe）用。PowerShell 7 ではページ数の取得が動かない。

.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scroll.ps1 -Pdf "C:\work\sample.pdf" -Interval 5
.EXAMPLE
  powershell -ExecutionPolicy Bypass -File .\scroll.ps1 -Count 49 -Interval 5 -StartDelay 10
#>
param(
    [string]$Pdf,                 # PDF のフルパス（ページ数の自動取得に使う）
    [int]$Count = -1,             # PageDown の回数 N。指定すると自動取得しない
    [double]$Interval = 5,        # スクロール間隔 T（秒）
    [int]$StartDelay = 10         # 開始前の待ち時間 D（秒）
)

if ($Interval -lt 0.5) { Write-Error "-Interval は 0.5 以上にしてください"; exit 1 }
if ($StartDelay -lt 0) { Write-Error "-StartDelay は 0 以上にしてください"; exit 1 }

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
Write-Host "$StartDelay 秒後に開始します。Acrobat をクリックして前面にしてください。（中止: Ctrl + C）"

$ws = New-Object -ComObject WScript.Shell
Start-Sleep -Seconds $StartDelay
for ($i = 1; $i -le $Count; $i++) {
    $ws.SendKeys("{PGDN}")        # 前面のウィンドウに送られる
    Write-Host "PageDown $i / $Count"
    Start-Sleep -Milliseconds ([int]($Interval * 1000))
}
Write-Host "完了"
