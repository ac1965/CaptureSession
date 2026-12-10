import AppKit
import XCTest
@testable import CaptureCore

private final class PNGCapturer: FrameCapturing {
    var png = Data([1, 2, 3])
    func capturePNG() async throws -> Data { png }
}

/// 呼ばれた順に、決めた待ちと結果を返す認識器。
private final class FakeRecognizer: TextRecognizing, @unchecked Sendable {
    var delays: [UInt64] = []        // ナノ秒（呼び出し順）
    var fail = false
    var warmUpDelay: UInt64 = 0
    private let lock = NSLock()
    private var calls = 0
    private(set) var events: [String] = []
    var warmUpCount: Int { lock.lock(); defer { lock.unlock() }; return events.filter { $0 == "warm-end" }.count }
    private func log(_ e: String) { lock.lock(); events.append(e); lock.unlock() }

    func warmUp() async {
        log("warm-start")
        try? await Task.sleep(nanoseconds: warmUpDelay)
        log("warm-end")
    }
    func recognize(png: Data) async throws -> OCRResult {
        lock.lock(); calls += 1; let n = calls; lock.unlock()
        log("recognize-\(n)")
        if n <= delays.count { try await Task.sleep(nanoseconds: delays[n - 1]) }
        if fail { throw NSError(domain: "t", code: 1, userInfo: [NSLocalizedDescriptionKey: "boom"]) }
        return OCRResult(text: "text-\(n)", averageConfidence: 0.93, lineCount: 2, rereadCount: 1)
    }
}

@MainActor
final class OCRServiceTests: XCTestCase {
    private var base: URL!

    override func setUp() { base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private func rig(enabled: Bool = true, recognizer: TextRecognizing = FakeRecognizer(), png: Data? = nil)
        -> (store: SessionStore, ocr: OCRService) {
        let capturer = PNGCapturer()
        if let png { capturer.png = png }
        let store = SessionStore(capturer: capturer, writer: SessionWriter())
        let ocr = OCRService(store: store, recognizer: recognizer, isEnabled: enabled)
        store.start(baseDirectory: base, deviceName: "fake")
        return (store, ocr)
    }

    private func ocrFiles(_ store: SessionStore) -> [String] {
        let dir = store.sessionDirectory!.appendingPathComponent("ocr")
        return ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).sorted()
    }

    func testSavesTextNextToCaptureNameAndLogsConfidence() async throws {
        let (store, ocr) = rig()
        await store.capture()
        await ocr.waitUntilIdle()
        let png = try XCTUnwrap(store.state.entries.first.flatMap { e -> String? in
            if case .capture(_, let n) = e { return n } else { return nil } })
        let expected = (png as NSString).deletingPathExtension + ".txt"
        XCTAssertEqual(ocrFiles(store), [expected])
        let text = try String(contentsOf: store.sessionDirectory!.appendingPathComponent("ocr/\(expected)"), encoding: .utf8)
        XCTAssertEqual(text, "text-1")
        XCTAssertTrue(store.logLines.contains { $0.text.contains("[INFO ]  OCR 0001 confidence=0.93 lines=2 reread=1") })
        // capture/ には、PNG以外を置かない
        let captureFiles = try FileManager.default.contentsOfDirectory(atPath: store.captureDirectory!.path)
        XCTAssertEqual(captureFiles.count, 1)
        XCTAssertEqual(ocr.pendingCount, 0)
        store.end()
    }

