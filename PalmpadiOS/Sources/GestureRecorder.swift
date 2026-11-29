import SwiftUI
import UIKit

// Guided recorder for raw two-finger touch data, used to build replay tests for scrolling
// (lift-off recoil, momentum). Nothing is sent to the Mac while recording. Each session is
// saved incrementally to Documents/gesture-recording-<date>.json and pulled off the phone
// with `xcrun devicectl device copy from`.

// MARK: - Data

/// One finger sample at full touch rate (coalesced touches included).
struct FingerSample: Codable {
    var t: Double        // seconds since the trial's first touch
    var id: Int          // finger number within the trial
    var phase: String    // began, moved, stationary, ended, cancelled
    var x: Double        // points, in the recording surface
    var y: Double
    var r: Double        // contact radius in points; shrinks as a finger leaves the glass
}

struct RecordedTrial: Codable {
    var index: Int
    var kind: String
    var prompt: String
    var expectation: String
    var width: Double
    var height: Double
    var maxFingers: Int
    var samples: [FingerSample]
}

struct RecordingSession: Codable {
    var created: String
    var device: String
    var screenScale: Double
    var trials: [RecordedTrial] = []
}

// MARK: - Prompts

struct GesturePrompt {
    var kind: String
    var title: String
    var detail: String
    var symbol: String
    /// What the scroll should do, as the user intends it. Labels the data for the tests.
    var expectation: String

    /// 26 trials. Directions describe the fingers, not the page, so scroll settings don't matter.
    static let all: [GesturePrompt] = {
        func times(_ n: Int, _ p: GesturePrompt) -> [GesturePrompt] { Array(repeating: p, count: n) }
        return times(3, GesturePrompt(kind: "slowUp", title: "Two fingers UP, slowly",
                                      detail: "Like reading line by line. Lift when you're done.",
                                      symbol: "arrow.up", expectation: "moves up, little or no coasting"))
            + times(3, GesturePrompt(kind: "slowDown", title: "Two fingers DOWN, slowly",
                                     detail: "Like reading line by line. Lift when you're done.",
                                     symbol: "arrow.down", expectation: "moves down, little or no coasting"))
            + times(3, GesturePrompt(kind: "normalUp", title: "Two fingers UP, normal speed",
                                     detail: "However you'd normally scroll a page, then lift.",
                                     symbol: "arrow.up", expectation: "moves up, may coast up"))
            + times(3, GesturePrompt(kind: "normalDown", title: "Two fingers DOWN, normal speed",
                                     detail: "However you'd normally scroll a page, then lift.",
                                     symbol: "arrow.down", expectation: "moves down, may coast down"))
            + times(3, GesturePrompt(kind: "flickUp", title: "FLICK two fingers UP, fast",
                                     detail: "A quick flick, lifting as you go.",
                                     symbol: "arrow.up.circle.fill", expectation: "coasts up"))
            + times(3, GesturePrompt(kind: "flickDown", title: "FLICK two fingers DOWN, fast",
                                     detail: "A quick flick, lifting as you go.",
                                     symbol: "arrow.down.circle.fill", expectation: "coasts down"))
            + times(2, GesturePrompt(kind: "rapidFlickUp", title: "Flick UP 3 times in a row",
                                     detail: "As if racing to the bottom of a long page. Wait a moment after the last one.",
                                     symbol: "arrow.up.circle.fill", expectation: "keeps going up the whole time"))
            + times(2, GesturePrompt(kind: "rapidFlickDown", title: "Flick DOWN 3 times in a row",
                                     detail: "As if racing to the top of a long page. Wait a moment after the last one.",
                                     symbol: "arrow.down.circle.fill", expectation: "keeps going down the whole time"))
            + times(2, GesturePrompt(kind: "upThenDown", title: "Move UP, then DOWN, without lifting",
                                     detail: "Change direction once with both fingers on the glass, then lift.",
                                     symbol: "arrow.up.arrow.down", expectation: "ends going down"))
            + times(2, GesturePrompt(kind: "upHoldLift", title: "Move UP, hold still, then lift",
                                     detail: "Stop and keep your fingers still for about a second before lifting.",
                                     symbol: "pause.circle", expectation: "stops dead, no coasting"))
    }()
}

