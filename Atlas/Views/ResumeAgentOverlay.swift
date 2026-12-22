import SwiftUI

/// Over an ended agent's terminal: nothing can be typed there until the agent is resumed,
/// so its last output is dimmed under the one thing to do. Its terminal's host stays
/// underneath (SP5), out of reach of the pointer.
struct ResumeAgentOverlay: View {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let provider: String
    /// Why the agent isn't running.
    let reason: String
    let resuming: Bool
    let enabled: Bool
    let action: () -> Void

    var body: some View {
        ZStack {
            AtlasTheme.background.opacity(AtlasTheme.floating(0.72, reduce: reduceTransparency)).contentShape(Rectangle())
            VStack(spacing: AtlasTheme.Space.l) {
                Image(systemName: "arrow.clockwise.circle").resizable().scaledToFit().fontWeight(.light).frame(width: 36, height: 36)
                    .foregroundStyle(AtlasTheme.amber)
                    .accessibilityHidden(true)
                Text("\(provider) isn’t running").font(.system(size: AtlasTheme.TextSize.largeTitle, weight: .semibold))
                    .foregroundStyle(AtlasTheme.text)
                Text(reason).font(.system(size: AtlasTheme.TextSize.body)).foregroundStyle(AtlasTheme.text)
                Text("Resume to continue its conversation. You can’t type here until you do.")
                    .font(.system(size: AtlasTheme.TextSize.body)).foregroundStyle(AtlasTheme.muted)
                // No Return shortcut: it would take Return from the task box and the terminal panel.
                Button(action: action) { Label(resuming ? "Resuming…" : "Resume Agent", systemImage: "arrow.clockwise") }
                    .buttonStyle(.atlasProminent).controlSize(.large).disabled(!enabled || resuming)
                    .padding(.top, AtlasTheme.Space.xs)
            }
            .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            .padding(AtlasTheme.Space.xxl)
            .frame(maxWidth: 400)
            .background {
                RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).fill(AtlasTheme.panel)
                    .shadow(color: .black.opacity(0.4), radius: AtlasTheme.Space.l)
            }
            .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.card).strokeBorder(AtlasTheme.accent.opacity(0.6)))
            .padding(AtlasTheme.Space.l)
            .accessibilityElement(children: .contain)
            .accessibilityLabel("\(provider) isn’t running")
        }
    }
}
