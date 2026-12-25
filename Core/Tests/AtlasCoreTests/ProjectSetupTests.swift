import Foundation
import Testing
@testable import AtlasCore

/// FD3: the sheet's state machine: inspect replies → which controls show and what
/// is sent; the operation poll → which step; a failure → which sentence.
private func inspection(_ json: String) throws -> ProjectInspection {
    try JSONDecoder().decode(ProjectInspection.self, from: Data(json.utf8))
}
private func operation(_ json: String) throws -> ProjectSetupOperation {
    try JSONDecoder().decode(ProjectSetupOperation.self, from: Data(json.utf8))
}
private let folderReply = """
{"kind":"folder","path":"/u/code/app","root":"/u/code/app","plan":{"entries":12400,"bytes":430000000,"truncated":false,"stopped":null,
"heavy_folders":[{"path":".DS_Store","entries":3,"bytes":18000,"pattern":true},{"path":"node_modules","entries":12000,"bytes":410000000,"pattern":false}],
"has_gitignore":false,"can_exclude":true,"identity":{"name":"Ada","email":"ada@example.com"},"synced_location":null,"branch":"main","warnings":[]}}
"""

@Test func aPlainFolderShowsTheSheetWithEveryHeavyFolderLeftOut() throws {
    guard case .setUp(var form) = ProjectAddDecision.decide(try inspection(folderReply)) else { Issue.record("no sheet"); return }
    #expect(form.showsExclusions && !form.asksIdentity && !form.isUnborn && form.canSubmit)
    #expect(form.excluded == [".DS_Store", "node_modules"])
    #expect(ProjectSetupText.title(form.folderName) == "Set up version control for “app”")
    #expect(ProjectSetupText.summary(form.plan).hasPrefix("12,400 files, "))
    #expect(ProjectSetupText.heavy(form.plan.heavyFolders[1]).hasPrefix("node_modules (12,000 files, "))
    #expect(ProjectSetupText.heavy(form.plan.heavyFolders[0]) == ".DS_Store files (3 files)")
    #expect(ProjectSetupText.warnings(form.plan).isEmpty)
    // The identity is Git's: none is sent. Both heavy folders, in the plan's order.
    #expect(form.params["identity"] == nil)
    #expect(form.params["path"] == .string("/u/code/app"))
    #expect(form.params["exclude"] == .array([.string(".DS_Store"), .string("node_modules")]))
    form.excluded.remove("node_modules")
    #expect(form.params["exclude"] == .array([.string(".DS_Store")]))
    form.excluded = []
    #expect(form.params["exclude"] == nil)
}

@Test func repositoriesInsideTheFolderAreNamedUnlessTheirFolderIsLeftOut() throws {
    let nested = #""nested_repositories":[{"path":"libs/one","inside":null,"commits":true},{"path":"node_modules/dep","inside":"node_modules","commits":false}],"has_gitignore""#
    let reply = folderReply.replacingOccurrences(of: "\"has_gitignore\"", with: nested)
    guard case .setUp(var form) = ProjectAddDecision.decide(try inspection(reply)) else { Issue.record("no sheet"); return }
    #expect(ProjectSetupText.nestedRepositories(form)
        == ["“libs/one” is a Git repository of its own. Its files won’t be in tasks’ workspaces."])
    form.excluded.remove("node_modules")
    #expect(ProjectSetupText.nestedRepositories(form)
        == ["“libs/one” is a Git repository of its own. Its files won’t be in tasks’ workspaces.",
            "“node_modules/dep” is a Git repository without a commit. Git can’t add it: commit there, or delete the .git folder inside, first."])
    let many = ProjectSetupPlan(entries: 1, bytes: 1, nestedRepositories: (1...8).map { .init(path: "r\($0)") })
    let full = try #require(ProjectSetupForm(ProjectInspection(kind: .folder, path: "/u", plan: many)))
    #expect(ProjectSetupText.nestedRepositories(full).first?.contains("“r5” and 3 more. Their files") == true)
    // None, and an older task service that doesn't say.
    guard case .setUp(let plain) = ProjectAddDecision.decide(try inspection(folderReply)) else { Issue.record("no sheet"); return }
    #expect(ProjectSetupText.nestedRepositories(plain).isEmpty)
}

@Test func anUnbornRepositoryAsksForANameOnlyWhenGitHasNone() throws {
    let reply = """
    {"kind":"unborn","path":"/u/r/sub","root":"/u/r","plan":{"entries":1,"bytes":0,"truncated":true,"stopped":"deadline",
    "heavy_folders":[{"path":"node_modules","entries":5,"bytes":10,"pattern":false}],"has_gitignore":false,"can_exclude":false,
    "identity":{"name":null,"email":null},"synced_location":"icloud","branch":"trunk","warnings":["large","very_large","synced"]}}
    """
    guard case .setUp(let found) = ProjectAddDecision.decide(try inspection(reply)),
          var form = ProjectSetupForm(found.inspection, fullUserName: "Ada Lovelace") else { Issue.record("no sheet"); return }
    #expect(form.isUnborn && form.root == "/u/r" && form.folderName == "r")
    // No checkboxes where `project.setup` refuses `exclude`.
    #expect(!form.showsExclusions && form.params["exclude"] == nil)
    #expect(form.asksIdentity && form.name == "Ada Lovelace" && form.email.isEmpty && !form.canSubmit)
    form.email = " ada@example.com "
    #expect(form.canSubmit)
    #expect(form.params["identity"] == .object(["name": .string("Ada Lovelace"), "email": .string("ada@example.com")]))
    form.name = "Ada <x>"
    #expect(!form.canSubmit)
    #expect(ProjectSetupText.summary(form.plan).hasPrefix("At least 1 file, "))
    let warnings = ProjectSetupText.warnings(form.plan)
    #expect(warnings.count == 2 && warnings[0].contains("250,000") && warnings[1].contains("iCloud Drive"))
}

