import AVFoundation
import PalmpadKit
import Network
import SwiftUI
import VisionKit

/// Pairing a Mac. Scanning the code the Mac shows is the one thing the phone does, so the
/// camera is on the page itself rather than behind a button, with one line on where the
/// code comes from and the Macs on this network that could pair. Full screen with a short
/// welcome on first run; a sheet over the home page when pairing another Mac, which also
/// opens when the Camera app hands over a code.
struct PairingView: View {
    var session: Session
    var discovery: Discovery
    /// Closes the sheet. Nil on first run, when there's nowhere to go back to.
    var close: (() -> Void)? = nil

    private var firstRun: Bool { close == nil }
    /// Helpers on this network this phone isn't paired with.
    private var unpaired: [NWBrowser.Result] {
        discovery.results.filter { result in !session.macs.contains { $0.name == result.displayName } }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    if firstRun { welcome }
                    Viewfinder(session: session, discovery: discovery)
                    howTo
                    nearby
                }
                .padding(.horizontal, 20)
                .padding(.top, firstRun ? 16 : 4)
                .padding(.bottom, 24)
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle(firstRun ? "" : "Pair a Mac")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if let close {
                    ToolbarItem(placement: .topBarTrailing) { Button(role: .close, action: close) }
                }
            }
            .animation(.smooth, value: session.pendingInvite != nil)
            .animation(.smooth, value: session.pairingProblem)
            .animation(.smooth, value: discovery.results)
        }
    }

    private var welcome: some View {
        VStack(spacing: 10) {
            Image(systemName: "macbook.and.iphone")
                .font(.system(size: 48))
                .symbolRenderingMode(.hierarchical)
                .foregroundStyle(.tint)
            Text("Palmpad")
                .font(.largeTitle.bold())
            Text("Your iPhone as a trackpad and keyboard for your Mac.")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    private var howTo: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: "menubar.rectangle")
                    .font(.system(size: 18, weight: .medium))
                    .foregroundStyle(.tint)
                    .frame(width: 26)
                Text("On your Mac, click **Palmpad** in the menu bar, then **Pair New iPhone**, and point this camera at the code.")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("The Camera app can scan it too.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.leading, 38)
        }
        .padding(16)
        .groupedCard(corner: 24)
    }

    private var nearby: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("On this network")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
                .padding(.leading, 16)
            VStack(spacing: 0) {
                if unpaired.isEmpty {
                    HStack(spacing: 12) {
                        if discovery.results.isEmpty { ProgressView() }
                        Text(discovery.results.isEmpty ? discovery.status : "Every Mac here with the helper is paired already.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .padding(16)
                } else {
                    ForEach(Array(unpaired.enumerated()), id: \.element) { index, result in
                        if index > 0 { Divider().padding(.leading, 56) }
                        HStack(spacing: 14) {
                            Image(systemName: "laptopcomputer")
                                .font(.system(size: 20))
                                .foregroundStyle(.secondary)
                                .frame(width: 28)
                            Text(result.displayName)
                            Spacer(minLength: 0)
                            Text("Ready to pair")
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 14)
                    }
                }
            }
            .groupedCard(corner: 24)
        }
    }
}

// MARK: - Viewfinder

/// The camera in a rounded square, reading the pairing code. While a code is redeemed the
/// square shows the progress instead; after a failed attempt, why it failed sits above a
/// fresh camera.
private struct Viewfinder: View {
    var session: Session
    var discovery: Discovery
    @State private var access = AVCaptureDevice.authorizationStatus(for: .video)

    private var canScan: Bool { DataScannerViewController.isSupported }

    var body: some View {
        VStack(spacing: 12) {
            if let problem = session.pairingProblem, session.pendingInvite == nil {
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(problem)
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(16)
                .groupedCard(corner: 24)
                .transition(.opacity.combined(with: .move(edge: .top)))
            }
            ZStack {
                Color.black
                if let invite = session.pendingInvite {
                    pairing(invite)
                        .transition(.opacity)
                } else if access == .authorized && canScan {
                    QRScanner { url in session.handle(url: url, results: discovery.results) }
                    Text("Point at the code on your Mac")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .glassEffect(.regular, in: .capsule)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 16)
                } else if access == .notDetermined && canScan {
                    ProgressView().tint(.white)
                } else {
                    unavailable
                }
            }
            .environment(\.colorScheme, .dark)
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 380)
            .clipShape(.rect(cornerRadius: 32, style: .continuous))
        }
        .task {
            guard access == .notDetermined, canScan else { return }
            let granted = await AVCaptureDevice.requestAccess(for: .video)
            access = granted ? .authorized : .denied
        }
    }

    private func pairing(_ invite: PairingInvite) -> some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
            Text("Pairing with \(invite.macName)")
                .font(.headline)
                .multilineTextAlignment(.center)
            Text(session.status)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
            Button("Cancel") { session.cancelPairing() }
                .buttonStyle(.glass)
                .padding(.top, 6)
        }
        .padding(24)
    }

    private var unavailable: some View {
        VStack(spacing: 12) {
            Image(systemName: "camera")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Camera Unavailable")
                .font(.headline)
            Text(canScan
                 ? "Allow camera access for Palmpad in Settings, or scan the code with the Camera app."
                 : "Scan the code with the Camera app instead.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            if canScan {
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
                .buttonStyle(.glass)
            }
        }
        .padding(24)
    }
}

// MARK: - QR scanner

/// VisionKit's live camera scanner, limited to QR codes.
struct QRScanner: UIViewControllerRepresentable {
    var onURL: (URL) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onURL: onURL) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            qualityLevel: .balanced,
            recognizesMultipleItems: false,
            isHighFrameRateTrackingEnabled: false,
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        if !scanner.isScanning { try? scanner.startScanning() }
    }

    /// `@MainActor`: VisionKit calls the delegate on the main thread, and saying so lets
    /// Swift check that this class only touches UI state there.
    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onURL: (URL) -> Void
        /// The camera reports a code again each time it reappears; one go per code. A code
        /// that pairs takes this view away; one that doesn't can be scanned again once
        /// another has been, or after the view is rebuilt.
        private var last: URL?

        init(onURL: @escaping (URL) -> Void) { self.onURL = onURL }

        func dataScanner(_ dataScanner: DataScannerViewController, didAdd addedItems: [RecognizedItem],
                         allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case .barcode(let code) = item,
                      let text = code.payloadStringValue,
                      let url = URL(string: text),
                      url.scheme == PairingInvite.urlScheme, url != last else { continue }
                last = url
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                onURL(url)
                return
            }
        }
    }
}
