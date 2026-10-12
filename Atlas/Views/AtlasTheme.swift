import SwiftUI

enum AtlasTheme {
    static let background = Color(red: 0.075, green: 0.082, blue: 0.098)
    static let sidebar = Color(red: 0.106, green: 0.114, blue: 0.133)
    static let panel = Color(red: 0.133, green: 0.145, blue: 0.169)
    static let raised = Color(red: 0.18, green: 0.196, blue: 0.227)
    static let line = Color.white.opacity(0.12)
    static let text = Color(red: 0.92, green: 0.94, blue: 0.96)
    static let muted = Color(red: 0.68, green: 0.72, blue: 0.79)
    static let success = Color(red: 0.43, green: 0.85, blue: 0.68)
    static let amber = Color(red: 0.94, green: 0.73, blue: 0.40)
    static let blue = Color(red: 0.435, green: 0.643, blue: 1.0)
    static let accent = blue
    static let purple = Color(red: 0.68, green: 0.58, blue: 0.91)
}

struct StatusBadge: View {
    let text: String
    var color: Color = AtlasTheme.muted
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 5, height: 5)
            Text(text).font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8).padding(.vertical, 5)
        .background(color.opacity(0.09), in: Capsule())
    }
}

struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.system(size: 11, weight: .semibold)).tracking(1.1)
            .foregroundStyle(AtlasTheme.muted)
    }
}

struct EmptyState: View {
    let icon: String
    let title: String
    let detail: String
    var actionTitle: String? = nil
    var action: (() -> Void)? = nil
    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 34, weight: .light)).foregroundStyle(AtlasTheme.accent)
            Text(title).font(.system(size: 21, weight: .semibold))
            Text(detail).font(.system(size: 13)).foregroundStyle(AtlasTheme.muted)
                .multilineTextAlignment(.center).frame(maxWidth: 390)
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(.borderedProminent)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
    }
}

struct PanelStyle: ViewModifier {
    func body(content: Content) -> some View {
        content.background(AtlasTheme.panel, in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(AtlasTheme.line))
    }
}

extension View {
    func atlasPanel() -> some View { modifier(PanelStyle()) }
}


/// Consistent inset controls; padding belongs inside the hit target.
struct AtlasIconButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .frame(minWidth: 30, minHeight: 30)
            .background(configuration.isPressed ? AtlasTheme.accent.opacity(0.24) : AtlasTheme.raised.opacity(0.65), in: RoundedRectangle(cornerRadius: 7))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(AtlasTheme.line))
            .contentShape(RoundedRectangle(cornerRadius: 7))
            .opacity(isEnabled ? 1 : 0.4)
    }
}

/// Keep the original diagnostic available while explaining common failures in plain language.
struct AtlasIssue {
    let detail: String
    init(_ detail: String) { self.detail = detail }
    var message: String {
        if detail.contains("Git inspection timed out") {
            return "The project map took too long to load. Try Refresh Map. Your files and tasks are unchanged."
        }
        if detail.contains("timed out"), detail.contains("Runtime request") {
            return "Atlas’s task service took too long to respond. Your files and task history are kept. Check the task list before trying again; a workspace may already have been created."
        }
        if detail.contains("Runtime disconnected") || detail.contains("runtime is not connected") {
            return "Atlas lost its connection to the task service. Your files and task history are kept. Reopen Atlas when you’re ready, then check existing tasks before starting another."
        }
        if detail.contains("Repository directory is unavailable") {
            return "Atlas can’t find the project folder. Restore it to its original location and try again. To work in a different repository, add it as a new project."
        }
        if detail.contains("Repository identity changed") {
            return "The folder at this project’s location has been replaced. Restore the original folder to continue its tasks, or add the replacement at a different location as a new project."
        }
        return detail
    }
}
struct AtlasIssueView: View {
    let detail: String
    var body: some View {
        let issue = AtlasIssue(detail)
        VStack(alignment: .leading, spacing: 8) {
            Label(issue.message, systemImage: "exclamationmark.triangle")
                .fixedSize(horizontal: false, vertical: true)
            if issue.message != detail {
                DisclosureGroup("Technical details") { Text(detail).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            }
        }.font(.system(size: 12)).foregroundStyle(AtlasTheme.amber)
            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
            .background(AtlasTheme.amber.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }
}
