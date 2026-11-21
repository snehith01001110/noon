import Foundation
import Testing
@testable import AtlasCore

@Test func framingSurvivesEveryByteBoundary() throws {
    let source = "{\"text\":\"日本語 🌏\"}\n{\"second\":true}\n"
    let bytes = Array(source.utf8)
    for split in 0...bytes.count {
        var framer = LineFramer()
        let frames = try framer.append(Data(bytes[..<split])) + framer.append(Data(bytes[split...]))
        #expect(frames.count == 2)
        #expect(try JSONDecoder().decode(JSONValue.self, from: frames[0])["text"] == .string("日本語 🌏"))
    }
}
@Test func framingRejectsOversizedPartialAndCompleteFrames() throws {
    var partial = LineFramer(limit: 8)
    #expect(throws: RuntimeFailure.self) { try partial.append(Data(repeating: 65, count: 9)) }
    var complete = LineFramer(limit: 8)
    #expect(throws: RuntimeFailure.self) { try complete.append(Data("123456789\n".utf8)) }
}
@Test func sessionDecodingFailsOnUnknownLifecycleState() throws {
    let json = #"{"id":"a","project_id":"p","title":"t","provider":"Shell","program":"/bin/sh","args":[],"workspace":"/tmp/w","branch":"atlas/a","state":"future-state","created_at":0,"attention":false}"#
    #expect(throws: (any Error).self) { try JSONDecoder().decode(SessionRecord.self, from: Data(json.utf8)) }
}
@Test func oldSessionsDecodeWithoutProviderOrReviewMetadata() throws {
    let json = #"{"id":"a","project_id":"p","title":"t","provider":"Shell","program":"/bin/sh","args":[],"workspace":"/tmp/w","branch":"atlas/a","state":"running","created_at":0,"attention":false}"#
    let value = try JSONDecoder().decode(SessionRecord.self, from: Data(json.utf8))
    #expect(value.baseCommit == nil)
    #expect(value.draftID == nil)
    #expect(value.statusLabel == "Terminal open")
}
@Test(.enabled(if: ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] != nil, "Set ATLAS_RUNTIME to run the real bridge test")) func bridgeUsesBundledProtocolAndPersistsData() async throws {
    guard let binary = ProcessInfo.processInfo.environment["ATLAS_RUNTIME"] else { return }
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let client = try RuntimeClient(executable: URL(fileURLWithPath: binary), dataDirectory: directory)
    try await client.handshake()
    let snapshot = try await client.snapshot()
    #expect(snapshot.projects.isEmpty)
    let providers = try await client.request("providers").decode([ProviderDescriptor].self)
    #expect(providers.contains { $0.name == "Shell" && $0.program != nil })
    do { _ = try await client.request("unknown"); Issue.record("Unknown method succeeded") }
    catch { #expect(error.localizedDescription.contains("unknown method")) }
    try await client.shutdown()
}

@Test func unresponsiveRuntimeTimesOutAndRejectsFurtherRequests() async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("unresponsive-runtime")
    try Data("#!/bin/sh\nexec /bin/sleep 30\n".utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    do { _ = try await client.request("hello", timeout: 0.05); Issue.record("Missing response did not time out") }
    catch { #expect(error.localizedDescription.contains("timed out")) }
    do { _ = try await client.request("hello"); Issue.record("Closed connection accepted work") }
    catch { #expect(error.localizedDescription.contains("disconnected")) }
}

@Test func delayedActivityCannotTerminateBridgeOrAccumulateRequestsAndLateReplyRecovers() async throws {
    let directory = atlasFixtureDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let executable = directory.appendingPathComponent("delayed-activity-runtime")
    let script = #"""
    #!/bin/sh
    count=0
    held=
    while IFS= read -r line; do
      id=$(printf '%s' "$line" | /usr/bin/sed -E 's/.*"id":"([^"]+)".*/\1/')
      case "$line" in
        *'"method":"activity.read"'*)
          count=$((count + 1))
          if [ "$count" -eq 1 ]; then held=$id; continue; fi ;;
        *'"method":"release"'*)
          printf '{"version":1,"id":"%s","result":{}}\n' "$held" ;;
      esac
      printf '{"version":1,"id":"%s","result":{"pid":%s,"activity_count":%s}}\n' "$id" "$$" "$count"
      case "$line" in *'"method":"shutdown"'*) exit 0 ;; esac
    done
    """#
    try Data((script + "\n").utf8).write(to: executable)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: executable.path)
    let client = try RuntimeClient(executable: executable, dataDirectory: directory.appendingPathComponent("state"))
    let before = try await client.request("ping")
    do { _ = try await client.request("activity.read", timeout: 0.05); Issue.record("Activity should time out") }
    catch { #expect(error.localizedDescription.contains("taking longer than expected")) }
    for _ in 0..<40 {
        do { _ = try await client.request("activity.read", timeout: 0.05); Issue.record("Outstanding activity was duplicated") }
        catch { #expect(error.localizedDescription.contains("pending")) }
    }
    let during = try await client.request("ping")
    #expect(during["pid"] == before["pid"] && during["activity_count"] == .number(1))
    _ = try await client.request("release")
    let recovered = try await client.request("activity.read")
    #expect(recovered["pid"] == before["pid"] && recovered["activity_count"] == .number(2))
    try await client.shutdown()
}

private func preflightJSON(result: String, reason: String? = nil, excluded: String = "0", onBranch: Bool = true,
                           checkout: String = "project_root", conflicts: String = "[]", truncated: Bool = false) -> Data {
    let reasonValue = reason.map { "\"\($0)\"" } ?? "null"
    return Data(#"{"session_id":"s","source_ref":"refs/heads/atlas/s","source_commit":"aaaaaaaaaaaa","base_commit":"b","workspace_on_session_branch":\#(onBranch),"excluded_uncommitted":\#(excluded),"target_ref":"refs/heads/main","target_commit":"cccccccccccc","target_checkout":"\#(checkout)","merge_base":"b","result":"\#(result)","reason":\#(reasonValue),"conflicts":\#(conflicts),"conflicts_truncated":\#(truncated),"observed_at":1}"#.utf8)
}
@Test func integrationPreflightDecodesResultsAndLabels() throws {
    let clean = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "clean"))
    #expect(clean.result == .clean && clean.targetName == "main" && clean.summary == "Merges into main with no text conflicts" && clean.notes.isEmpty)
    let conflicts = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "conflicts",
        conflicts: #"[{"id":"YQ==","path":"a","kinds":["contents"]}]"#))
    #expect(conflicts.summary == "1 conflicting file with main" && conflicts.conflicts.first?.kinds == ["contents"])
    let truncated = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "conflicts",
        conflicts: #"[{"id":"YQ==","path":"a","kinds":[]}]"#, truncated: true))
    #expect(truncated.summary == "1+ conflicting files with main")
    for (result, expected) in [("up_to_date", IntegrationPreflight.Outcome.upToDate), ("no_commits", .noCommits), ("stale", .stale)] {
        #expect(try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: result)).result == expected)
    }
    let unavailable = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "unavailable", reason: "filtered_content"))
    #expect(unavailable.summary.contains("Git filter"))
    let untrackedJSON = String(decoding: preflightJSON(result: "unavailable", reason: "untracked_in_target"), as: UTF8.self)
        .replacingOccurrences(of: #""observed_at":1"#, with: #""observed_at":1,"target_worktree":"/r","target_untracked":[".env"]"#)
    let untracked = try JSONDecoder().decode(IntegrationPreflight.self, from: Data(untrackedJSON.utf8))
    #expect(untracked.summary == "The merge would replace .env in /r, which Git doesn’t track. Move it aside, then check again")
    #expect(!untracked.canMerge)
    let unknownReason = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "unavailable", reason: "future"))
    #expect(unknownReason.summary == "Merge check unavailable")
}
@Test func integrationPreflightNamesNonBranchTargetsAndDetectsMovedSource() throws {
    let remote = try JSONDecoder().decode(IntegrationPreflight.self, from: Data(String(decoding: preflightJSON(result: "unavailable", reason: "target_not_local_branch"), as: UTF8.self)
        .replacingOccurrences(of: "refs/heads/main", with: "refs/remotes/origin/main").utf8))
    #expect(remote.summary == "The project is on refs/remotes/origin/main, not a local branch")
    let check = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "clean"))
    #expect(check.sourceMoved(workspaceHead: "dddddddddddd", observedAt: 2))
    #expect(!check.sourceMoved(workspaceHead: "aaaaaaaaaaaa", observedAt: 2))
    #expect(!check.sourceMoved(workspaceHead: "dddddddddddd", observedAt: 1), "a review older than the check is not evidence")
    #expect(!check.sourceMoved(workspaceHead: nil, observedAt: nil))
    let offBranch = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "clean", onBranch: false))
    #expect(!offBranch.sourceMoved(workspaceHead: "dddddddddddd", observedAt: 2), "workspace HEAD is not the session branch")
}
@Test func integrationPreflightNotesAndFailClosedDecoding() throws {
    let excluded = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "clean", excluded: "2", onBranch: false, checkout: "atlas_workspace"))
    #expect(excluded.notes.count == 3 && excluded.notes[0].hasPrefix("2 uncommitted files aren’t included"))
    let unknownCount = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "clean", excluded: "null"))
    #expect(unknownCount.excludedUncommitted == nil && unknownCount.notes.first?.contains("couldn’t be counted") == true)
    let missing = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "unavailable", reason: "source_missing", excluded: "null"))
    #expect(missing.summary.contains("task’s branch is missing") && missing.notes.first?.contains("no commit") == true
            && missing.notes.first != unknownCount.notes.first)
    #expect(throws: (any Error).self) { try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "merged")) }
    #expect(throws: (any Error).self) { try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "clean", checkout: "elsewhere")) }
}

private func attemptJSON(state: String, skipHooks: Bool = false, extra: String = "") -> Data {
    Data(#"{"request_id":"r","session_id":"s","project_id":"p","target_ref":"refs/heads/main","expected_source":"aaaaaaaaaaaa","expected_target":"cccccccccccc","skip_hooks":\#(skipHooks),"worktree":"/repo","state":"\#(state)","reason":null,"detail":null,"result_commit":"dddddddddddddddd","tree_matches_preflight":true,"output_truncated":false,"created_at":1,"updated_at":2\#(extra)}"#.utf8)
}
@Test func integrationAttemptStatesAndSummaries() throws {
    let done = try JSONDecoder().decode(IntegrationAttempt.self, from: attemptJSON(state: "completed"))
    #expect(done.state == .completed && !done.state.isPending && done.summary == "Merged into main as dddddddddd" && done.output == nil)
    let merging = try JSONDecoder().decode(IntegrationAttempt.self, from: attemptJSON(state: "merging"))
    #expect(merging.state.isPending && merging.summary.contains("running hooks"))
    let skipping = try JSONDecoder().decode(IntegrationAttempt.self, from: attemptJSON(state: "merging", skipHooks: true))
    #expect(!skipping.summary.contains("hooks"))
    let attention = try JSONDecoder().decode(IntegrationAttempt.self, from: attemptJSON(state: "needs_attention", extra: #","output":"hook said no""#))
    #expect(attention.state == .needsAttention && attention.output == "hook said no")
    let future = try JSONDecoder().decode(IntegrationAttempt.self, from: attemptJSON(state: "a_future_state"))
    #expect(future.state == .unknown && future.summary.contains("check main in Git"), "unrecognized states must not look successful")
}
@Test func aLandingSeenOutsideNoonDecodesAsMerged() throws {
    // OG1: the row a merge made in a terminal gets, as the runtime sends it.
    let row = #"{"request_id":"outside:s:dddddddddddddddd","session_id":"s","project_id":"p","target_ref":"refs/heads/main","expected_source":"dddddddddddddddd","expected_target":"cccccccccccc","skip_hooks":false,"worktree":null,"state":"completed","reason":null,"detail":null,"result_commit":"dddddddddddddddd","result_tree":null,"preflight_tree":null,"tree_matches_preflight":null,"output":null,"output_truncated":false,"output_sha256":null,"created_at":5,"updated_at":5}"#
    let landed = try JSONDecoder().decode(IntegrationAttempt.self, from: Data(row.utf8))
    #expect(landed.state == .completed && landed.summary == "Merged into main as dddddddddd" && landed.worktree == nil)
    let snapshot = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[],"integrations":[\#(row)],"integrated":[{"session_id":"s","target_ref":"refs/heads/main"}]}"#.utf8))
    #expect(snapshot.integrations.first?.requestID == "outside:s:dddddddddddddddd" && snapshot.integrated?.first?.targetName == "main")
}
@Test func snapshotsWithoutIntegrationsStillDecode() throws {
    let old = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[]}"#.utf8))
    #expect(old.integrations.isEmpty)
    let current = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[],"integrations":[\#(String(decoding: attemptJSON(state: "completed"), as: UTF8.self))]}"#.utf8))
    #expect(current.integrations.first?.state == .completed && current.integrated == nil)
    let labeled = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[],"integrations":[],"integrated":[{"session_id":"s","target_ref":"refs/heads/main"}]}"#.utf8))
    #expect(labeled.integrated == [.init(sessionID: "s", targetRef: "refs/heads/main")] && labeled.integrated?.first?.targetName == "main")
}
@Test func onlyCleanChecksOfCheckedOutBranchesCanMerge() throws {
    let clean = try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "clean"))
    #expect(clean.canMerge && clean.targetWorktree == nil)
    for (result, checkout) in [("conflicts", "project_root"), ("up_to_date", "project_root"), ("clean", "none"), ("clean", "atlas_workspace")] {
        #expect(!(try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: result, checkout: checkout))).canMerge)
    }
    #expect(try JSONDecoder().decode(IntegrationPreflight.self, from: preflightJSON(result: "clean", checkout: "linked_worktree")).canMerge)
    // A dirty target worktree is known before confirmation; unknown (null) still lets the runtime decide.
    func withDirty(_ value: String) throws -> IntegrationPreflight {
        let json = String(decoding: preflightJSON(result: "clean"), as: UTF8.self)
            .replacingOccurrences(of: #""merge_base":"b""#, with: #""merge_base":"b","target_worktree":"/repo","target_worktree_dirty":\#(value)"#)
        return try JSONDecoder().decode(IntegrationPreflight.self, from: Data(json.utf8))
    }
    let dirty = try withDirty("true")
    #expect(!dirty.canMerge && dirty.notes == ["/repo has uncommitted changes. Commit or stash them, then check again."])
    #expect(try withDirty("false").canMerge && withDirty("null").canMerge)
}

@Test func projectFolderConfirmationIsBackwardCompatible() throws {
    let old = try JSONValue.object(["id": .string("p"), "name": .string("Project"), "path": .string("/fixture")]).decode(ProjectRecord.self)
    #expect(old.requiresFolderConfirmation == nil)
    let legacy = try JSONValue.object(["id": .string("p"), "name": .string("Project"), "path": .string("/fixture"), "requires_folder_confirmation": .bool(true)]).decode(ProjectRecord.self)
    #expect(legacy.requiresFolderConfirmation == true)
}

@Test func snapshotsCarryEachTasksLastTouchFromRuntimesThatKeepIt() throws {
    let old = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[]}"#.utf8))
    #expect(old.lastTouches == nil && SessionLastTouch.touches(old.lastTouches, of: ["s"]).isEmpty)
    let file = Data("src/a.swift".utf8).base64EncodedString()
    let current = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"""
        {"projects":[],"drafts":[],"sessions":[],"last_touches":{
          "s":{"file_id":"\#(file)","kind":"read","at":10,"seq":4},
          "gone":{"file_id":"\#(file)","kind":"edit","at":11,"seq":5},
          "odd":{"file_id":"\#(file)","kind":"glance","at":12,"seq":6},
          "unsafe":{"file_id":"\#(Data("../x".utf8).base64EncodedString())","kind":"read","at":13,"seq":7},
          "broken":{"file_id":7}}}
        """#.utf8))
    #expect(current.lastTouches?["broken"] == nil && current.lastTouches?.count == 4, "a bad entry costs only itself")
    let touches = SessionLastTouch.touches(current.lastTouches, of: ["s", "odd", "unsafe"])
    #expect(touches == ["s": ArchitectureTouch(path: Array("src/a.swift".utf8), seq: 4, at: 10, kind: .read)],
            "only shown tasks, known kinds and safe paths")
}

@Test func snapshotsCarryEachTasksWorkOutsideItsWorkspace() throws {
    let old = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[]}"#.utf8))
    #expect(old.outside == nil)
    let current = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"""
        {"projects":[],"drafts":[],"sessions":[],"outside":{
          "s":{"reads":2,"searches":0,"edits":3,"at":1000000},
          "e":{"edits":1,"at":5},
          "broken":{"edits":"x"}}}
        """#.utf8))
    #expect(current.outside?.count == 2, "a bad entry costs only itself")
    let s = try #require(current.outside?["s"])
    #expect(s == SessionOutside(reads: 2, searches: 0, edits: 3, at: 1_000_000))
    #expect(s.sentence(ago: "1 min ago") == "Working outside its workspace (3 edits, 2 reads, 1 min ago)")
    #expect(current.outside?["e"]?.sentence(ago: "now") == "Working outside its workspace (1 edit, now)")
    #expect(s.isRecent(now: 1_000_000 + 60_000) && !s.isRecent(now: 1_000_000 + 11 * 60_000))
}

@Test func snapshotsSayWhichTerminalTasksLookBusy() throws {
    let old = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[]}"#.utf8))
    #expect(old.busy == nil, "older runtimes: the map's live touches decide")
    let current = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[],"busy":["t"]}"#.utf8))
    #expect(current.busy == ["t"])
}

@Test func snapshotsSayWhichTasksWaitTheirTurnForAWorkspace() throws {
    let old = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[]}"#.utf8))
    #expect(old.queued == nil)
    let current = try JSONDecoder().decode(RuntimeSnapshot.self, from: Data(#"{"projects":[],"drafts":[],"sessions":[],"queued":["q", 7]}"#.utf8))
    #expect(current.queued == ["q"], "entry by entry")
}
