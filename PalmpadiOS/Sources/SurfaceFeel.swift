import SwiftUI
import UIKit

/// The trackpad's look under the fingers (2026-11-28, options in Settings, Trackpad): springs
/// fed every touch by `TrackpadView` and stepped once a frame by `TrackpadVisual`.
///
/// A plain class rather than `@Observable`: touches arrive up to 240 times a second, and
/// only the frame clock should redraw. Only the look moves; touches are read by a view that
/// never does, so the Mac never sees motion the finger didn't make.
final class SurfaceFeel {
    /// One finger's dent in the gel. It stays after the finger lifts, springing back.
    struct Dent {
        var position: CGPoint
        /// Points per second, smoothed; drawn as a wake behind and a bulge in front.
        var velocity = CGVector.zero
        var down = true
        /// 1 pressed in, 0 flat; below 0 it's a bump, overshooting on the way back.
        var depth = 0.0
        var depthSpeed = 0.0
        var lastTouch: TimeInterval
    }

    /// Set by the visual: only a style that moves needs the physics.
    var enabled = false
    /// Called when the springs start or finish moving, so the frame clock runs only then.
    var onActiveChange: ((Bool) -> Void)?

    private(set) var dents: [ObjectIdentifier: Dent] = [:]
    /// Cushion: how far the pad is pressed in (1 while touched; it overshoots on release).
    private(set) var press = 0.0
    private var pressSpeed = 0.0
    /// Cushion: how far the pad leans toward the drag, in points.
    private(set) var lean = CGVector.zero
    private var leanSpeed = CGVector.zero
    /// Where the fingers are, so the press squashes toward them.
    private(set) var anchor: CGPoint?
    private var lastStep: TimeInterval?
    private var active = false

    /// The gel's dent radius, in points.
    static let dentRadius: Float = 62
    static let maxDents = 5

    // MARK: Input

    func touch(_ id: ObjectIdentifier, at point: CGPoint, phase: UITouch.Phase, time: TimeInterval) {
        guard enabled else { return }
        switch phase {
        case .began:
            dents[id] = Dent(position: point, lastTouch: time)
        case .moved, .stationary:
            guard var dent = dents[id] else { return }
            let dt = time - dent.lastTouch
            if dt > 0.001 {
                let raw = CGVector(dx: (point.x - dent.position.x) / dt, dy: (point.y - dent.position.y) / dt)
                // About 40 ms of smoothing: single samples are jumpy.
                let weight = min(dt / 0.04, 1)
                dent.velocity = CGVector(dx: dent.velocity.dx + (raw.dx - dent.velocity.dx) * weight,
                                         dy: dent.velocity.dy + (raw.dy - dent.velocity.dy) * weight)
                dent.lastTouch = time
            }
            dent.position = point
            dents[id] = dent
        case .ended, .cancelled:
            dents[id]?.down = false
        default:
            break
        }
        setActive(true)
    }

    // MARK: Physics

    /// Advances the springs to `time` (`CACurrentMediaTime`, the clock touches use).
    func step(to time: TimeInterval) {
        let dt = min(max(time - (lastStep ?? time), 0), 1.0 / 30)
        lastStep = time
        guard dt > 0 else { return }

        for (id, var dent) in dents {
            // Pressing in is firm and quick; letting go is soft, so the dent overshoots into a
            // bump and wobbles flat (the jelly).
            if dent.down {
                Self.spring(&dent.depth, &dent.depthSpeed, to: 1, stiffness: 420, damping: 0.75, dt: dt)
            } else {
                Self.spring(&dent.depth, &dent.depthSpeed, to: 0, stiffness: 240, damping: 0.2, dt: dt)
            }
            // A finger that stops, or has lifted, leaves no wake.
            if !dent.down || time - dent.lastTouch > 0.03 {
                let fade = exp(-dt * 12)
                dent.velocity = CGVector(dx: dent.velocity.dx * fade, dy: dent.velocity.dy * fade)
            }
            if !dent.down, abs(dent.depth) < 0.003, abs(dent.depthSpeed) < 0.03 {
                dents[id] = nil
            } else {
                dents[id] = dent
            }
        }

        let down = dents.values.filter(\.down)
        if !down.isEmpty {
            let count = CGFloat(down.count)
            anchor = CGPoint(x: down.map(\.position.x).reduce(0, +) / count,
                             y: down.map(\.position.y).reduce(0, +) / count)
        }
        let touching = !down.isEmpty
        Self.spring(&press, &pressSpeed, to: touching ? 1 : 0,
                    stiffness: touching ? 500 : 260, damping: touching ? 0.8 : 0.28, dt: dt)
        var target = CGVector.zero
        if touching {
            let count = CGFloat(down.count)
            let velocity = CGVector(dx: down.map(\.velocity.dx).reduce(0, +) / count,
                                    dy: down.map(\.velocity.dy).reduce(0, +) / count)
            // About 8 pt at a brisk drag, never more than 9.
            let scaled = CGVector(dx: velocity.dx * 0.007, dy: velocity.dy * 0.007)
            let length = hypot(scaled.dx, scaled.dy)
            target = length > 9 ? CGVector(dx: scaled.dx * 9 / length, dy: scaled.dy * 9 / length) : scaled
        }
        let leanDamping = touching ? 0.55 : 0.25
        var x = Double(lean.dx), vx = Double(leanSpeed.dx), y = Double(lean.dy), vy = Double(leanSpeed.dy)
        Self.spring(&x, &vx, to: target.dx, stiffness: 300, damping: leanDamping, dt: dt)
        Self.spring(&y, &vy, to: target.dy, stiffness: 300, damping: leanDamping, dt: dt)
        lean = CGVector(dx: x, dy: y)
        leanSpeed = CGVector(dx: vx, dy: vy)

        let settled = dents.isEmpty && abs(press) < 0.002 && abs(pressSpeed) < 0.02
            && hypot(lean.dx, lean.dy) < 0.05 && hypot(leanSpeed.dx, leanSpeed.dy) < 0.5
        if settled {
            press = 0
            pressSpeed = 0
            lean = .zero
            leanSpeed = .zero
            lastStep = nil
            setActive(false)
        }
    }

