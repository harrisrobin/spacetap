import UIKit

/// The one owner of the app-wide idle timer. Each panel scene says whether
/// it wants the iPad awake; the iPad stays awake while any of them does, so
/// one window leaving the foreground never lets another one's iPad sleep.
@MainActor
final class StayAwake {
    static let shared = StayAwake()
    private let apply: (Bool) -> Void
    private var awakeOwners: Set<ObjectIdentifier> = []
    private(set) var isIdleTimerDisabled = false

    init(apply: @escaping (Bool) -> Void = { UIApplication.shared.isIdleTimerDisabled = $0 }) {
        self.apply = apply
    }

    func set(_ awake: Bool, for owner: AnyObject) {
        if awake {
            awakeOwners.insert(ObjectIdentifier(owner))
        } else {
            awakeOwners.remove(ObjectIdentifier(owner))
        }
        let disabled = !awakeOwners.isEmpty
        guard disabled != isIdleTimerDisabled else { return }
        isIdleTimerDisabled = disabled
        apply(disabled)
    }
}