// MARK: - Touch capture

/// Records every finger sample and shows a dot under each finger. A trial ends about a
/// second after the last finger lifts, so several flicks in a row count as one trial.
final class RecordingTouchView: UIView {
    var onTrial: ([FingerSample], Int, CGSize) -> Void = { _, _, _ in }
    var onTouching: (Bool) -> Void = { _ in }

    private static let settleTime: TimeInterval = 0.9
    private var samples: [FingerSample] = []
    private var start: TimeInterval?
    private var fingerIDs: [ObjectIdentifier: Int] = [:]
    private var nextFingerID = 0
    private var dots: [ObjectIdentifier: UIView] = [:]
    private var maxFingers = 0
    private var finish: DispatchWorkItem?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 24
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func reset() {
        finish?.cancel()
        samples = []
        start = nil
        fingerIDs = [:]
        nextFingerID = 0
        maxFingers = 0
        dots.values.forEach { $0.removeFromSuperview() }
        dots = [:]
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        finish?.cancel()
        if start == nil { start = event?.timestamp ?? CACurrentMediaTime() }
        record(touches, event)
        onTouching(true)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        record(touches, event)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        record(touches, event)
        liftedIfDone(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        record(touches, event)
        liftedIfDone(event)
    }

    private func record(_ touches: Set<UITouch>, _ event: UIEvent?) {
        guard let start else { return }
        for touch in touches {
            let key = ObjectIdentifier(touch)
            // One id per touch. The key is the touch object's address, which iOS reuses for later
            // touches, so the mapping is dropped when the touch ends and ids never repeat.
            let id = fingerIDs[key] ?? { let next = nextFingerID; nextFingerID += 1; fingerIDs[key] = next; return next }()
            // Coalesced touches: the full-rate samples between screen refreshes.
            let detailed = event?.coalescedTouches(for: touch) ?? [touch]
            for sample in detailed.isEmpty ? [touch] : detailed {
                let point = sample.location(in: self)
                samples.append(FingerSample(t: sample.timestamp - start, id: id, phase: Self.name(touch.phase),
                                            x: point.x, y: point.y, r: sample.majorRadius))
            }
            updateDot(for: touch, key: key)
            if touch.phase == .ended || touch.phase == .cancelled { fingerIDs[key] = nil }
        }
        let active = (event?.allTouches ?? []).filter { $0.view === self && $0.phase != .ended && $0.phase != .cancelled }
        maxFingers = max(maxFingers, active.count)
    }

    private func updateDot(for touch: UITouch, key: ObjectIdentifier) {
        if touch.phase == .ended || touch.phase == .cancelled {
            dots.removeValue(forKey: key)?.removeFromSuperview()
            return
        }
        let dot = dots[key] ?? {
            let view = UIView(frame: CGRect(x: 0, y: 0, width: 56, height: 56))
            view.backgroundColor = UIColor.tintColor.withAlphaComponent(0.35)
            view.layer.cornerRadius = 28
            view.isUserInteractionEnabled = false
            addSubview(view)
            dots[key] = view
            return view
        }()
        dot.center = touch.location(in: self)
    }

    private func liftedIfDone(_ event: UIEvent?) {
        let active = (event?.allTouches ?? []).filter { $0.view === self && $0.phase != .ended && $0.phase != .cancelled }
        guard active.isEmpty else { return }
        onTouching(false)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let result = (self.samples, self.maxFingers, self.bounds.size)
            self.reset()
            self.onTrial(result.0, result.1, result.2)
        }
        finish = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleTime, execute: work)
    }

    private static func name(_ phase: UITouch.Phase) -> String {
        switch phase {
        case .began: "began"
        case .moved: "moved"
        case .stationary: "stationary"
        case .ended: "ended"
        case .cancelled: "cancelled"
        default: "other"
        }
    }
}

