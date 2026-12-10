import AppKit
import Foundation
import VisionOCR

/// Vision による文字認識（`TextRecognizing` の実体）。認識と低信頼行の読み直しは capture2doc と共有の `VisionOCR` が行う。
/// Vision の呼び出しは同期処理なので、メインスレッドを塞がないよう別の実行者で動かす。
public final class VisionTextRecognizer: TextRecognizing {
    private let options: OCROptions

    /// - Parameter retryBelow: この信頼度より低い行を、拡大して読み直す（0 で無効。capture2doc の既定は 0.6）。
    public init(retryBelow: Float = 0.6) {
        options = OCROptions(retryBelow: retryBelow)
    }

    public func recognize(png: Data) async throws -> OCRResult {
        let options = options
        return try await Task.detached(priority: .utility) {
            let lines = try VisionOCR.recognize(imageData: png, options: options)
            return OCRResult(text: OCRText.ordered(lines),
                             averageConfidence: OCRText.quality(lines),
                             lineCount: lines.count,
                             rereadCount: lines.filter(\.reread).count)
        }.value
    }

    /// 日本語と英数字を含む小さな画像を1枚読み、モデルを読み込ませておく。結果は使わない。
    public func warmUp() async {
        let options = options
        await Task.detached(priority: .utility) {
            let image = NSImage(size: NSSize(width: 480, height: 120), flipped: true) { rect in
                NSColor.white.setFill(); rect.fill()
                let font = NSFont.systemFont(ofSize: 40)
                NSAttributedString(string: "文字認識 OCR 123", attributes: [.font: font, .foregroundColor: NSColor.black])
                    .draw(at: NSPoint(x: 20, y: 30))
                return true
            }
            guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return }
            _ = try? VisionOCR.recognize(cg, options: options)
        }.value
    }
}
