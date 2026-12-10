import XCTest
@testable import CaptureCore

/// 仮想の時計。sleep は時計を進めて即座に戻る。
@MainActor
private final class FakeClock {
    var now: TimeInterval = 100
    func sleep(_ seconds: TimeInterval) async throws {
        now += seconds
        await Task.yield()
    }
}

@MainActor
private final class RecordingCapturer: FrameCapturing {
    let clock: FakeClock
    var times: [TimeInterval] = []
    /// 撮影に要する時間（仮想時計）
    var duration: TimeInterval = 0
    var onCapture: ((Int) -> Void)?
    init(clock: FakeClock) { self.clock = clock }
    func capturePNG() async throws -> Data {
        times.append(clock.now)
        onCapture?(times.count)
        clock.now += duration
        return Data([1])
    }
}

@MainActor
final class AutoCaptureSchedulerTests: XCTestCase {
    private var base: URL!

    override func setUp() {
        base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    private struct Rig {
        let clock: FakeClock
        let capturer: RecordingCapturer
        let store: SessionStore
        let scheduler: AutoCaptureScheduler
    }

    private func makeRig(startSession: Bool = true) -> Rig {
        let clock = FakeClock()
        let capturer = RecordingCapturer(clock: clock)
        let store = SessionStore(capturer: capturer, writer: SessionWriter())
        if startSession { store.start(baseDirectory: base, deviceName: "fake") }
        let scheduler = AutoCaptureScheduler(store: store, uptime: { clock.now }, sleep: { try await clock.sleep($0) })
        return Rig(clock: clock, capturer: capturer, store: store, scheduler: scheduler)
    }

    private func waitUntilStopped(_ scheduler: AutoCaptureScheduler) async {
        for _ in 0..<10_000 where scheduler.isRunning { await Task.yield() }
    }

    func testDefaultConfigurationShiftsFirstShotByHalfInterval() {
        let c = AutoCaptureScheduler.Configuration()
        XCTAssertEqual(c.interval, 5)
        XCTAssertEqual(c.initialDelay, 7.5)             // D - T/2 = 10 - 2.5
        XCTAssertEqual(AutoCaptureScheduler.Configuration(interval: 4, startDelay: 1).initialDelay, 0)
    }

    func testFiresAtFixedIntervalAndStopsAtExpected() async {
        let r = makeRig()
        r.store.expected = 4
        XCTAssertTrue(r.scheduler.start(.init(interval: 5, initialDelay: 7.5)))
        await waitUntilStopped(r.scheduler)
        XCTAssertEqual(r.capturer.times, [107.5, 112.5, 117.5, 122.5])
        XCTAssertEqual(r.scheduler.lastStopReason, .reachedExpected)
        XCTAssertEqual(r.store.state.captureCount, 4)
        r.store.end()
    }

    func testSlowCaptureDoesNotShiftLaterShots() async {
        let r = makeRig()
        r.store.expected = 3
        r.capturer.duration = 1                          // 毎回1秒かかっても、時刻はずれない
        r.scheduler.start(.init(interval: 5, initialDelay: 0))
        await waitUntilStopped(r.scheduler)
        XCTAssertEqual(r.capturer.times, [100, 105, 110])
        r.store.end()
    }

    func testMissedSlotsAreSkippedNotBurst() async {
        let r = makeRig()
        r.store.expected = 2
        r.capturer.duration = 12                         // 間隔 5 秒を超える
        r.scheduler.start(.init(interval: 5, initialDelay: 0))
        await waitUntilStopped(r.scheduler)
        XCTAssertEqual(r.capturer.times, [100, 115])     // 105・110 は飛ばし、次の未来の時刻 115 に合わせる
        r.store.end()
    }

    func testStopsWhenSessionEnds() async {
        let r = makeRig()
        r.capturer.onCapture = { [store = r.store] n in if n == 2 { store.end() } }
        r.scheduler.start(.init(interval: 1, initialDelay: 0))
        await waitUntilStopped(r.scheduler)
        XCTAssertEqual(r.scheduler.lastStopReason, .sessionEnded)
        XCTAssertEqual(r.capturer.times.count, 2)
    }

    func testManualStop() async {
        let r = makeRig()
        let scheduler = AutoCaptureScheduler(store: r.store, uptime: { r.clock.now }, sleep: { _ in try await Task.sleep(nanoseconds: 60_000_000_000) })
        scheduler.start(.init(interval: 5, initialDelay: 5))
        XCTAssertTrue(scheduler.isRunning)
        scheduler.stop()
        XCTAssertFalse(scheduler.isRunning)
        XCTAssertEqual(scheduler.lastStopReason, .manual)
        XCTAssertTrue(r.capturer.times.isEmpty)
        XCTAssertTrue(r.store.logLines.contains { $0.text.contains("AUTO stop (手動停止)") })
        r.store.end()
    }

    func testRefusesToStartWithoutSessionOrWithBadConfiguration() {
        let none = makeRig(startSession: false)
        XCTAssertFalse(none.scheduler.start())
        XCTAssertFalse(none.scheduler.isRunning)

        let r = makeRig()
        XCTAssertFalse(r.scheduler.start(.init(interval: 0.1, initialDelay: 0)))
        XCTAssertFalse(r.scheduler.start(.init(interval: 5, initialDelay: -1)))
        XCTAssertFalse(r.scheduler.isRunning)
        XCTAssertEqual(r.store.logLines.filter { $0.level == .warn }.count, 2)
        r.store.end()
    }

    func testDoesNotStartTwice() {
        let r = makeRig()
        let scheduler = AutoCaptureScheduler(store: r.store, uptime: { r.clock.now }, sleep: { _ in try await Task.sleep(nanoseconds: 60_000_000_000) })
        XCTAssertTrue(scheduler.start())
        XCTAssertFalse(scheduler.start())
        scheduler.stop()
        r.store.end()
    }
}
