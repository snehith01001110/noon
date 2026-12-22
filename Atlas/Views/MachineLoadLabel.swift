import AtlasCore
import SwiftUI

/// MG11: a computer whose task service says it has more work than its cores can do.
struct ComputerLoad: Equatable, Identifiable {
    /// The host's name; nil for this Mac.
    let host: String?
    let load: MachineLoad
    var id: String { host ?? "" }
}

/// Its words in the status bar.
struct MachineLoadLabel: View {
    let computer: ComputerLoad
    var body: some View {
        Label(computer.load.title(host: computer.host), systemImage: "gauge.with.dots.needle.100percent")
            .labelStyle(.titleAndIcon)
            .font(.system(size: AtlasTheme.TextSize.caption).monospacedDigit())
            .foregroundStyle(AtlasTheme.accent).lineLimit(1)
            .padding(.trailing, AtlasTheme.Space.s)
            .help(computer.load.help(host: computer.host))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(computer.load.title(host: computer.host))
            .accessibilityHint(computer.load.help(host: computer.host))
    }
}