struct RecordingSurface: UIViewRepresentable {
    var resetToken: Int
    var onTrial: ([FingerSample], Int, CGSize) -> Void
    var onTouching: (Bool) -> Void

    final class Coordinator { var lastToken = 0 }
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> RecordingTouchView { RecordingTouchView() }

    func updateUIView(_ view: RecordingTouchView, context: Context) {
        view.onTrial = onTrial
        view.onTouching = onTouching
        if context.coordinator.lastToken != resetToken {
            context.coordinator.lastToken = resetToken
            view.reset()
        }
    }
}

// MARK: - Screen

struct GestureRecorderView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var index = 0
    @State private var session = RecordingSession(
        created: ISO8601DateFormatter().string(from: Date()),
        device: UIDevice.current.model,
        screenScale: UIScreen.main.scale
    )
    @State private var fileName = "gesture-recording-\(Int(Date().timeIntervalSince1970)).json"
    @State private var message: String?
    @State private var touching = false
    @State private var resetToken = 0

    private let prompts = GesturePrompt.all

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Button("Close") { dismiss() }
                Spacer()
                Text(index < prompts.count ? "Gesture \(index + 1) of \(prompts.count)" : "Done")
                    .font(.headline.monospacedDigit())
                Spacer()
                Button("Skip") { advance() }.disabled(index >= prompts.count)
            }
            .padding(.horizontal)
            ProgressView(value: Double(index), total: Double(prompts.count)).padding(.horizontal)

            if index < prompts.count {
                prompt(prompts[index])
            } else {
                finished
            }
        }
        .padding(.vertical, 8)
        .defersSystemGestures(on: .all)
        .persistentSystemOverlays(.hidden)
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    private func prompt(_ prompt: GesturePrompt) -> some View {
        VStack(spacing: 10) {
            Image(systemName: prompt.symbol).font(.system(size: 40, weight: .semibold)).foregroundStyle(.tint)
            Text(prompt.title).font(.title2.bold()).multilineTextAlignment(.center)
            Text(prompt.detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .padding(.horizontal)

            RecordingSurface(resetToken: resetToken, onTrial: record, onTouching: { touching = $0 })
                .overlay {
                    if !touching {
                        Text(message ?? "Do it here with two fingers")
                            .font(.headline).foregroundStyle(.secondary)
                            .allowsHitTesting(false)
                    }
                }
                .padding(.horizontal, 8)

            Button("Redo the previous one") { redoPrevious() }
                .disabled(index == 0)
        }
    }

    private var finished: some View {
        VStack(spacing: 12) {
            Spacer()
            Image(systemName: "checkmark.circle.fill").font(.system(size: 56)).foregroundStyle(.green)
            Text("All recorded").font(.title2.bold())
            Text("\(session.trials.count) gestures saved as \(fileName). Tell Claude the recording is done.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).padding(.horizontal)
            Button("Done") { dismiss() }.buttonStyle(.borderedProminent)
            Spacer()
        }
    }

    private func record(_ samples: [FingerSample], maxFingers: Int, size: CGSize) {
        guard index < prompts.count else { return }
        guard maxFingers >= 2 else {
            message = "That was one finger. Use two."
            return
        }
        let prompt = prompts[index]
        session.trials.append(RecordedTrial(
            index: index, kind: prompt.kind, prompt: prompt.title, expectation: prompt.expectation,
            width: size.width, height: size.height, maxFingers: maxFingers, samples: samples
        ))
        save()
        message = "Recorded ✓  Next one:"
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        advance()
    }

    private func advance() {
        index += 1
        resetToken += 1
    }

    private func redoPrevious() {
        guard index > 0 else { return }
        index -= 1
        session.trials.removeAll { $0.index >= index }
        save()
        message = "Redo this one"
        resetToken += 1
    }

    private func save() {
        let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if let data = try? encoder.encode(session) {
            try? data.write(to: documents.appendingPathComponent(fileName), options: .atomic)
        }
    }
}
