import Foundation

/// Explains common failures in plain language, keeping the original diagnostic
/// available as technical details (UI4).
public struct AtlasIssue: Sendable {
    public let detail: String
    public init(_ detail: String) { self.detail = detail }

    public var message: String {
        if detail.contains("Git inspection timed out") {
            return "The project map took too long to load. Try Refresh Map from the project’s menu. Your files and tasks are unchanged."
        }
        // A request sent and still to be applied, in order; or a repeated poll.
        if detail.contains("the runtime will still apply it") || detail.contains("still waiting for the runtime") {
            return "Atlas’s task service is busy. It will finish this when it catches up; your other tasks keep running."
        }
        // Turned away, never sent.
        if detail.contains("Too many pending runtime requests") {
            return "Atlas’s task service is busy and didn’t accept this request. Wait a moment, then try again; your other tasks keep running."
        }
        if detail.contains("isn’t connected to its task service yet") {
            return "Atlas is still connecting to its task service. Try again in a moment."
        }
        if detail.contains("hasn’t responded for") {
            return "Atlas’s task service stopped responding, so Atlas disconnected from it. Your files and task history are kept. Click Reconnect, then check your tasks before starting another."
        }
        if detail.contains("timed out"), detail.contains("Runtime request") {
            return "Atlas’s task service took too long to respond. Your files and task history are kept. Check the task list before trying again; a workspace may already have been created."
        }
        if detail.contains("Runtime disconnected") || detail.contains("Runtime is disconnected")
            || detail.contains("runtime is not connected") {
            return "Atlas lost its connection to the task service. Your files and task history are kept. Click Reconnect when you’re ready, then check existing tasks before starting another."
        }
        if detail.contains("not a git repository") {
            return "That folder isn’t a Git repository. Choose a folder that is one (with at least one commit), or run “git init” there and commit once."
        }
        if detail.contains("needs an initial Git commit") {
            return "That repository has no commits yet. Commit once (for example, “git commit --allow-empty -m Start”), then add it again."
        }
        if detail.contains("Repository inspection"), detail.contains("timed out") {
            return "Reading this task’s changes is taking longer than expected. Atlas will show them when it can; your other tasks keep running."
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

/// Names a person recognizes for the map's analyzers and their coverage.
public enum ArchitectureCoverageText {
    public static func analyzer(_ adapter: String) -> String {
        switch adapter {
        case "structure": "Folders"
        case "npm": "npm packages"
        case "python": "Python packages"
        case "cargo": "Cargo packages"
        case "swiftpm": "Swift packages"
        case "xcode": "Xcode projects"
        case "compose": "Docker Compose"
        case "dockerfile": "Dockerfiles"
        case "traefik": "Traefik routes"
        case "catalog": "Technology catalog"
        case "fastapi": "FastAPI"
        case "binding": "Python settings"
        case "nextjs": "Next.js routes"
        case "express": "Express routes"
        case "fastify": "Fastify routes"
        case "openapi_client": "API client calls"
        case "web_imports": "JavaScript and TypeScript imports"
        case "process_launch": "Bundled programs"
        case "kubernetes": "Kubernetes"
        case "go_grpc": "Go gRPC calls"
        case "atlas": "Atlas"
        default: adapter
        }
    }

    public static func status(_ status: ArchitectureCoverageStatus) -> String {
        switch status {
        case .supported: "no gaps found"
        case .partial: "partial"
        case .unsupported: "not analyzed"
        case .excluded: "excluded"
        }
    }
}

extension ArchitectureCoverageText {
    /// A deployment or build context's kind, as the map's context menu names it.
    public static func contextKind(_ kind: ArchitectureContextKind) -> String {
        switch kind {
        case .compose: "Docker Compose"
        case .kubernetes: "Kubernetes"
        case .kustomize: "Kustomize"
        case .skaffold: "Skaffold"
        case .cargo: "Cargo workspace"
        case .swiftpm: "Swift package"
        case .xcode: "Xcode project"
        case .npm: "npm workspace"
        case .python: "Python workspace"
        case .go: "Go"
        case .dockerfile: "Dockerfile"
        case .traefik: "Traefik"
        }
    }
}

/// A stopped task's workspace, as the recovery inspection reports it.
public enum WorkspaceInspectionText {
    public static func kind(_ kind: WorkspaceInspection.Kind) -> String {
        switch kind {
        case .preparing: "Still being prepared"
        case .retained: "Kept as it was"
        case .materialized: "Ready"
        case .incomplete: "Incomplete"
        case .legacy: "From an older Atlas"
        case .conflict: "Needs attention"
        case .unavailable: "Unavailable"
        }
    }
}
