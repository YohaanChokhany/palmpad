import Testing
@testable import PalmpadKit

struct GestureStepperTests {
    private func event(_ kind: GestureKind, _ phase: GesturePhase, _ progress: Double) -> GestureEvent {
        GestureEvent(kind: kind, phase: phase, progress: progress)
    }

    @Test func swipeFiresOnceAtThreshold() {
        var stepper = GestureStepper()
        #expect(stepper.steps(for: event(.spaceSwipe, .began, 0)) == [])
        #expect(stepper.steps(for: event(.spaceSwipe, .changed, -0.05)) == [])
        #expect(stepper.steps(for: event(.spaceSwipe, .changed, -0.2)) == [.right])
        #expect(stepper.steps(for: event(.spaceSwipe, .changed, -0.6)) == [])
        #expect(stepper.steps(for: event(.spaceSwipe, .ended, -0.6)) == [])
    }

    @Test func nextGestureCanFireAgain() {
        var stepper = GestureStepper()
        _ = stepper.steps(for: event(.missionControlSwipe, .began, 0))
        #expect(stepper.steps(for: event(.missionControlSwipe, .changed, -0.3)) == [.up])
        _ = stepper.steps(for: event(.missionControlSwipe, .began, 0))
        #expect(stepper.steps(for: event(.missionControlSwipe, .changed, 0.3)) == [.down])
    }

    @Test func cancelledSwipeDoesNothing() {
        var stepper = GestureStepper()
        _ = stepper.steps(for: event(.spaceSwipe, .began, 0))
        #expect(stepper.steps(for: event(.spaceSwipe, .cancelled, 0.5)) == [])
    }

    @Test func magnifyStepsBothWays() {
        var stepper = GestureStepper()
        _ = stepper.steps(for: event(.magnify, .began, 0))
        #expect(stepper.steps(for: event(.magnify, .changed, 0.15)) == [])
        #expect(stepper.steps(for: event(.magnify, .changed, 0.45)) == [.zoomIn, .zoomIn])
        #expect(stepper.steps(for: event(.magnify, .changed, 0.3)) == [])   // relaxing a little
        #expect(stepper.steps(for: event(.magnify, .changed, 0.15)) == [.zoomOut])
    }

    /// Regression: lifting the fingers sent `ended` with progress 0, which zoomed all the way back out.
    @Test func endedNeverUndoesTheZoom() {
        var stepper = GestureStepper()
        _ = stepper.steps(for: event(.magnify, .began, 0))
        #expect(stepper.steps(for: event(.magnify, .changed, 0.65)) == [.zoomIn, .zoomIn, .zoomIn])
        #expect(stepper.steps(for: event(.magnify, .ended, 0)) == [])
    }
}
