import Foundation

/// 定間隔の自動撮影（AGENTS.md 第3章）。`SessionStore.capture()` を一定間隔で呼ぶだけの部品。
///
/// - SessionStore にはタイマーを持たせない（純粋なSwiftのまま保つ）ため、起動は別部品のここに置く。
/// - 撮影時刻は「開始時刻 + initialDelay + k × interval」で求め、1回ごとの遅れを次回へ持ち越さない。
///   PC側のスクロールの中間（T/2 後）に合わせるため、既定の initialDelay は `D - T/2`（3.3）。
/// - 画像の取得に失敗したときは、同じ回のうちに自動で撮り直す（最大 `maxRetries` 回、`retryDelay` 秒おき）。
///   次の撮影時刻に間に合わない場合や、回数を使い切った場合は、その回をあきらめて ERROR を記録する。
///   失敗した回は連番を使わない（欠番にしない）ので、PC側のページ数との対応は、ログで確認すること。
/// - 手動撮影・再撮り・スキップは、自動撮影中も使える（未確認事項14は暫定。設計時に確定する）。
///   手動撮影の最中に次の時刻が来たら、その回は撮らずに WARN を記録して次の時刻を待つ。
@MainActor
public final class AutoCaptureScheduler: ObservableObject {
    public struct Configuration: Equatable, Sendable {
        /// スクロール・撮影の間隔 T（秒）
        public var interval: TimeInterval
        /// 開始から1枚目までの待ち（秒）。PC側の開始待ち D − T/2
        public var initialDelay: TimeInterval
        /// 取得に失敗したときの再試行の最大回数（0 = 再試行しない）
        public var maxRetries: Int
        /// 再試行までの待ち（秒）
        public var retryDelay: TimeInterval

        public static let minimumInterval: TimeInterval = 0.5
        public static let defaultMaxRetries = 3
        public static let defaultRetryDelay: TimeInterval = 0.5

        /// 既定は T = 5 秒、D = 10 秒（AGENTS.md 3.3）。1枚目は 7.5 秒後。
        public init(
            interval: TimeInterval = 5, startDelay: TimeInterval = 10,
            maxRetries: Int = defaultMaxRetries, retryDelay: TimeInterval = defaultRetryDelay
        ) {
            self.interval = interval
            self.initialDelay = max(0, startDelay - interval / 2)
            self.maxRetries = maxRetries
            self.retryDelay = retryDelay
        }

        public init(
            interval: TimeInterval, initialDelay: TimeInterval,
            maxRetries: Int = defaultMaxRetries, retryDelay: TimeInterval = defaultRetryDelay
        ) {
            self.interval = interval
            self.initialDelay = initialDelay
            self.maxRetries = maxRetries
            self.retryDelay = retryDelay
        }

        var isValid: Bool { interval >= Self.minimumInterval && initialDelay >= 0 && maxRetries >= 0 && retryDelay >= 0 }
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
    /// 開始した時刻（`now()` と同じ単調増加の秒数）。動いていないときは nil。画面のカウントダウン用。
    @Published public private(set) var origin: TimeInterval?
    /// 動いているときの設定。画面のカウントダウン用。
    @Published public private(set) var activeConfiguration: Configuration?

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

    /// 現在の時刻（`origin` と同じ単調増加の秒数）
    public func now() -> TimeInterval { uptime() }

    /// 開始する。セッションが始まっていないとき、設定が不正なとき、すでに動いているときは何もしない。
    @discardableResult
    public func start(_ configuration: Configuration = Configuration()) -> Bool {
        guard !isRunning, store.isActive else { return false }
        guard configuration.isValid else {
            store.note("AUTO 設定が不正です interval=\(configuration.interval) initialDelay=\(configuration.initialDelay)", level: .warn)
            return false
        }
        let origin = uptime()
        self.origin = origin
        activeConfiguration = configuration
        isRunning = true
        firedCount = 0
        lastStopReason = nil
        store.note("AUTO start interval=\(configuration.interval) initialDelay=\(configuration.initialDelay)")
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

            let slot = k + 1
            if store.isCapturing {
                store.note("AUTO #\(slot) 手動撮影中のため、この回は撮りません", level: .warn)
            } else {
                firedCount += 1
                await captureWithRetry(slot: slot, slotEnd: target + c.interval, c)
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

    /// 1回分の撮影。失敗したら、次の撮影時刻（slotEnd）までに収まる範囲で撮り直す。
    private func captureWithRetry(slot: Int, slotEnd: TimeInterval, _ c: Configuration) async {
        var retries = 0
        while true {
            if await store.capture() { return }
            guard !Task.isCancelled, isRunning, store.isActive else { return }
            if retries >= c.maxRetries {
                store.note("AUTO #\(slot) 取得できませんでした（再試行 \(retries) 回。この回は連番を使っていません）", level: .error)
                return
            }
            if uptime() + c.retryDelay >= slotEnd {
                store.note("AUTO #\(slot) 取得できませんでした（次の撮影時刻に間に合わないため再試行を打ち切り）", level: .error)
                return
            }
            retries += 1
            store.note("AUTO #\(slot) 取得に失敗したため再試行します（\(retries)/\(c.maxRetries)）", level: .warn)
            do { try await sleep(c.retryDelay) } catch { return }
            guard !Task.isCancelled, isRunning, store.isActive else { return }
            if store.isCapturing {
                store.note("AUTO #\(slot) 手動撮影中のため、再試行を取りやめます", level: .warn)
                return
            }
        }
    }

    private func finish(_ reason: StopReason) {
        task?.cancel()
        task = nil
        isRunning = false
        origin = nil
        activeConfiguration = nil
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
