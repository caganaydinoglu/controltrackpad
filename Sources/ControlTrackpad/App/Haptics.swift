import AppKit
import Foundation

/// Trackpad haptic feedback, kept subtle and short.
///
/// Patterns are chosen to match the gesture:
///  - `.levelChange` — one soft detent per value step (volume, brightness,
///    media seek), the same feedback the system uses for stepped controls;
///  - `.alignment` — a crisp snap when moving between top-bar slots or when a
///    drawn shape is recognized;
///  - `.generic` — a single light tap when an action fires.
///
/// Multiple steps from one drag frame are queued a few milliseconds apart so
/// a five-step drag feels like five distinct ticks instead of one long buzz.
enum Haptics {

    /// Overridable in tests.
    static var performer: (NSHapticFeedbackManager.FeedbackPattern) -> Void = { pattern in
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }

    /// Minimum distance between queued ticks. Short enough to stay crisp,
    /// long enough that each step is felt separately.
    private static let spacing: TimeInterval = 0.035
    /// Hard cap on queued ticks so a very fast drag can never turn into a
    /// continuous vibration.
    private static let maxQueued = 8

    private static var queue: [NSHapticFeedbackManager.FeedbackPattern] = []
    private static var drainScheduled = false

    private static var isEnabled: Bool {
        AppSettings.shared.hapticsEnabled
    }

    /// One tick per value step crossed.
    static func steps(_ count: Int) {
        guard isEnabled, count > 0 else { return }
        enqueue(.levelChange, count: min(count, maxQueued))
    }

    /// Snap feedback for moving between top-bar slots / recognizing a shape.
    static func selection() {
        guard isEnabled else { return }
        enqueue(.alignment, count: 1)
    }

    /// Light tap when an action actually fires.
    static func action() {
        guard isEnabled else { return }
        enqueue(.generic, count: 1)
    }

    /// Clears pending ticks (FailSafe reset, tests).
    static func reset() {
        queue.removeAll()
        drainScheduled = false
    }

    // MARK: - Queue (main thread only; gesture engine runs on the main queue)

    private static func enqueue(_ pattern: NSHapticFeedbackManager.FeedbackPattern, count: Int) {
        let room = maxQueued - queue.count
        guard room > 0 else { return }
        queue.append(contentsOf: Array(repeating: pattern, count: min(count, room)))
        if !drainScheduled {
            drainScheduled = true
            drain()
        }
    }

    private static func drain() {
        guard !queue.isEmpty else {
            drainScheduled = false
            return
        }
        let next = queue.removeFirst()
        performer(next)
        if queue.isEmpty {
            drainScheduled = false
        } else {
            DispatchQueue.main.asyncAfter(deadline: .now() + spacing) {
                drain()
            }
        }
    }
}

/// Shared 16-step scale used by the HUD segments and the haptic ticks so the
/// visual bar and the felt detents always agree.
enum LevelScale {
    static let steps = 16

    /// Segment count for a 0...1 value: a step boundary at every 1/16.
    static func segment(for value: Double) -> Int {
        let clamped = min(max(value, 0), 1)
        return min(steps, max(0, Int((clamped * Double(steps) + 1e-6).rounded(.down))))
    }
}
