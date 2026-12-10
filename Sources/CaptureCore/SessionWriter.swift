import Foundation

/// `session_YYYYMMDD_HHMMSS/capture` と `log/capture.log` への出力。現行Python版と互換。
public final class SessionWriter: SessionWriting {
    public private(set) var sessionDirectory: URL?
    public private(set) var captureDirectory: URL?
    private var logHandle: FileHandle?

    public init() {}

    public static func stamp(_ date: Date) -> String { format(date, "yyyyMMdd_HHmmss") }

    public static func logLine(_ message: String, level: LogLevel, date: Date) -> String {
        // 現行: f"{ts} [{severity}]  {message}"（severity は5桁、後ろに空白2つ）
        "\(format(date, "yyyy-MM-dd'T'HH:mm:ss")) [\(level.rawValue)]  \(message)\n"
    }

    private static func format(_ date: Date, _ pattern: String) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = pattern
        return f.string(from: date)
    }

    public func start(baseDirectory: URL, date: Date) throws {
        close()
        let session = baseDirectory.appendingPathComponent("session_\(Self.stamp(date))", isDirectory: true)
        let capture = session.appendingPathComponent("capture", isDirectory: true)
        let logDir = session.appendingPathComponent("log", isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: capture, withIntermediateDirectories: true)
        try fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        let logURL = logDir.appendingPathComponent("capture.log")
        if !fm.fileExists(atPath: logURL.path) { fm.createFile(atPath: logURL.path, contents: nil) }
        logHandle = try FileHandle(forWritingTo: logURL)
        try logHandle?.seekToEnd()
        sessionDirectory = session
        captureDirectory = capture
    }

    public func writeCapture(_ png: Data, seq: Int, date: Date) throws -> String {
        guard let dir = captureDirectory else { throw CocoaError(.fileNoSuchFile) }
        let name = "\(SessionState.seqString(seq))_\(Self.stamp(date)).png"
        try png.write(to: dir.appendingPathComponent(name), options: .atomic)
        return name
    }

    public func writeSkip(seq: Int) throws -> String {
        guard let dir = captureDirectory else { throw CocoaError(.fileNoSuchFile) }
        let name = "\(SessionState.seqString(seq))_SKIPPED.txt"
        try Data().write(to: dir.appendingPathComponent(name))
        return name
    }

    /// OCRテキストは、対応するPNGと同じ名前の `.txt`（`0001_YYYYMMDD_HHMMSS.txt`）。
    /// `capture/` には置かない（スキップ記録 `0003_SKIPPED.txt` と紛らわしいため）。`ocr/` は初めて書くときに作る。
    public func writeOCR(_ text: String, forCapture fileName: String) throws -> String {
        guard let session = sessionDirectory else { throw CocoaError(.fileNoSuchFile) }
        let dir = session.appendingPathComponent("ocr", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = Self.ocrFileName(forCapture: fileName)
        try Data(text.utf8).write(to: dir.appendingPathComponent(name), options: .atomic)
        return name
    }

    public static func ocrFileName(forCapture fileName: String) -> String {
        (fileName as NSString).deletingPathExtension + ".txt"
    }

    /// 撮影ファイルを消すときは、対応するOCRテキストも消す（残すと、画像の無いテキストが残る）。
    public func remove(fileName: String) throws {
        guard let dir = captureDirectory else { return }
        let url = dir.appendingPathComponent(fileName)
        if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        if fileName.hasSuffix(".png"), let session = sessionDirectory {
            let ocr = session.appendingPathComponent("ocr").appendingPathComponent(Self.ocrFileName(forCapture: fileName))
            if FileManager.default.fileExists(atPath: ocr.path) { try FileManager.default.removeItem(at: ocr) }
        }
    }

    public func log(_ message: String, level: LogLevel, date: Date) {
        guard let data = Self.logLine(message, level: level, date: date).data(using: .utf8) else { return }
        try? logHandle?.write(contentsOf: data)
    }

    public func close() {
        try? logHandle?.close()
        logHandle = nil
    }

    deinit { close() }
}
