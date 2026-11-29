import SwiftUI

/// Settings, Trackpad, Surface: each look as a small working trackpad (the real touch view,
/// physics, drawing and haptics, not sending to the Mac), drawn as the real one shrunk.
/// Touching one chooses it; taps, drags and gestures on it never scroll the page.
struct SurfaceSettingsView: View {
    private var settings = AppSettings.shared

    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                section("Appearance", footer: "What the trackpad looks like.") {
                    ForEach(AppSettings.SurfaceAppearance.allCases) { appearance in
                        SurfaceTile(title: appearance.label, selected: settings.surfaceAppearance == appearance,
                                    select: { settings.surfaceAppearance = appearance },
                                    appearance: appearance, interaction: settings.surfaceInteraction)
                    }
                }
                section("Interaction", footer: "How it reacts to your fingers. Only the look moves: touches land where they always did.") {
                    ForEach(AppSettings.SurfaceInteraction.allCases) { interaction in
                        SurfaceTile(title: interaction.label, selected: settings.surfaceInteraction == interaction,
                                    select: { settings.surfaceInteraction = interaction },
                                    appearance: settings.surfaceAppearance, interaction: interaction)
                    }
                }
            }
            .padding(16)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
        .background(Color(.systemGroupedBackground))
        .navigationTitle("Surface")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func section<Tiles: View>(_ title: String, footer: String, @ViewBuilder tiles: () -> Tiles) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(.headline)
                .padding(.leading, 4)
            LazyVGrid(columns: columns, spacing: 16) { tiles() }
            Text(footer)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 4)
                .padding(.bottom, 14)
        }
    }
}

/// A small trackpad in one look, with its name under it. Touching it chooses it.
private struct SurfaceTile: View {
    var title: String
    var selected: Bool
    var select: () -> Void
    var appearance: AppSettings.SurfaceAppearance
    var interaction: AppSettings.SurfaceInteraction
    var height: CGFloat = 100
    @State private var feel = SurfaceFeel()
    @State private var width: CGFloat = 0
    /// The real trackpad's width on this phone (the screen less its 8 pt insets), which the
    /// preview shrinks the look against.
    private static let realWidth = max((UIApplication.shared.connectedScenes
        .compactMap { ($0 as? UIWindowScene)?.screen.bounds.width }.first ?? 402) - 16, 1)

    var body: some View {
        VStack(spacing: 8) {
            TrackpadSurface(
                onTouch: { if !selected { select() } },
                feel: feel,
                showsDots: false,
                glass: interaction == .glass,
                clearGlass: appearance != .plain,
                corner: 18,
                send: { _ in }
            )
            .background {
                TrackpadVisual(feel: feel, appearance: appearance, interaction: interaction, corner: 18,
                               scale: width > 0 ? min(width / Self.realWidth, 1) : 0.5)
            }
            .frame(height: height)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .padding(3)
            .overlay {
                RoundedRectangle(cornerRadius: 21, style: .continuous)
                    .strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2)
            }
            HStack(spacing: 5) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
                    .contentTransition(.symbolEffect(.replace))
                Text(title)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .font(.subheadline)
            .onTapGesture(perform: select)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
        .accessibilityAction(.default, select)
        .animation(.smooth(duration: 0.2), value: selected)
    }
}