@Test func aRepositoryIsAddedAndASubfolderSaysWhich() throws {
    #expect(ProjectAddDecision.decide(try inspection(#"{"kind":"repository","path":"/u/r","root":"/u/r"}"#)) == .add(path: "/u/r", notice: nil))
    let sub = ProjectAddDecision.decide(try inspection(#"{"kind":"repository","path":"/u/r/src","root":"/u/r"}"#))
    #expect(sub == .add(path: "/u/r", notice: "Added /u/r, which holds that folder."))
}

@Test func refusalsAndFailuresHaveSentencesWithTheWayOut() throws {
    for reason in ["not_a_folder", "unreadable", "home", "volume_root", "system_folder", "unwritable", "too_many_entries", "git_error"] {
        guard case .refuse(let text) = ProjectAddDecision.decide(try inspection(#"{"kind":"refused","path":"/x","reason":"\#(reason)","detail":"d"}"#)) else {
            Issue.record("not refused: \(reason)"); continue
        }
        #expect(!text.isEmpty && !text.contains("runtime") && !text.contains("unborn") && !text.contains("worktree"))
    }
    guard case .refuse(let desktop) = ProjectAddDecision.decide(try inspection(#"{"kind":"refused","path":"/u/Desktop","reason":"system_folder","detail":""}"#)) else { return }
    #expect(desktop.contains("Choose the folder that holds your code"))
    guard case .refuse(let tools) = ProjectAddDecision.decide(try inspection(#"{"kind":"git_unavailable","path":"/x","reason":"command_line_tools_missing"}"#)) else { return }
    #expect(tools.contains("Command Line Tools"))
    guard case .refuse(let odd) = ProjectAddDecision.decide(try inspection(#"{"kind":"elsewhere","path":"/x"}"#)) else { return }
    #expect(odd == ProjectSetupText.unexpected)
    // Every failure reason the task service sends has its own sentence.
    let reasons = ["repository", "git_unavailable", "exclude_not_allowed", "invalid_exclude", "identity_missing", "too_large", "hook_failed",
                   "git_failed", "timeout", "unwritable", "journal_failed", "register_failed", "interrupted", "busy"]
    for reason in reasons {
        let text = ProjectSetupText.reasonText(reason, detail: "zzz")
        #expect(!text.contains("didn’t finish") && !text.contains("runtime") && !text.contains("unborn"), "\(reason)")
    }
    #expect(ProjectSetupText.reasonText("new_reason", detail: "zzz").contains("zzz"))
}

@Test func thePollSaysTheStepAndCancelStopsAtTheCommit() throws {
    let adding = try operation(#"{"operation_id":"o","path":"/u/a","root":"/u/a","kind":"folder","state":"adding","started_at":1,"finished_at":null,"reason":null,"detail":null,"cancellable":true,"entries":12400,"project":null,"removed":[],"left":[],"output":"","output_truncated":false}"#)
    #expect(adding.state.isRunning && adding.canCancel && ProjectSetupText.step(adding) == "Recording 12,400 files…")
    let committing = try operation(#"{"operation_id":"o","path":"/u/a","state":"committing","cancellable":false,"entries":1}"#)
    #expect(!committing.canCancel && ProjectSetupText.step(committing) == "Finishing the first commit…")
    // Even if a record said it could, the commit isn't cancelled.
    #expect(!ProjectSetupOperation(operationID: "o", path: "/u", state: .committing, cancellable: true).canCancel)
    #expect(ProjectSetupText.step(ProjectSetupOperation(operationID: "o", path: "/u", state: .writingGitignore)) == "Writing .gitignore…")
    let done = try operation(#"{"operation_id":"o","path":"/u/a","state":"done","cancellable":false,"project":{"id":"8A9B7C6D-0000-4000-8000-000000000001"}}"#)
    #expect(!done.state.isRunning && done.projectID == UUID(uuidString: "8A9B7C6D-0000-4000-8000-000000000001"))
    let future = try operation(#"{"operation_id":"o","path":"/u/a","state":"pondering"}"#)
    #expect(future.state == .unknown && !future.state.isRunning && future.projectID == nil)
}

@Test func aFailedSetupSaysWhatItTookBackAndShowsGitsOutput() throws {
    let hook = try operation(#"{"operation_id":"o","path":"/u/a","state":"failed","reason":"hook_failed","detail":"lint failed","cancellable":false,"removed":[],"left":[],"output":"$ git commit\nlint failed\n","output_truncated":true}"#)
    #expect(ProjectSetupText.failure(hook).contains("hook") && hook.outputTail == "$ git commit\nlint failed" && hook.outputTruncated)
    let cancelled = try operation(#"{"operation_id":"o","path":"/u/a","state":"cancelled","reason":"cancelled","removed":[".git",".gitignore"],"left":[]}"#)
    let text = ProjectSetupText.failure(cancelled)
    #expect(text.hasPrefix("Cancelled.") && text.contains(".git, .gitignore"))
    let left = try operation(#"{"operation_id":"o","path":"/u/a","state":"failed","reason":"interrupted","removed":[],"left":[".git"]}"#)
    #expect(ProjectSetupText.failure(left).contains("Noon left .git in place"))
    let index = try operation(#"{"operation_id":"o","path":"/u/a","state":"failed","reason":"git_failed","removed":[],"left":["index"]}"#)
    #expect(ProjectSetupText.failure(index).contains("git status") && !ProjectSetupText.failure(index).contains("index"))
    #expect(try operation(#"{"operation_id":"o","path":"/u/a","state":"failed","output":"  \n"}"#).outputTail == nil)
}

@Test func aRemovedGitFolderSaysHowToSetItUpAgain() {
    #expect(AtlasIssue("Repository directory is unavailable: No such file or directory").message.contains("add it again"))
}

/// The request flow against a fake task service: what is sent, in order.
private actor FakeSetup: ProjectSetupRunning {
    var sent: [[String: JSONValue]] = []
    var polls: [ProjectSetupOperation?]
    var cancels: [String] = []
    init(polls: [ProjectSetupOperation?]) { self.polls = polls }
    func inspectProject(path: String) async throws -> ProjectInspection { try inspection(folderReply) }
    func setUpProject(_ params: [String: JSONValue]) async throws -> ProjectSetupStart {
        sent.append(params)
        return try JSONDecoder().decode(ProjectSetupStart.self, from: Data(#"{"result":"started","operation_id":"op1"}"#.utf8))
    }
    func projectSetupOperation(_ operationID: String) async throws -> ProjectSetupOperation? { polls.isEmpty ? nil : polls.removeFirst() }
    func cancelProjectSetup(_ operationID: String) async throws -> Bool { cancels.append(operationID); return true }
}

@Test func theFakeServiceSeesOnlyWhatTheFormSends() async throws {
    let fake = FakeSetup(polls: [ProjectSetupOperation(operationID: "op1", path: "/u/code/app", state: .done, project: .init(id: "8A9B7C6D-0000-4000-8000-000000000001"))])
    guard case .setUp(let form) = ProjectAddDecision.decide(try await fake.inspectProject(path: "/u/code/app")) else { return }
    let start = try await fake.setUpProject(form.params)
    #expect(start.result == "started" && start.operationID == "op1")
    #expect(await fake.sent == [form.params])
    #expect(try await fake.projectSetupOperation("op1")?.projectID != nil)
    let refused = try JSONDecoder().decode(ProjectSetupStart.self, from: Data(#"{"result":"refused","reason":"busy","detail":"x"}"#.utf8))
    #expect(refused.operationID == nil && ProjectSetupText.reasonText(refused.reason, detail: refused.detail).contains("another folder"))
}

/// A task service whose inspect lane is taken `busy` times, then answers.
private actor BusyInspect: ProjectSetupRunning {
    var busy: Int
    var asked = 0
    init(busy: Int) { self.busy = busy }
    func inspectProject(path: String) async throws -> ProjectInspection {
        asked += 1
        if busy > 0 { busy -= 1; throw RuntimeFailure("Another folder is being inspected", code: "busy") }
        return try inspection(folderReply)
    }
    func setUpProject(_ params: [String: JSONValue]) async throws -> ProjectSetupStart { throw RuntimeFailure("unused") }
    func projectSetupOperation(_ operationID: String) async throws -> ProjectSetupOperation? { nil }
    func cancelProjectSetup(_ operationID: String) async throws -> Bool { false }
}

@Test func aBusyInspectIsAskedAgainThenSaidPlainly() async throws {
    let quick: [Duration] = [.milliseconds(1), .milliseconds(1), .milliseconds(1)]
    let recovers = BusyInspect(busy: 2)
    #expect(try await recovers.inspectRetrying(path: "/u/code/app", delays: quick).kind == .folder)
    #expect(await recovers.asked == 3)
    let stays = BusyInspect(busy: 10)
    do {
        _ = try await stays.inspectRetrying(path: "/u/code/app", delays: quick)
        Issue.record("no refusal")
    } catch let failure as RuntimeFailure {
        #expect(failure.message == ProjectSetupText.inspectBusy && !failure.message.contains("inspection"))
        #expect(AtlasIssue(failure.message).message == ProjectSetupText.inspectBusy)
    }
    #expect(await stays.asked == 4)
    #expect(ProjectSetupLimits.busyRetries == [.milliseconds(250), .milliseconds(500), .milliseconds(500)])
}
