import AppKit
import CoreImage
import PalmpadKit
import Observation
import SwiftUI

/// Where a pairing stands, for the pairing window (D21 redesign, 2026-11-29).
@Observable
final class PairingFlow {
    enum Phase: Equatable {
        /// The code is up; it works once, until `expires`.
        case waiting(PairingInvite, expires: Date)
        case expired
        case paired(String)
    }

    var phase: Phase = .expired
    /// A new code (after one expired), wired by `AppDelegate`.
    @ObservationIgnored var newCode: () -> Void = {}
}

/// The pairing window: a SwiftUI page in the menu bar panel's style, in a window with no
/// title bar. Closing it cancels the pairing.
final class PairingWindowController: NSWindowController, NSWindowDelegate {
    /// Called when the user closes the window themselves.
    var onUserClose: (() -> Void)?
    private var closingProgrammatically = false

    init(flow: PairingFlow) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 560),
                              styleMask: [.titled, .closable, .fullSizeContentView],
                              backing: .buffered, defer: false)
        window.title = "Pair iPhone"
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        super.init(window: window)
        window.delegate = self
        window.contentViewController = NSHostingController(rootView: PairingPage(flow: flow, close: { [weak self] in
            self?.window?.performClose(nil)
        }))
        window.setContentSize(NSSize(width: 380, height: 560))
        window.center()
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    func show() {
        // A menu bar (accessory) app has to activate itself or the window opens behind others.
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
        window?.orderFrontRegardless()
    }

    func dismiss() {
        closingProgrammatically = true
        close()
    }

    func windowWillClose(_ notification: Notification) {
        if !closingProgrammatically { onUserClose?() }
    }
}

/// Pair iPhone: the code with what to do with it, a countdown, then a tick once the iPhone
/// is paired. Laid out like the iPhone's own pairing page, which scans this.
struct PairingPage: View {
    var flow: PairingFlow
    var close: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            VStack(spacing: 6) {
                Text("Pair iPhone")
                    .font(.title2.bold())
                Text("Scan this code with Palmpad on your iPhone.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            .padding(.top, 8)

            PairingCode(flow: flow)

            VStack(alignment: .leading, spacing: 10) {
                step("1.circle.fill", "On your iPhone, open Palmpad. If it shows your Macs, tap **Pair Another Mac**.")
                step("2.circle.fill", "Point the camera at this code. The Camera app works too.")
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quinary, in: .rect(cornerRadius: 14, style: .continuous))

            Spacer(minLength: 0)

            HStack {
                if case .waiting(let invite, _) = flow.phase {
                    Text("This Mac: \(invite.fingerprint)")
                        .font(.caption2.monospaced())
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help("The certificate fingerprint the iPhone will trust. Its Mac page shows the same.")
                }
                Spacer(minLength: 12)
                Button(isPaired ? "Done" : "Cancel", action: close)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 380, height: 560)
        .animation(.smooth, value: flow.phase)
    }

    private var isPaired: Bool {
        if case .paired = flow.phase { return true }
        return false
    }

    private func step(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(.tint)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

}

/// The pairing code itself: the QR on a white card with its countdown, "expired" with New
/// Code, or a tick once paired. Shared by the pairing window and the setup guide.
struct PairingCode: View {
    var flow: PairingFlow

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                switch flow.phase {
                case .waiting(let invite, _):
                    Image(nsImage: Self.qrImage(for: invite.url.absoluteString))
                        .interpolation(.none)
                        .resizable()
                        .scaledToFit()
                        .padding(14)
                        .background(.white, in: .rect(cornerRadius: 20, style: .continuous))
                        .transition(.opacity)
                case .expired:
                    VStack(spacing: 12) {
                        Image(systemName: "clock.badge.exclamationmark")
                            .font(.system(size: 40))
                            .foregroundStyle(.secondary)
                        Text("This code expired")
                            .font(.headline)
                        Button("New Code", action: flow.newCode)
                            .buttonStyle(.glassProminent)
                            .controlSize(.large)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quinary, in: .rect(cornerRadius: 20, style: .continuous))
                    .transition(.opacity)
                case .paired(let name):
                    VStack(spacing: 12) {
                        Image(systemName: "checkmark.circle.fill")
                            .font(.system(size: 52))
                            .foregroundStyle(.green)
                            .symbolEffect(.bounce, value: name)
                        Text("Paired with \(name)")
                            .font(.headline)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(.quinary, in: .rect(cornerRadius: 20, style: .continuous))
                    .transition(.opacity)
                }
            }
            .frame(width: 260, height: 260)

            countdown
        }
        .animation(.smooth, value: flow.phase)
    }

    @ViewBuilder
    private var countdown: some View {
        if case .waiting(_, let expires) = flow.phase {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let left = max(Int(expires.timeIntervalSince(context.date)), 0)
                Text("Works once · expires in \(left / 60):\(String(format: "%02d", left % 60))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        } else {
            Text(" ").font(.callout)
        }
    }

    private static func qrImage(for text: String) -> NSImage {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return NSImage() }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage else { return NSImage() }
        // Scale with nearest-neighbour (an integer affine transform) so modules stay sharp.
        let scaled = output.transformed(by: CGAffineTransform(scaleX: 10, y: 10))
        let rep = NSCIImageRep(ciImage: scaled)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}
