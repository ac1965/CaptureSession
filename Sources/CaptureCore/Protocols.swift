import Foundation

/// フレーム取得（実体は AVFoundation）。PNGデータを返す。
public protocol FrameCapturing: AnyObject {
    func capturePNG() async throws -> Data
}

/// OCRの結果（保存するテキストと、確認用の要約）。
public struct OCRResult: Equatable, Sendable {
    public var text: String
    /// 信頼度の平均（文字数で重み付け。0〜1）
    public var averageConfidence: Float
    public var lineCount: Int
    /// 低信頼のため、拡大して読み直した行の数
    public var rereadCount: Int

    public init(text: String, averageConfidence: Float, lineCount: Int, rereadCount: Int = 0) {
        self.text = text
        self.averageConfidence = averageConfidence
        self.lineCount = lineCount
        self.rereadCount = rereadCount
    }
}

/// PNG画像からテキストを読み取る（実体は Vision）。ネットワーク通信は行わない。
public protocol TextRecognizing: AnyObject, Sendable {
    func recognize(png: Data) async throws -> OCRResult
    /// 最初の認識は、モデルの読み込みで十数秒かかることがある。使い始める前に済ませておくための呼び出し（失敗しても何もしない）。
    func warmUp() async
}

public extension TextRecognizing {
    func warmUp() async {}
}

public enum LogLevel: String, Sendable {
    case info = "INFO "
    case warn = "WARN "
    case error = "ERROR"
}

/// セッションのファイル出力。
public protocol SessionWriting: AnyObject {
    var sessionDirectory: URL? { get }
    var captureDirectory: URL? { get }
    func start(baseDirectory: URL, date: Date) throws
    func writeCapture(_ png: Data, seq: Int, date: Date) throws -> String
    func writeSkip(seq: Int) throws -> String
    /// OCRテキストを `ocr/` に保存する。ファイル名は、対応するPNGと同じ名前の `.txt`。
    func writeOCR(_ text: String, forCapture fileName: String) throws -> String
    func remove(fileName: String) throws
    func log(_ message: String, level: LogLevel, date: Date)
    func close()
}
