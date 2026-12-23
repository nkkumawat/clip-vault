import Foundation

/// Watches the pasteboard's change counter and reports new content.
///
/// macOS offers no pasteboard change notification, so a timer compares
/// `changeCount` (one cheap integer read) at a configurable interval. The
/// pasteboard's data is only read when the counter actually moves.
///
/// Loop prevention is two-layered: ClipVault's own writes are announced with
/// `ignore(changeCount:)`, and they also carry an internal marker type that the
/// capture pipeline rejects.
public final class ClipboardMonitor {
    private let pasteboard: PasteboardClient
    private var timer: Timer?
    private var lastChangeCount: Int
    private var ignoredChangeCounts = Set<Int>()
    private let handler: (PasteboardSnapshot) -> Void

    /// Largest single representation that will be read, in bytes.
    public var maxBytesPerType: Int = 64 << 20

    public var interval: TimeInterval {
        didSet { if isRunning, interval != oldValue { start() } }
    }

    public private(set) var isRunning = false

    public init(pasteboard: PasteboardClient, interval: TimeInterval = 0.5, handler: @escaping (PasteboardSnapshot) -> Void) {
        self.pasteboard = pasteboard
        self.interval = interval
        self.handler = handler
        self.lastChangeCount = pasteboard.changeCount
    }

    deinit { timer?.invalidate() }

    /// Starts (or restarts) polling. Content already on the pasteboard is not captured.
    public func start() {
        timer?.invalidate()
        lastChangeCount = pasteboard.changeCount
        let clamped = min(max(interval, 0.1), 5)
        let timer = Timer(timeInterval: clamped, repeats: true) { [weak self] _ in self?.poll() }
        // Tolerance lets the system coalesce wakeups, which keeps idle energy use low.
        timer.tolerance = clamped * 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
        isRunning = true
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
        isRunning = false
    }

    /// Call with the change count returned by a pasteboard write ClipVault performed.
    public func ignore(changeCount: Int) {
        ignoredChangeCounts.insert(changeCount)
        if ignoredChangeCounts.count > 32 { ignoredChangeCounts = [changeCount] }
    }

    /// Checks once for a change. Exposed so tests can drive the monitor without a run loop.
    public func poll() {
        let current = pasteboard.changeCount
        guard current != lastChangeCount else { return }
        lastChangeCount = current
        if ignoredChangeCounts.remove(current) != nil { return }
        handler(pasteboard.snapshot(maxBytesPerType: maxBytesPerType))
    }
}