    /// A damped spring, one semi-implicit Euler step. `damping` is the ratio: 1 settles
    /// without overshoot, lower wobbles.
    private static func spring(_ value: inout Double, _ speed: inout Double, to target: Double,
                               stiffness: Double, damping: Double, dt: Double) {
        let acceleration = -stiffness * (value - target) - 2 * damping * stiffness.squareRoot() * speed
        speed += acceleration * dt
        value += speed * dt
    }

    private func setActive(_ on: Bool) {
        guard on != active else { return }
        active = on
        onActiveChange?(on)
    }

    // MARK: Drawing data


    /// The gel shader's dents: up to `maxDents`, six floats each (x, y, depth, radius, vx, vy).
    /// `scale` shrinks the dents with the pad (the Settings previews).
    func shaderData(scale: CGFloat = 1) -> [Float] {
        let radius = Self.dentRadius * Float(scale)
        var data: [Float] = []
        for dent in dents.values.prefix(Self.maxDents) {
            data += [Float(dent.position.x), Float(dent.position.y), Float(dent.depth), radius,
                     Float(dent.velocity.dx), Float(dent.velocity.dy)]
        }
        // An empty array can't be passed; one flat dent draws nothing.
        return data.isEmpty ? [0, 0, 0, radius, 0, 0] : data
    }
}

/// What's drawn behind the trackpad: the appearance (plain or a texture), moved by the
/// interaction: the gel's dents, the cushion's dip and lean. Liquid Glass isn't drawn here:
/// it's native glass around the touch view (`TrackpadHost`), over this appearance.
struct TrackpadVisual: View {
    var feel: SurfaceFeel
    var appearance: AppSettings.SurfaceAppearance
    var interaction: AppSettings.SurfaceInteraction
    var corner: CGFloat
    /// The pad's size against the real trackpad's: the Settings previews draw the texture,
    /// dents and cushion movement this much smaller, so they look like the real one shrunk.
    var scale: CGFloat = 1
    @State private var animating = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var moves: Bool { (interaction.gel || interaction.cushion) && !reduceMotion }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: corner, style: .continuous)
        Group {
            if moves {
                TimelineView(.animation(paused: !animating)) { _ in
                    let _ = feel.step(to: CACurrentMediaTime())
                    drawn(shape)
                }
            } else {
                drawn(shape)
            }
        }
        .onAppear { connect() }
        .onChange(of: moves) { _, _ in connect() }
    }

    private func connect() {
        feel.enabled = moves
        feel.onActiveChange = { on in animating = on }
    }

    private func drawn(_ shape: RoundedRectangle) -> some View {
        GeometryReader { geo in
            let size = geo.size
            let anchor = feel.anchor.map { UnitPoint(x: $0.x / max(size.width, 1), y: $0.y / max(size.height, 1)) } ?? .center
            let cushion = moves && interaction.cushion
            let lean = cushion ? CGVector(dx: feel.lean.dx * scale, dy: feel.lean.dy * scale) : .zero
            let press = cushion ? feel.press : 0
            // Without the gel the shader still draws the texture, just with no dents.
            let dents = moves && interaction.gel ? feel.shaderData(scale: scale) : [0, 0, 0, 1, 0, 0]
            Group {
                if appearance == .plain && !(moves && interaction.gel) {
                    shape.fill(Color(.secondarySystemBackground))
                } else {
                    Rectangle()
                        .fill(Color(.secondarySystemBackground))
                        .colorEffect(ShaderLibrary.gel(.float2(size), .floatArray(dents), .color(.primary),
                                                       .float(Float(appearance.shaderIndex)), .float(Float(scale))))
                        .clipShape(shape)
                }
            }
            .overlay { shape.strokeBorder(Color.primary.opacity(0.06), lineWidth: 1) }
            // Cushion: the pad dips toward the fingers, then leans and stretches a little the
            // way they drag, and springs back (wobbling) when they lift.
            .scaleEffect(x: 1 - 0.03 * press + abs(lean.dx) / max(size.width, 1) * 0.5,
                         y: 1 - 0.03 * press + abs(lean.dy) / max(size.height, 1) * 0.5,
                         anchor: anchor)
            .offset(x: lean.dx, y: lean.dy)
        }
    }
}
