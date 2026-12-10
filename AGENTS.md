# AGENTS.md

CaptureSession（HDMIキャプチャ映像から連番スナップショットを取得するmacOSアプリ）の開発指針です。

- 主題：Python/tkinter から Swift への移行（2026-10-10 に主要部分が完了）
- 拡張：エアギャップ環境のPC画面を、定間隔で自動撮影し、Mac側でOCRする機能（2026-12-10 に追加。設計案には要点を反映済み。構成図は未更新）

## 1. 設計の正本

- [CaptureSession Swift版 設計案](https://claude.ai/code/artifact/b076ba41-d466-4b53-8921-331319e3abcc)（2026-10-10 作成）
- 実装・レビューの前に必ず読むこと。このファイルと設計案が食い違う場合は、設計案を優先する。
- リンク先が開けない場合（共有設定が必要）は、作業を止めて作成者に確認する。推測で補わない。
- 現行のPython実装（`capture_session_gui.py`）は、仕様の参照元だった。色味の確認が済んだ2026-10-10に削除した（GitHub の main に残っている）。
- 設計案に無い変更（第3章の拡張を含む）は、実装前に設計案を更新するか、作成者に確認する。

## 2. 設計案の要点（2026-10-10 時点）

### 置き換え

| 旧 | 新 |
|---|---|
| ffmpeg | AVFoundation（`AVCaptureSession` と `AVCaptureVideoDataOutput`） |
| pyobjc での権限要求 | `AVCaptureDevice.authorizationStatus(for:)` と `requestAccess(for:)` |
| py2app + ad-hoc署名 | Xcodeプロジェクト + ad-hoc署名 |

- Developer ID署名と公証は行わない（無料のDeveloper Programのため。2026-10-10 決定）。

### 構成

画面 → `SessionStore` → `CaptureService` / `DeviceAccess` / `SessionWriter` / `SettingsStore`

- 画面は `SessionStore` だけを呼ぶ。
- `SessionStore` は AVFoundation にもファイルにも依存しない純粋なSwiftにする。

### 現行との互換を保つもの

- 出力先：`session_YYYYMMDD_HHMMSS/capture` と `log`
- ファイル名：`0001_YYYYMMDD_HHMMSS.png`、スキップは `0003_SKIPPED.txt`
- ログ書式：`日時 [INFO/WARN/ERROR] 内容`（`log/capture.log`）
- キーの既定値：キャプチャ=Space、再撮り=r、スキップ=s

### 状態管理

- 状態は `entries: [Entry]`（キャプチャまたはスキップ）の1本だけで持つ。別のカウンタは持たない。
- 再撮りできるのは、末尾のエントリがキャプチャのときだけ。
- 次の連番は「末尾の連番 + 1」で求める。
- 現行コードは、スキップの直後に再撮りすると連番が崩れる（設計案「状態管理の設計」の4手順）。この4手順をそのままテストケースにする。

### 権限・配布

- Info.plist に `NSCameraUsageDescription`、entitlement に `com.apple.security.device.camera` が必要。どちらも、使い始める前に設定されていること。
- マイクの entitlement は付けない案。実機では、付けない構成で動作した。
- Hardened Runtime は有効（ad-hoc署名）。Developer ID署名と公証は、有料のDeveloper Program に加入するまで行わない。

## 3. 拡張計画：定間隔の自動撮影とOCR（提案。設計案には要点を反映済み）

> この章は、2026-12-10 の検討結果の記録です。設計案には、同日に要点（方針・タイミング・未確認事項）の節を追加した。設計案の構成図には、`AutoCaptureScheduler` と `OCRService` がまだ無い。部品を増やすときは、図を更新するか、作成者に確認すること（第1章）。

### 3.1 目的と運用

エアギャップのPCの画面は、HDMI → キャプチャ機器 → Mac の一方向でしか取り出せない。ファイルのコピーやクリップボード、クラウドOCRは使えないため、**撮影した画像をMac側でOCRする**。

```
Windows PC（PDF表示 + 付録Aのスクリプト）
   │ HDMI
   ▼
GV-HUVC/4KV ──USB 3.0──▶ Mac（CaptureSession：定間隔撮影 → PNG保存 → OCR）
```

- PC側は、OS標準の機能（PowerShell）だけで動かす。Pythonは入れられない。手順は付録A。
- PC側とMac側の間に通信経路は無い。タイミングは、運用上の取り決めで合わせる。

### 3.2 方針（案）

- **撮影方式**：現行どおり `AVCaptureVideoDataOutput` のフレームから作る。`AVCapturePhotoOutput` は未確認のため使わない（第5章の4）。
- **OCR**：Vision フレームワーク（`VNRecognizeTextRequest`）を使う。`recognitionLevel = .accurate`、`recognitionLanguages = ["ja-JP", "en-US"]`、`usesLanguageCorrection = true`。ネットワーク通信は行わない。
- **層の分け方**：
  - `SessionStore` は純粋なSwiftのまま保つ。タイマーもOCRも持たせない。
  - 定間隔の起動は、`SessionStore` のキャプチャ操作を呼ぶ別の部品 `AutoCaptureScheduler` に置く（`Sources/CaptureCore/AutoCaptureScheduler.swift`。2026-12-10 に実装し、画面に接続済み）。
  - OCRは、AVFoundationにもファイルにも依存しない入出力にした別の部品（仮称 `OCRService`）に置く。
  - `OCRService` は仮称（未実装）。設計案の命名に合わせて変えること。
- **出力（案）**：
  - OCRテキストは `session_YYYYMMDD_HHMMSS/ocr/0001_YYYYMMDD_HHMMSS.txt` に保存する。
  - `capture` ディレクトリには置かない。スキップ記録（`0003_SKIPPED.txt`）と拡張子が同じで、紛らわしいため。
  - ログには `日時 [INFO] OCR 0001 confidence=0.93` のように、既存の書式で平均信頼度を記録する。
- **互換**：第2章の出力先・ファイル名・ログ書式・キー既定値は変えない。
- **画面側**：自動撮影の開始・停止と、間隔 T・PC側の開始待ち D（秒）の設定を追加した（本窓の「自動撮影」、コントローラ小窓の開始・停止）。手動撮影（Space）、再撮り、スキップは、自動撮影中も使えるようにするか、無効にするかを、設計時に決める（TODO）。

### 3.3 タイミングの合わせ方

PC側が間隔 T 秒ごとに PageDown を送り、Mac側が T 秒ごとに撮影する。両者の時計は同期できないため、**撮影をスクロールの中間（T/2 後）にずらして**、描画待ちとずれの両方に余裕を持たせる。

| 記号 | 意味 | 既定（案） |
|---|---|---|
| T | スクロール・撮影の間隔 | 5 秒 |
| D | PC側の開始待ち（付録Aの `-StartDelay`） | 10 秒 |
| N | PC側の PageDown 回数（付録Aの `-Count`、または自動算出） | ページ数 − 1 |

- Mac側の撮影枚数は **N + 1**（1ページ目 ＋ PageDown 1回ごとに1枚）。
- i 枚目の撮影時刻は、PC側のスクリプトを開始した時刻を 0 として `D + (i − 1) × T − T/2`（i = 1 は D − T/2、i = 2 は D + T/2）。
- 運用では、**PC側のスクリプトを開始するのと同時に、Mac側の自動撮影を開始する**。操作のずれは、T/2（既定で2.5秒）まで許容できる。
- 同期のずれが問題になる場合の代替案（未実装）：Mac側が常にフレームを監視し、「画面が変わった後、変化が止まった」時点で保存する（画像差分方式）。この方式なら、終端（これ以上画面が変わらない）の検知にも使える。

### 3.4 精度を上げる運用

- PCの出力は **4K（3840×2160）に固定**する（本機の最大は4K/30p）。1080pでは、本文10.5ptが約13pxの高さになり、日本語の細かい文字は読みにくい。A4縦をページ全体表示にした4Kでは、約27pxになる（2160px ÷ 11.69インチ ≒ 185ppi からの概算）。
- PDF側の表示設定は付録Aを参照。
- 画像とOCRテキストの両方を保存する（後から別の設定でOCRをやり直せるようにする）。
- 信頼度が低いページだけ、拡大率を上げて撮り直す運用を想定する。
- OCR結果は最終版として扱わない。固有名詞・数値・条番号は目視で確認する。

## 4. 作業ルール

- 確認できない事項は、推測で埋めず、TODO として明記する。
- 実機で確かめた結果は、PRまたはコミットメッセージに記録する。
- 設計案から外れる変更をする場合は、先に設計案を更新するか、作成者に確認する。
- 未確認事項（第5章）は、実機で確かめるまで、結論を決め打ちしない。

## 5. 未確認事項

### 5.1 移行作業（設計案）

| # | 事項 | 状態 | 確認結果（実機：I-O DATA GV-HUVC 4KV、macOS 27.0.1、2026-10-10） |
|---|---|---|---|
| 1 | HDMIキャプチャ機器が出す解像度・fps・ピクセル形式 | 一部確認 | `.external`（macOS 14以降の経路）の `DiscoverySession` で検出できた。形式は 640x480 から 3840x2160 まで複数（yuvs / 420v）。fps は 30.00003 や 60.00024 のような半端な値で返る。この値をそのまま設定しないと、`activeVideoMinFrameDuration` が例外で落ちる。macOS 13 の `.externalUnknown` 経路は未検証。 |
| 2 | PNGの色味がffmpeg版と一致するか | 目視で確認 | ffmpeg版と見比べて問題なしと判断した。画素値の数値比較は行っていない。 |
| 3 | QuickTime収録中に、同じ機器からフレームを取得できるか | 未確認（優先度低） | アプリ起動中（AVCaptureSession 稼働中）に、別プロセスのffmpegが同じ機器から取得できた。QuickTime収録中の挙動は未確認だが、連携を廃止したため優先度は低い。 |
| 4 | `AVCapturePhotoOutput` が外部機器で使えるか | 未確認 | 試していない。確認できる情報なし。`AVCaptureVideoDataOutput` のフレームから作る方式で動いている。 |
| 5 | QuickTime連携（osascript）に必要な権限 | 対象外 | 2026-10-10 に連携の廃止を決定。 |
| 6 | 対応OSの下限 | 未決定 | 現行はmacOS 13以降（暫定）。`.external` は macOS 14.0以降。実機は macOS 27.0.1 のみ。 |

### 5.2 拡張（第3章）

| # | 事項 | 状態 |
|---|---|---|
| 7 | Vision で日本語（`ja-JP`）が `.accurate` で使えるか、使える最低のOS。`VNRecognizeTextRequest.supportedRecognitionLanguages(for:revision:)` の結果で確認する | TODO |
| 8 | 実際の資料（文字サイズ・フォント）での日本語OCR精度と、誤認識の傾向 | TODO |
| 9 | ネットワークを切った状態（Wi-Fiオフ）でも、OCRが動くか | TODO |
| 10 | Visionの `.accurate` が、実機のmacOS（27.0.1）で問題なく動くか。他のmacOSバージョンで `.accurate` がクラッシュするという報告が、Apple開発者フォーラム（[Vision 26.7](https://developer.apple.com/forums/thread/850452)）にある | TODO |
| 11 | PCの画面更新から、Macで取得したフレームに反映されるまでの遅延量。公式の数値は確認できていない | TODO（3.3のT/2の余裕が足りるか確認） |
| 12 | PC側の PowerShell（付録A）が、実際の端末で動くか（実行ポリシー、制約付き言語モード、`Windows.Data.Pdf`によるページ数取得） | TODO |
| 13 | 日本語の縦書き資料が読めるか。Apple開発者フォーラムに、[縦書きで出力が得られないという質問](https://developer.apple.com/forums/thread/772972)がある | TODO（縦書き資料がある場合のみ） |
| 14 | 自動撮影中の、手動撮影・再撮り・スキップの扱い（3.2） | 設計時に決める |

## 6. 進捗

### 2026-10-10（Swift移行）

- 実装済み：`CaptureCore`（状態管理・出力・設定。テストあり）、AVFoundation版 `CaptureService`、SwiftUI画面、`CaptureSession.xcodeproj`（画面とAVFoundation部分は `App/`）、`scripts/build_app.sh`（xcodebuild でビルド、ad-hoc署名）。
- 削除済み：`build_app.sh`、`setup_app.py`（`scripts/build_app.sh` と `Package.swift` に置き換え）、`capture_session_gui.py`。
- QuickTime連携（F14）は廃止（2026-10-10 決定。設計案も更新済み）。Swift版は自前のライブプレビューで代替する。
- 構成：コア部分（`CaptureCore`、`CaptureObjC`、テスト）は Swift Package、アプリ本体は Xcodeプロジェクト（ローカルパッケージとして参照）。
- 配布：Developer ID署名と公証はスキップ。他のMacへ渡すと、受け取った側で初回だけ「右クリック → 開く」か `xattr -cr` が要る。

### 2026-12-10（拡張の検討）

- 第3章（自動撮影・OCR）と付録A（PC側スクリプト）を追加した。
- 設計案に、自動撮影とOCRの要点の節を追加した。実機の確認結果（第5.1章）も設計案へ反映済み。構成図は未更新。
- 実装済み：`AutoCaptureScheduler`（`CaptureCore`。テスト8件、`swift test` 17件と `scripts/build_app.sh` が通ることを確認）。時刻は「開始 + 初回待ち + k × 間隔」で求め、遅れを持ち越さない。
- 画面に接続済み：本窓に「自動撮影」（開始・停止、T、D）、コントローラ小窓に開始・停止。T と D は `UserDefaults` に保存する。セッション終了時は先に自動撮影を止める。
- 取得失敗時の自動再撮り：同じ回のうちに最大3回、0.5秒おきに撮り直す。次の撮影時刻に間に合わないときと、回数を使い切ったときは、その回をあきらめて ERROR を記録する。失敗した回は連番を使わない（欠番にしない）ので、PC側のページ数とずれる。ずれは `log/capture.log` の `AUTO` 行で確かめる。
- 未着手：`OCRService`、`ocr/` への出力。実機での自動撮影の動作確認。
- 暫定：自動撮影中の手動撮影・再撮り・スキップは使える。手動撮影の最中に時刻が来た回は、撮らずに WARN を記録する（第5.2章の14は未確定）。実機では未確認。

## 7. コミットルール

- 動作を確認してからコミットする（`swift test` と `zsh scripts/build_app.sh` が通ること）。
- 公開済みのコミットを書き換えない。`--no-verify` を使わない。
- 鍵・証明書・個人情報をコミットしない。

### コミットメッセージ規約

- 日本語で記述する。
- 1行目は Conventional Commits 風に `type(scope): 要約` の形式にする。
  - 例：
    - `feat(core): 定間隔の自動撮影（AutoCaptureScheduler）を追加`
    - `fix(core): スキップ直後の再撮りで連番が崩れる問題を修正`
    - `docs(agents): 自動撮影とOCRの方針、PC側スクリプトの付録を追記`
    - `chore(gitignore): xcuserdata を除外`
  - `type` は `feat`（機能追加）/ `fix`（不具合修正）/ `docs`（ドキュメント）/ `chore`（雑務・設定変更）/ `refactor`（挙動を変えないコード整理）/ `test`（テスト）などから選ぶ。
  - `scope` は `core`, `app`, `scripts`, `tests`, `agents` など、実際のリポジトリの構成に合わせて選ぶ。
- 本文（任意）は `- ` の箇条書きで変更点を列挙する。詳細な経緯や検証結果を書く場合もこの形式に合わせる。
- 破壊的変更や、既存のデータ形式（出力先・ファイル名・ログ書式）に影響する変更は、本文の箇条書きにその旨を明記する。

---

## 付録A：PC側（Windows）の自動スクロール

エアギャップのPC側で、PDFを一定間隔でスクロールさせるための手順とスクリプト。Pythonは使えないため、Windows標準の PowerShell（または VBScript）だけで動かす。**いずれも、実際の端末では未検証**（第5.2章の12）。

### A.1 事前設定（PC側）

- 出力解像度を **4K（3840×2160）** に固定する。
- Acrobat を **「ページ表示：単一ページ」＋「ページ全体を表示」** にする。1回の PageDown が1ページに対応する。連続スクロール表示のままだと、1回で動く量が1画面ぶんになり、ページ数と一致しない。
- 1ページ目を表示した状態から開始する。
- 次の項目を整えると、OCRの精度が上がる見込み（効果は未検証）。
  - フルスクリーン（`Ctrl+L`）でツールバーを消す。
  - マウスポインタを文字の上から外す。
  - 白背景・黒文字にする（ダークモード、夜間モードは切る）。
  - 画面ロック、スクリーンセーバー、スリープを無効にする。スクリプトのキー入力は、操作中のデスクトップにしか届かない。
  - 通知やポップアップを切る。

### A.2 PowerShell 版（`scroll.ps1`）

- Windows PowerShell 5.1（標準の `powershell.exe`）用。PowerShell 7 では、ページ数の取得が動かない。
- `-Pdf` を指定すると、ページ数から回数（ページ数 − 1）を自動で求める。`-Count` を指定すると、手入力の回数を使う。
- パスワード付きPDFでは、ページ数の取得に失敗することがある。その場合は `-Count` を使う。

```powershell
param(
    [string]$Pdf,                 # PDF のフルパス（ページ数の自動取得に使う）
    [int]$Count = -1,             # PageDown の回数。指定すると自動取得しない
    [double]$Interval = 5,        # スクロール間隔 T（秒）
    [int]$StartDelay = 10         # 開始前の待ち時間 D（秒）
)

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

Write-Host "PageDown 回数: $Count / 所要時間の目安: $([int]($Count * $Interval)) 秒"
Write-Host "$StartDelay 秒後に開始します。Acrobat をクリックして前面にしてください。"

$ws = New-Object -ComObject WScript.Shell
Start-Sleep -Seconds $StartDelay
for ($i = 0; $i -lt $Count; $i++) {
    $ws.SendKeys("{PGDN}")        # 前面のウィンドウに送られる
    Start-Sleep -Seconds $Interval
}
Write-Host "完了"
```

実行例：

```powershell
powershell -ExecutionPolicy Bypass -File .\scroll.ps1 -Pdf "C:\work\sample.pdf" -Interval 5
```

- 途中で止めるときは `Ctrl + C`。
- `-ExecutionPolicy Bypass` はそのプロセスだけに効く指定。グループポリシーで実行ポリシーが固定されていると、拒否されることがある。
- キー入力は前面のウィンドウに届く。開始の待ち時間のうちに、Acrobat をクリックして前面にする。

### A.3 VBScript 版（`scroll.vbs`）

PowerShell が使えない場合の代替。ページ数の自動取得はできないため、回数は手で書き換える。ダブルクリックで実行し、止めるときはタスクマネージャーで `wscript.exe` を終了する。

```vbscript
Set ws = CreateObject("WScript.Shell")
WScript.Sleep 10000              ' 開始前の待ち時間 D（ミリ秒）
For i = 1 To 50                  ' 回数 N（ページ数 - 1 に書き換える）
    ws.SendKeys "{PGDN}"
    WScript.Sleep 5000           ' 間隔 T（ミリ秒）
Next
```

### A.4 動かないときの確認点

- キー入力が届かない：Acrobat が前面か、画面ロックやスクリーンセーバーが入っていないか。
- `Add-Type` が拒否される：端末が「制約付き言語モード」の可能性がある。`-Count` を指定するか、A.3 を使う。
- ページ数と撮影枚数が合わない：A.1 の「単一ページ」＋「ページ全体を表示」になっているか。
