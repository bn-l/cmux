/// Adds up a drag's fractional lines and hands them out as whole lines,
/// keeping the fraction for the next frame. The phone's copy of the terminal
/// and the Mac then scroll by the same whole numbers, however the Mac's
/// requests are batched, so the two never drift apart.
struct TerminalScrollLineAccumulator {
    private(set) var pending: Double = 0

    mutating func add(_ lines: Double) {
        pending += lines
    }

    /// The whole lines so far (towards zero); the fraction stays pending.
    mutating func takeWholeLines() -> Double {
        // Sums of fractions land just short of whole numbers (ten frames of 0.3
        // add up to 2.9999999999999996), so a line within a millionth counts.
        let whole = (pending + (pending < 0 ? -Self.tolerance : Self.tolerance)).rounded(.towardZero)
        pending -= whole
        return whole
    }

    private static let tolerance = 1e-6

    mutating func reset() {
        pending = 0
    }
}
