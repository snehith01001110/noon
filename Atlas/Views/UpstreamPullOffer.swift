import AtlasCore
import SwiftUI

/// OG8, in a task's Changes: its commits are in the project branch's upstream (a pull
/// request merged on GitHub) and the branch lacks them, said as the row's tooltip says
/// it; then "Pull main…", the Repository pane's own Pull and confirmation, while the
/// project's folder is on that branch and Pull is possible; else Show Repository, where
/// its Pull says why not. The pull's progress and outcome follow in one line. After it,
/// OG1 records the landing and the row reads "Merged into main".
struct UpstreamPullOffer: View {
    let note: String
    let projectID: String
    let targetName: String
    let projectName: String
    @ObservedObject var model: RepositoryModel
    /// Reads the project's repository status (Pull is built from it).
    let refresh: () -> Void
    let showRepository: () -> Void
    @State private var confirming: RepositoryConfirmation?
    @State private var pulled = false

    var body: some View {
        VStack(alignment: .leading, spacing: AtlasTheme.Space.xs) {
            Label(note, systemImage: "checkmark.circle").foregroundStyle(AtlasTheme.success)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: AtlasTheme.Space.s) {
                if pulled, let operation = model.operation(projectID), operation.operation == .pull, let status = model.status(projectID) {
                    if operation.state.isRunning { ProgressView().controlSize(.mini) }
                    let banner = RepositoryText.banner(operation, status: status)
                    Text(operation.state.isRunning ? RepositoryText.running(.pull) : banner.headline)
                        .foregroundStyle(operation.state == .succeeded ? AtlasTheme.success : operation.state.isRunning ? AtlasTheme.muted
                                         : banner.tone == .failure ? AtlasTheme.failure : AtlasTheme.amber)
                        .lineLimit(2)
                } else if let status = pullable {
                    Button("Pull \(targetName)…", systemImage: "arrow.down.to.line") { confirming = .pull }
                        .controlSize(.small).help(RepositoryActions.pull(status, busy: model.isBusy(projectID)).help)
                }
                Button("Show Repository", action: showRepository).buttonStyle(.atlasLink).fixedSize()
            }
        }
        .task(id: projectID) { refresh() }
        .sheet(item: $confirming) { kind in
            if let status = model.status(projectID) {
                RepositoryConfirmationSheet(kind: kind, status: status, projectName: projectName, exact: model.exactOperations) { expected in
                    pulled = true
                    model.operate(projectID: projectID, operation: .pull, expected: expected)
                }
            }
        }
    }

    /// The project's status when Pull would run on the branch this task merges into.
    private var pullable: RepositoryStatus? {
        guard model.operationsAvailable, let status = model.status(projectID), status.branch == targetName, !status.detached,
              RepositoryActions.pull(status, busy: model.isBusy(projectID)).enabled else { return nil }
        return status
    }
}
