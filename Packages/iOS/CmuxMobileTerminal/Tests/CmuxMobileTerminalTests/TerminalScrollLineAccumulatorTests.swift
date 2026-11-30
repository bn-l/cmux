import Testing
@testable import CmuxMobileTerminal

/// A drag arrives as a fraction of a line per frame. The accumulator must hand
/// out exactly the whole lines the finger covered, never round a fraction up,
/// and keep the remainder across frames and direction changes.
@Suite struct TerminalScrollLineAccumulatorTests {
    @Test func fractionsAddUpToWholeLinesWithTheRemainderKept() {
        // Arrange
        var accumulator = TerminalScrollLineAccumulator()
        var taken: [Double] = []

        // Act: ten frames of 0.3 lines.
        for _ in 0..<10 {
            accumulator.add(0.3)
            taken.append(accumulator.takeWholeLines())
        }

        // Assert
        #expect(taken.reduce(0, +) == 3)
        #expect(taken.allSatisfy { $0 == 0 || $0 == 1 }, "a frame handed out more than it covered: \(taken)")
        #expect(abs(accumulator.pending) < 1e-9, "3.0 lines left a remainder of \(accumulator.pending)")
    }

    @Test func aFractionAloneScrollsNothing() {
        // Arrange
        var accumulator = TerminalScrollLineAccumulator()

        // Act
        accumulator.add(0.9)
        let taken = accumulator.takeWholeLines()

        // Assert
        #expect(taken == 0)
        #expect(accumulator.pending == 0.9)
    }

    @Test func scrollingBackCancelsTheRemainderInsteadOfAddingToIt() {
        // Arrange
        var accumulator = TerminalScrollLineAccumulator()
        accumulator.add(0.75)

        // Act
        accumulator.add(-1.5)
        let taken = accumulator.takeWholeLines()

        // Assert
        #expect(taken == 0)
        #expect(accumulator.pending == -0.75)
    }

    @Test func aFastFlickIsHandedOutInFull() {
        // Arrange
        var accumulator = TerminalScrollLineAccumulator()

        // Act
        accumulator.add(-41.6)
        let taken = accumulator.takeWholeLines()

        // Assert
        #expect(taken == -41)
        #expect(abs(accumulator.pending - -0.6) < 1e-9)
    }

    @Test func resetDropsThePendingFraction() {
        // Arrange
        var accumulator = TerminalScrollLineAccumulator()
        accumulator.add(0.6)

        // Act
        accumulator.reset()
        accumulator.add(0.6)

        // Assert
        #expect(accumulator.takeWholeLines() == 0)
    }
}