    func testDisabledDoesNothingAndCreatesNoOCRDirectory() async {
        let (store, ocr) = rig(enabled: false)
        await store.capture()
        await ocr.waitUntilIdle()
        XCTAssertEqual(ocrFiles(store), [])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.sessionDirectory!.appendingPathComponent("ocr").path))
        store.end()
    }

    func testProcessesOneAtATimeInCaptureOrder() async {
        let rec = FakeRecognizer()
        rec.delays = [150_000_000, 0, 0]          // 1枚目が最も遅くても、順番を追い越さない
        let (store, ocr) = rig(recognizer: rec)
        await store.capture(); await store.capture(); await store.capture()
        XCTAssertEqual(ocr.pendingCount, 3)
        await ocr.waitUntilIdle()
        let tags = store.logLines.compactMap { l in ["0001", "0002", "0003"].first { l.text.contains("OCR \($0) confidence") } }
        XCTAssertEqual(tags, ["0001", "0002", "0003"])
        XCTAssertEqual(ocrFiles(store).count, 3)
        store.end()
    }

    func testRetakeBeforeRecognitionFinishesDiscardsResult() async {
        let rec = FakeRecognizer()
        rec.delays = [100_000_000]
        let (store, ocr) = rig(recognizer: rec)
        await store.capture()
        store.retake()
        await ocr.waitUntilIdle()
        XCTAssertEqual(ocrFiles(store), [])
        XCTAssertTrue(store.logLines.contains { $0.text.contains("OCR 0001 破棄") })
        store.end()
    }

    func testRetakeAfterSavingRemovesOCRText() async {
        let (store, ocr) = rig()
        await store.capture()
        await ocr.waitUntilIdle()
        XCTAssertEqual(ocrFiles(store).count, 1)
        store.retake()
        XCTAssertEqual(ocrFiles(store), [])
        store.end()
    }

    func testDeleteRemovesOCRTextOfThatCaptureOnly() async {
        let (store, ocr) = rig()
        await store.capture(); await store.capture()
        await ocr.waitUntilIdle()
        store.delete(seq: 1)
        XCTAssertEqual(ocrFiles(store).count, 1)
        XCTAssertTrue(ocrFiles(store)[0].hasPrefix("0002_"))
        store.end()
    }

    func testRecognitionFailureIsLoggedAndCaptureIsKept() async {
        let rec = FakeRecognizer()
        rec.fail = true
        let (store, ocr) = rig(recognizer: rec)
        await store.capture()
        await ocr.waitUntilIdle()
        XCTAssertEqual(store.state.captureCount, 1)
        XCTAssertEqual(ocrFiles(store), [])
        XCTAssertTrue(store.logLines.contains { $0.level == .error && $0.text.contains("OCR failed #0001: boom") })
        XCTAssertEqual(ocr.pendingCount, 0)
        store.end()
    }

    func testWarmUpRunsOnceAndFirstRecognitionWaitsForIt() async {
        let rec = FakeRecognizer()
        rec.warmUpDelay = 150_000_000
        let (store, ocr) = rig(recognizer: rec)
        XCTAssertFalse(ocr.isWarm)
        ocr.warmUp(); ocr.warmUp()                       // 2回呼んでも、準備は1回
        await store.capture()
        await ocr.waitUntilIdle()
        XCTAssertTrue(ocr.isWarm)
        XCTAssertEqual(rec.warmUpCount, 1)
        XCTAssertEqual(rec.events, ["warm-start", "warm-end", "recognize-1"])   // 準備が済んでから認識する
        XCTAssertTrue(store.logLines.contains { $0.text.contains("OCR の準備ができました") })
        store.end()
    }

    func testRecognitionWorksWithoutWarmUp() async {
        let (store, ocr) = rig()
        await store.capture()
        await ocr.waitUntilIdle()
        XCTAssertEqual(ocrFiles(store).count, 1)
        XCTAssertFalse(ocr.isWarm)
        store.end()
    }

    /// 実際の Vision で、合成した画像（実資料ではない）を読む。ネットワークには出ない。
    func testRealVisionEndToEnd() async throws {
        let image = NSImage(size: NSSize(width: 1200, height: 260), flipped: true) { rect in
            NSColor.white.setFill(); rect.fill()
            let font = NSFont(name: "HiraginoSans-W3", size: 48) ?? NSFont.systemFont(ofSize: 48)
            NSAttributedString(string: "調達仕様書 第3章 12345", attributes: [.font: font, .foregroundColor: NSColor.black])
                .draw(at: NSPoint(x: 40, y: 80))
            return true
        }
        let cg = try XCTUnwrap(image.cgImage(forProposedRect: nil, context: nil, hints: nil))
        let png = try XCTUnwrap(NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]))
        let (store, ocr) = rig(recognizer: VisionTextRecognizer(), png: png)
        await store.capture()
        await ocr.waitUntilIdle()
        let file = try XCTUnwrap(ocrFiles(store).first)
        let text = try String(contentsOf: store.sessionDirectory!.appendingPathComponent("ocr/\(file)"), encoding: .utf8)
        XCTAssertTrue(text.contains("12345"), text)
        XCTAssertTrue(store.logLines.contains { $0.text.contains("OCR 0001 confidence=") })
        store.end()
    }
}
