import SwiftUI

extension View {
    func atlasStore(_ store: AtlasStore) -> some View { modifier(AtlasStoreEnvironment(store: store, workspace: store.workspace, workbench: store.workspace.workbench)) }
}

private struct AtlasStoreEnvironment: ViewModifier {
    // Passes model references; the workspace observations choose their environment.
    let store: AtlasStore
    @ObservedObject var workspace: WorkspaceModel
    @ObservedObject var workbench: WorkbenchModel
    func body(content: Content) -> some View {
        content.environmentObject(store)
            .environmentObject(workspace)
            .environmentObject(workbench)
            .environmentObject(store.inspections)
            .environmentObject(store.sessionReviews)
            .environmentObject(store.workspaceFiles)
            .environmentObject(store.workspaceRecovery)
            .environmentObject(store.architectureMap)
    }
}
