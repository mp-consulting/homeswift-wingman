/// Whether HomeKit's list of homes can be trusted. Without access HomeKit reports an empty list, and one from before a
/// grant (or after access was taken away) can arrive while the status already says authorized. So an empty list counts
/// only when a manager made to confirm it reports it too.
struct HomesReadiness {
    private(set) var isLoaded = false
    /// The current manager was made to confirm an empty list.
    private var isConfirming = false

    /// HomeKit reported the homes. Answers whether a fresh manager must confirm them.
    mutating func reported(authorized: Bool, isEmpty: Bool) -> Bool {
        guard authorized else { return lost() }
        guard isEmpty else { return found() }
        if isConfirming { isLoaded = true }
        return confirm()
    }

    /// The authorization changed: just granted, HomeKit may have the homes already, or never report them again.
    mutating func accessChanged(authorized: Bool, isEmpty: Bool) -> Bool {
        guard authorized else { return lost() }
        return isEmpty ? confirm() : found()
    }

    private mutating func lost() -> Bool {
        self = HomesReadiness()
        return false
    }

    private mutating func found() -> Bool {
        isLoaded = true
        isConfirming = false
        return false
    }

    private mutating func confirm() -> Bool {
        guard !isConfirming else { return false }
        isLoaded = false
        isConfirming = true
        return true
    }
}
