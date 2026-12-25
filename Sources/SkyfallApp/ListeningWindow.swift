import Foundation

/// No persisted on/off state. A launch always has a nil deadline. An accepted
/// voice request can renew only the currently open listening window.
struct ListeningWindow {
    typealias Instant = ContinuousClock.Instant
    static let duration: Duration = .seconds(300)
    private(set) var deadline: Instant?
    private(set) var lastRequest: Instant?
    var isOpen: Bool { deadline != nil }

    mutating func start(at now: Instant = .now) {
        guard !isOpen else { return }
        lastRequest = now
        deadline = now.advanced(by: Self.duration)
    }
    mutating func stop() {
        deadline = nil
        lastRequest = nil
    }
    @discardableResult
    mutating func accepted(at spoken: Instant, now: Instant = .now) -> Bool {
        guard let lastRequest, let deadline, spoken > lastRequest,
            spoken < deadline, spoken <= now,
            spoken.advanced(by: Self.duration) > now
        else { return false }
        self.lastRequest = spoken
        self.deadline = spoken.advanced(by: Self.duration)
        return true
    }
    func remaining(at now: Instant = .now) -> Int {
        guard let deadline, deadline > now else { return 0 }
        let value = now.duration(to: deadline).components
        return Int(value.seconds) + (value.attoseconds > 0 ? 1 : 0)
    }
    func label(at now: Instant = .now) -> String {
        let seconds = remaining(at: now)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
