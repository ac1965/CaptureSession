import Foundation

/// 撮影した画像を、1枚ずつ順にOCRして `ocr/` に保存する（AGENTS.md 第3章）。
///
/// - `SessionStore` にはOCRを持たせない。ここが `captureObserver` で撮影を受け取る。
/// - 認識は1枚ずつ順に行う（撮影の間隔より遅くても、並行して溜め込まない）。結果は撮影の順に保存される。
/// - OCR結果は最終版として扱わない。信頼度はログ（`OCR 0001 confidence=0.93`）で確かめる。
@MainActor
public final class OCRService: ObservableObject {
    @Published public var isEnabled: Bool
    /// 認識待ち（認識中を含む）の枚数
    @Published public private(set) var pendingCount = 0

    private let store: SessionStore
    private let recognizer: TextRecognizing
    private var tail: Task<Void, Never>?

    public init(store: SessionStore, recognizer: TextRecognizing, isEnabled: Bool = false) {
        self.store = store
        self.recognizer = recognizer
        self.isEnabled = isEnabled
        store.captureObserver = { [weak self] seq, fileName, png in
            self?.enqueue(seq: seq, fileName: fileName, png: png)
        }
    }

    /// 認識待ちがなくなるまで待つ。セッションを終える前に呼ぶ（待たずに終えると、保存されない結果が出る）。
    public func waitUntilIdle() async {
        await tail?.value
    }

    private func enqueue(seq: Int, fileName: String, png: Data) {
        guard isEnabled else { return }
        pendingCount += 1
        let previous = tail
        tail = Task { [weak self] in
            await previous?.value
            await self?.process(seq: seq, fileName: fileName, png: png)
        }
    }

    private func process(seq: Int, fileName: String, png: Data) async {
        defer { pendingCount -= 1 }
        let tag = SessionState.seqString(seq)
        do {
            let result = try await recognizer.recognize(png: png)
            if !store.saveOCR(result, forSeq: seq, fileName: fileName), store.isActive {
                store.note("OCR \(tag) 破棄（撮り直しまたは削除済み）")
            }
        } catch {
            store.note("OCR failed #\(tag): \(error.localizedDescription)", level: .error)
        }
    }
}
