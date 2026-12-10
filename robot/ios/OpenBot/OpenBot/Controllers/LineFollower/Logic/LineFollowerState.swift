import Foundation

/// Line Follower states; motors move only while running.
enum LineFollowerState {
    case idle
    case ready
    case tracking
    case lineLost
    case pivoting
    case cornerTurn
    case recovering
    case stopped
    case error

    var isRunning: Bool {
        switch self {
        case .tracking, .lineLost, .pivoting, .cornerTurn, .recovering: return true
        default: return false
        }
    }

    /// Why the robot stopped.
    enum StopReason {
        case none
        case user
        case paused
        case lineEnded
        case cameraStalled
        case connectionLost
        case lowFps
        case manualOverride
        case error
    }
}
