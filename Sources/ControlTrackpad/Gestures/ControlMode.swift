import Foundation

/// The current role the trackpad is playing while Control is held.
/// Shared contract between the dispatcher (ControlPadController), the HUD
/// and the guide overlay.
enum ControlMode: Equatable {
    /// Control is not held / no session.
    case inactive
    /// Control is held, no finger on the trackpad yet.
    case armed
    /// Moving slider zones or the pointer.
    case volumeUp
    case volumeDown
    case brightnessUp
    case brightnessDown
    /// Two-finger pointer mode in an edge zone.
    case pointer
    /// Top shortcut bar (slot index highlighted while hovering).
    case topBar(slot: Int?)
    /// Bottom media-seek zone.
    case seekBackward
    case seekForward
    /// Center gesture drawing.
    case drawing

    var isActiveSession: Bool { self != .inactive }
}
