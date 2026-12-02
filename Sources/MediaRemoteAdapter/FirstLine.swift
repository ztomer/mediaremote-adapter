import Foundation

/// `getTrackInfo`'s one delivery, as a locked state machine: the pipe reader's handlers are
/// @Sendable and fire on a private queue, so exactly-one-callback is enforced here rather than by
/// closure-var discipline. The first NON-EMPTY line wins (a blank line is skipped rather than
/// consuming the one delivery); EOF claims the delivery only if no line did.
final class FirstLine: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer = Data()
    private var searchStart = 0
    private var claimed = false

    /// Appends `data` and returns the first non-empty line, once; nil until then and after.
    func take(_ data: Data) -> Data? {
        lock.withLock {
            var lineData: Data?
            buffer.append(data)
            while !claimed, let range = buffer.firstRange(of: Data("\n".utf8), in: searchStart..<buffer.count) {
                let line = buffer.subdata(in: 0..<range.lowerBound)
                buffer.removeSubrange(0..<range.upperBound)
                searchStart = 0
                if !line.isEmpty {
                    lineData = line
                    claimed = true
                }
            }
            searchStart = buffer.count
            return lineData
        }
    }

    /// At EOF: true when no line was ever taken, so the caller delivers its "nothing" fallback.
    func claimAtEOF() -> Bool {
        lock.withLock {
            defer { claimed = true }
            return !claimed
        }
    }
}
