import Testing
@testable import PalmpadKit

/// The scroll direction rules (2026-11-28): natural scrolling moves content with the fingers
/// on both axes, which means positive wheel values for positive finger motion.
struct ScrollWheelTests {
    @Test func naturalFollowsTheFingers() {
        // Fingers down and right: content down and right, so both wheels positive.
        let down = ScrollWheel.values(fingerX: 0, fingerY: 10, natural: true)
        #expect(down.vertical == 10 && down.horizontal == 0)
        let right = ScrollWheel.values(fingerX: 10, fingerY: 0, natural: true)
        #expect(right.horizontal == 10 && right.vertical == 0)
    }

    @Test func classicIsTheOppositeOnBothAxes() {
        let moved = ScrollWheel.values(fingerX: 7, fingerY: -4, natural: false)
        #expect(moved.horizontal == -7 && moved.vertical == 4)
    }

    @Test func bothAxesUseTheSameRule() {
        for natural in [true, false] {
            let v = ScrollWheel.values(fingerX: 5, fingerY: 5, natural: natural)
            #expect(v.horizontal == v.vertical)
        }
    }

    @Test func reverseHorizontalFlipsSidewaysOnly() {
        // The same sideways-and-down finger motion, with and without the horizontal flip.
        func steps(_ flip: Bool) -> SIMD2<Double> {
            var config = ScrollConfig()
            config.acceleration = 0
            config.reversedHorizontal = flip
            var session = ScrollSession(config: config)
            session.begin()
            var total = SIMD2<Double>.zero
            for i in 0..<40 {
                for output in session.move(SIMD2(3, 2), time: Double(i) / 120, dt: 1.0 / 120) {
                    total += output.step
                }
            }
            return total
        }
        let plain = steps(false), flipped = steps(true)
        #expect(plain.x > 0 && flipped.x < 0)
        #expect(abs(plain.x + flipped.x) < 0.001)
        #expect(abs(plain.y - flipped.y) < 0.001)
    }
}
