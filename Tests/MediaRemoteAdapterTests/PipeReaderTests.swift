import Foundation
import XCTest
@testable import MediaRemoteAdapter

/// The class under test: a pipe reader that can return without draining, or that stays attached
/// after EOF, busy-spins its dispatch source at 100% CPU for the life of the host process.
final class PipeReaderTests: XCTestCase {

    private final class Sink: @unchecked Sendable {
        let lock = NSLock()
        var data = Data()
    }

    func testReaderDrainsAndDetachesAtEOF() {
        let pipe = Pipe()
        let sink = Sink()
        let eof = expectation(description: "EOF observed")
        PipeReader.attach(pipe.fileHandleForReading, onEOF: { eof.fulfill() }, onData: { [sink] data in
            sink.lock.lock()
            sink.data.append(data)
            sink.lock.unlock()
        })
        pipe.fileHandleForWriting.write(Data("abc\n".utf8))
        try? pipe.fileHandleForWriting.close()

        wait(for: [eof], timeout: 5)
        XCTAssertNil(pipe.fileHandleForReading.readabilityHandler, "a reader left attached after EOF spins")
        XCTAssertEqual(String(bytes: sink.data, encoding: .utf8), "abc\n")
    }

    /// End to end through the call that shipped the spin: its per-call state was captured weakly,
    /// died on return, and from then on the handler neither drained nor delivered.
    func testGetTrackInfoDeliversExactlyOnceAndLeavesNoSpinningReader() {
        let controller = MediaController()
        let delivered = expectation(description: "getTrackInfo completion")
        delivered.assertForOverFulfill = true
        // The child has exited and hit EOF, and its deliveries have run: a leaked reader is
        // spinning from here on.
        let settled = expectation(description: "the get child settled")
        controller.onChildSettled = { settled.fulfill() }
        controller.getTrackInfo { _ in delivered.fulfill() }
        wait(for: [delivered, settled], timeout: 10, enforceOrder: true)

        // Measure what this process burns while idle.
        let before = Self.cpuSeconds()
        RunLoop.current.run(until: Date().addingTimeInterval(Self.idleWindowSeconds))
        let burned = Self.cpuSeconds() - before
        XCTAssertLessThan(burned, Self.idleWindowSeconds * Self.idleCPUBudgetShare,
                          "burned \(burned)s of CPU in \(Self.idleWindowSeconds)s idle: a pipe reader is spinning")
    }

    /// The one window this suite still waits: a spin shows only as CPU burned over time. Measured
    /// 2026-12-02 (MRA.TESTWINDOWS) over a 1.0 s window: idle 0.18-0.28 ms in six runs, a planted
    /// spin (PipeReader left attached at EOF) 1.007 s. The verdict is a SHARE of the window, so a
    /// quarter-second window keeps that thousand-fold margin and the old 1-in-4 budget.
    private static let idleWindowSeconds = 0.25
    /// A spinning reader burns ~all of the window; an idle test process a thousandth of it.
    private static let idleCPUBudgetShare = 0.25

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func seconds(_ time: timeval) -> Double { Double(time.tv_sec) + Double(time.tv_usec) / 1_000_000 }
        return seconds(usage.ru_utime) + seconds(usage.ru_stime)
    }
}
