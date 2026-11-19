import Foundation

/// SK1: a skill an agent offers a new task (`agent.skills`), for the task box to suggest.
public struct AgentSkill: Decodable, Identifiable, Equatable, Sendable {
    /// Where it comes from; a source a later runtime adds reads as `other`.
    public enum Source: String, Sendable {
        case project, personal, plugin, system, other
        /// SK2: the order suggestions rank by: the project's own first.
        var rank: Int { [.project, .personal, .plugin, .system, .other].firstIndex(of: self) ?? 4 }
        /// How a suggestion row names it.
        public var label: String {
            switch self {
            case .project: "Project"
            case .personal: "Yours"
            case .plugin: "Plugin"
            case .system: "Built in"
            case .other: ""
            }
        }
    }
    public var id: String { name }
    public let name: String
    public let description: String
    public let source: Source
    public let argumentHint: String?
    public init(name: String, description: String = "", source: Source = .project, argumentHint: String? = nil) {
        self.name = name; self.description = description; self.source = source; self.argumentHint = argumentHint
    }
    enum CodingKeys: String, CodingKey { case name, description, source; case argumentHint = "argument_hint" }
    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        name = try values.decode(String.self, forKey: .name)
        description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
        source = Source(rawValue: try values.decodeIfPresent(String.self, forKey: .source) ?? "") ?? .other
        argumentHint = try values.decodeIfPresent(String.self, forKey: .argumentHint)
    }
}

public struct AgentSkillList: Decodable, Equatable, Sendable {
    public let skills: [AgentSkill]
    public let truncated: Bool
}

public extension RuntimeClient {
    /// SK1: the skills `provider` (Claude Code or Codex) offers a new task of the project.
    /// The caller checks the runtime's `agent_skills_v1` first.
    func agentSkills(projectID: String, provider: String) async throws -> AgentSkillList {
        try await request("agent.skills", params: .object(["project_id": .string(projectID), "provider": .string(provider)]), timeout: 10)
            .decode(AgentSkillList.self)
    }
}
