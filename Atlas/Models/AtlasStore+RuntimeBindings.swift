import AtlasCore
import Combine
import Foundation

@MainActor extension AtlasStore {
    /// Each connection owns its subscriptions; only the displayed connection
    /// changes global feature controls. Publications can be merged by the caller.
    func bindInspections(_ inspections: InspectionCoordinator,
                         isCurrent: @escaping () -> Bool = { true },
                         onArchitecture: (([String: ArchitectureProjectState]) -> Void)? = nil,
                         onCodeGraph: (([String: CodeGraphStatus]?) -> Void)? = nil) -> [AnyCancellable] {
        var bindings: [AnyCancellable] = []
        bindings.append(inspections.$architecture.dropFirst().sink { [weak self] states in
            if let onArchitecture { onArchitecture(states) } else { self?.architectureChanged(states) }
        })
        // An opened folder's file cards (FC1): the map asks, the coordinator reads.
        inspections.folderFileRequests = { [weak self] in self?.architectureMap.folderFileRequests ?? [] }
        inspections.onFolderFiles = { [weak self] request, result in
            switch result {
            case .success(let page): self?.architectureMap.applyFolderFiles(page, for: request)
            case .failure(let error):
                let failure = error as? RuntimeFailure
                self?.architectureMap.failFolderFiles(code: failure?.code, detail: failure?.message ?? error.localizedDescription, for: request)
            }
        }
        architectureMap.onFolderFilesWant = { [weak self] in self?.scheduleConnectionLookups() }
        // The whole map's files (LM8a): the map asks, the coordinator reads.
        inspections.wholeMapFileRequests = { [weak self] in self?.architectureMap.wholeFileRequests ?? [] }
        inspections.onWholeMapFiles = { [weak self] request, result in
            switch result {
            case .success(let page): self?.architectureMap.applyWholeFiles(page, for: request)
            case .failure(let error):
                let failure = error as? RuntimeFailure
                self?.architectureMap.failWholeFiles(code: failure?.code, detail: failure?.message ?? error.localizedDescription,
                                                     for: request)
            }
        }
        inspections.onCodeGraph = { [weak self] statuses in
            if let onCodeGraph { onCodeGraph(statuses) } else { self?.architectureMap.adoptCodeGraph(statuses) }
        }
        architectureMap.onWholeFilesWant = { [weak self] in self?.scheduleConnectionLookups() }
        // MZ8: a file's own lines (the file pointed at or selected), the same way.
        inspections.fileLineRequests = { [weak self] in self?.architectureMap.fileLineRequests ?? [] }
        inspections.onFileLines = { [weak self] request, result in
            switch result {
            case .success(let edges): self?.architectureMap.applyFileLines(edges, for: request)
            case .failure(let error): self?.architectureMap.failFileLines(code: (error as? RuntimeFailure)?.code, for: request)
            }
        }
        architectureMap.onFileLinesWant = { [weak self] in self?.scheduleConnectionLookups() }
        // The whole map's bundles (MS6), the same way.
        inspections.wholeMapEdgeSummaryRequests = { [weak self] in self?.architectureMap.wholeEdgeSummaryRequests ?? [] }
        inspections.onWholeMapEdgeSummary = { [weak self] request, result in
            switch result {
            case .success(let summary): self?.architectureMap.applyEdgeSummary(summary, for: request)
            case .failure(let error): self?.architectureMap.failEdgeSummary(code: (error as? RuntimeFailure)?.code, for: request)
            }
        }
        architectureMap.onEdgeSummaryWant = { [weak self] in self?.scheduleConnectionLookups() }
        // The whole map's communities (MS10), the same way.
        inspections.communitiesRequests = { [weak self] in self?.architectureMap.communityRequests ?? [] }
        inspections.onCommunities = { [weak self] request, result in
            switch result {
            case .success(let found): self?.architectureMap.applyCommunities(found, for: request)
            case .failure(let error): self?.architectureMap.failCommunities(code: (error as? RuntimeFailure)?.code, for: request)
            }
        }
        // The tasks' overlays (LM9a), the same way.
        inspections.wholeMapLiveRequests = { [weak self] in self?.architectureMap.wholeLiveRequests ?? [] }
        inspections.onWholeMapLive = { [weak self] request, result in
            switch result {
            case .success(let live): self?.architectureMap.applyWholeLive(live, for: request)
            case .failure: self?.architectureMap.failWholeLive(for: request)
            }
        }
        architectureMap.onWholeLiveWant = { [weak self] in self?.scheduleConnectionLookups() }
        bindings.append(inspections.$wholeMapLiveAvailable.removeDuplicates().dropFirst().sink { [weak self] available in
            if isCurrent() { self?.architectureMap.setWholeLiveAvailable(available) }
        })
        bindings.append(inspections.$wholeMapAvailable.removeDuplicates().dropFirst().sink { [weak self] available in
            if isCurrent() { self?.architectureMap.setWholeMapAvailable(available); self?.forgetDefaultedViewports() }
        })
        bindings.append(inspections.$entityFilesAvailable.removeDuplicates().dropFirst().sink { [weak self] available in
            if isCurrent() { self?.architectureMap.setFolderFilesAvailable(available) }
        })
        return bindings
    }
    var inspectionInstances: [InspectionCoordinator] { connections.map(\.inspections) }
    func scheduleConnectionLookups() { for instance in inspectionInstances { instance.scheduleLookups() } }
}
