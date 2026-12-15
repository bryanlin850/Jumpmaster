import Cocoa

@main enum RecoveryCheck {
    static func main() throws {
        // Exercise the real policy without opening UI or acting on this Mac.
        let free = SessionLock.Snapshot()
        let owner = SessionLock.Snapshot(held: true, marked: true, timestamp: 100)
        let interrupted = SessionLock.Snapshot(marked: true, timestamp: 100)
        for activity in ["working", "idle", "usage_paused", "unknown"] {
            for lock in [free, owner, interrupted] {
                let status = Reservation(lock, activity: activity, now: 112)
                precondition(status.owner_connected == lock.held)
                let orphan = lock == interrupted && ["working", "usage_paused"].contains(activity)
                precondition(status.possibly_orphaned == orphan)
                precondition(status.occupied_seconds == (orphan || lock.held ? 12 : 0))
                for action in [ResetAction.stop, .restart] {
                    let expected = action == .stop
                        ? lock == interrupted && activity == "working"
                        : !lock.held && activity == "idle"
                    let allowed = (try? action.validate(lock: lock, activity: activity)) != nil
                    precondition(allowed == expected)
                }
            }
        }
        let backwards = Reservation(owner, activity: "working", now: 95)
        precondition(backwards.occupied_seconds == 0)
        print("Verified shared status and reset policy across owner, activity and clock changes.")
    }
}
