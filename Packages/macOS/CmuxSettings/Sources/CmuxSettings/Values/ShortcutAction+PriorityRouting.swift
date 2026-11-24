extension ShortcutAction {
    /// Whether the app's key router consumes this action before general
    /// configured-shortcut matching whenever its context holds.
    ///
    /// Command palette next/previous win while the palette is visible.
    /// Conflict detection uses this to accept priority-resolved pairs such as
    /// the palette's `⌃N`/`⌃P` alongside the viewers' Emacs navigation keys.
    public var hasPriorityShortcutRouting: Bool {
        switch self {
        case .commandPaletteNext, .commandPalettePrevious:
            return true
        default:
            return false
        }
    }
}
