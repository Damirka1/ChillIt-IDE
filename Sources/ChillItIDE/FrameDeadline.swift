import AlloyApp
import Foundation

extension Widget {
    /// Asks for a frame at `deadline`, so a delay costs nothing while the window sleeps. A request
    /// lasts one frame: repeat it on every frame while still waiting.
    static func requestAnimationTick(at deadline: Date?) {
        guard let deadline, deadline < .distantFuture else { return }
        requestAnimationTick(after: max(deadline.timeIntervalSinceNow, 0.01))
    }
}
