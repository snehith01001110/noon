import AtlasCore
import SwiftUI

/// PL11: Ask Agent to Resolve. The message Noon prepared, editable; Paste puts it into
/// the agent's input in the task's terminal, where the user reads it and presses Return.
/// Noon never presses Return.
struct AskAgentSheet: View {
    @EnvironmentObject private var store: AtlasStore
    let request: MergeFlowModel.AskRequest
    @Environment(\.dismiss) private var dismiss
    @State private var message = ""

    private var agent: SessionRecord? { store.record(store.taskCopies.task(of: request.id)) }
    private var refusal: String? { agent.flatMap(UpdateOffer.askRefusal) ?? (agent == nil ? "The task is gone." : nil) }

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.l) {
            Text("Ask Agent to Resolve").font(.system(size: AtlasTheme.TextSize.title, weight: .semibold))
            Text("Noon pastes this into the agent's input in its terminal. Read it there and press Return to send it; Noon doesn't send it for you.")
                .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted).fixedSize(horizontal: false, vertical: true)
            TextEditor(text: $message)
                .font(.system(size: AtlasTheme.TextSize.small, design: .monospaced))
                .frame(minHeight: 160)
                .overlay(RoundedRectangle(cornerRadius: AtlasTheme.Radius.control).stroke(AtlasTheme.line))
            if let refusal { Label(refusal, systemImage: "info.circle").foregroundStyle(AtlasTheme.amber).font(.system(size: AtlasTheme.TextSize.caption)) }
            else if agent.map({ !$0.state.isActive }) == true {
                Text("The agent has ended: Noon resumes it in its workspace first.")
                    .font(.system(size: AtlasTheme.TextSize.caption)).foregroundStyle(AtlasTheme.muted)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Paste into the Agent's Input") {
                    store.askAgent(request.id, message: message); dismiss()
                }
                .buttonStyle(.atlasProminent).keyboardShortcut(.defaultAction)
                .disabled(refusal != nil || message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }
        .padding(AtlasTheme.Space.xl).frame(width: 520)
        .onAppear {
            if message.isEmpty {
                message = AskAgentText.resolve(target: request.target, files: request.files, copy: request.copy.map { ($0.project, $0.path) })
            }
        }
    }
}
