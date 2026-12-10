import Foundation

/// 定間隔の自動撮影（AGENTS.md 第3章）。`SessionStore.capture()` を一定間隔で呼ぶだけの部品。
///
/// - SessionStore にはタイマーを持たせない（純粋なSwiftのまま保つ）ため、起動は別部品のここに置く。
/// - 撮影時刻は「開始時刻 + initialDelay + k × interval」で求め、1回ごとの遅れを次回へ持ち越さない。
///   PC側のスクロールの中間（T/2 後）に合わせるため、既定の initialDelay は `D - T/2`（3.3）。
/// - 手動撮影・再撮り・スキップは、自動撮影中も使える（未確認事項14は暫定。設計時に確定する）。
///   手動撮影の最中に次の時刻が来たら、その回は撮らずに WARN を記録して次の時刻を待つ。
@MainActor
public final class AutoCaptureScheduler: ObservableObject {
    public struct Configuration: Equatable, Sendable {
        /// スクロール・撮影の間隔 T（秒）
        public var interval: TimeInterval
        /// 開始から1枚目までの待ち（秒）。PC側の開始待ち D − T/2
        public var initialDelay: TimeInterval

        public static let minimumInterval: TimeInterval = 0.5

        /// 既定は T = 5 秒、D = 10 秒（AGENTS.md 3.3）。1枚目は 7.5 秒後。
        public init(interval: TimeInterval = 5, startDelay: TimeInterval = 10) {
            self.interval = interval
            self.initialDelay = max(0, startDelay - interval / 2)
        }

        public init(interval: TimeInterval, initialDelay: TimeInterval) {
            self.interval = interval
            self.initialDelay = initialDelay
        }

        var isValid: Bool { interval >= Self.minimumInterval && initialDelay >= 0 }
    }

    public enum StopReason: Equatable, Sendable {
        case manual
        case sessionEnded
        case reachedExpected
    }

    @Published public private(set) var isRunning = false
    /// 開始してから撮影を試みた回数（撮れなかった回は含めない）
    @Published public private(set) var firedCount = 0
    @Published public private(set) var lastStopReason: StopReason?

    private let store: SessionStore
    private let uptime: () -> TimeInterval
    private let sleep: (TimeInterval) async throws -> Void
    private var task: Task<Void, Never>?

    /// - Parameters:
    ///   - uptime: 単調増加の秒数。テストで差し替える。
    ///   - sleep: 指定秒だけ待つ。テストで差し替える。
    public init(
        store: SessionStore,
        uptime: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
        sleep: @escaping (TimeInterval) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }
    ) {
        self.store = store
        self.uptime = uptime
        self.sleep = sleep
    }

    /// 開始する。セッションが始まっていないとき、設定が不正なとき、すでに動いているときは何もしない。
    @discardableResult
    public func start(_ configuration: Configuration = Configuration()) -> Bool {
        guard !isRunning, store.isActive else { return false }
        guard configuration.isValid else {
            store.note("AUTO 設定が不正です interval=\(configuration.interval) initialDelay=\(configuration.initialDelay)", level: .warn)
            return false
        }
        isRunning = true
        firedCount = 0
        lastStopReason = nil
        store.note("AUTO start interval=\(configuration.interval) initialDelay=\(configuration.initialDelay)")
        let origin = uptime()
        task = Task { [weak self] in
            await self?.run(configuration, origin: origin)
        }
        return true
    }

    public func stop() {
        guard isRunning else { return }
        finish(.manual)
    }

    // MARK: 実行

    private func run(_ c: Configuration, origin: TimeInterval) async {
        var k = 0
        while !Task.isCancelled {
            let target = origin + c.initialDelay + Double(k) * c.interval
            let wait = target - uptime()
            if wait > 0 {
                do { try await sleep(wait) } catch { return }
            }
            guard !Task.isCancelled, isRunning else { return }
            guard store.isActive else { return finish(.sessionEnded) }

            if store.isCapturing {
                store.note("AUTO #\(k + 1) 手動撮影中のため、この回は撮りません", level: .warn)
            } else {
                firedCount += 1
                await store.capture()
            }
            guard !Task.isCancelled, isRunning else { return }
            guard store.isActive else { return finish(.sessionEnded) }
            if store.expected > 0, store.state.captureCount >= store.expected {
                return finish(.reachedExpected)
            }
            // 撮影に時間がかかって次の時刻を過ぎた場合は、過ぎた回を飛ばして次の未来の時刻に合わせる。
            let elapsed = uptime() - origin - c.initialDelay
            k = max(k + 1, Int((elapsed / c.interval).rounded(.down)) + 1)
        }
    }

    private func finish(_ reason: StopReason) {
        task?.cancel()
        task = nil
        isRunning = false
        lastStopReason = reason
        let why: String
        switch reason {
        case .manual: why = "手動停止"
        case .sessionEnded: why = "セッション終了"
        case .reachedExpected: why = "予定枚数に到達"
        }
        if store.isActive { store.note("AUTO stop (\(why)) fired=\(firedCount)") }
    }
}
