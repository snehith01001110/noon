import SwiftUI

extension View {
    /// SP4b: the store and each sub-model it no longer forwards. A view observes the
    /// store for the store's own properties and declares an `@EnvironmentObject` for
    /// each sub-model it reads (`store.inspections.…` included), so a sub-model's change
    /// redraws only the views that read it. Every root that shows store views (the
    /// window, the menu bar extra, sheets) installs all of them.
    func atlasStore(_ store: AtlasStore) -> some View {
        environmentObject(store)
            .environmentObject(store.workspace)
            .environmentObject(store.workspace.workbench)
            .environmentObject(store.inspections)
            .environmentObject(store.sessionReviews)
            .environmentObject(store.workspaceFiles)
            .environmentObject(store.workspaceRecovery)
            .environmentObject(store.architectureMap)
    }
}
