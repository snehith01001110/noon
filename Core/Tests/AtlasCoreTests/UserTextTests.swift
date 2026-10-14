import Testing
@testable import AtlasCore

@Test func busyAndHungRuntimesAreExplainedPlainly() {
    let busy = AtlasIssue("Runtime request 'session.stop' is taking longer than expected; the runtime will still apply it, in order. Other terminals remain available.")
    #expect(busy.message.contains("busy") && busy.message.contains("other tasks keep running"))
    #expect(AtlasIssue("Starting the task is taking longer than expected. It will appear in Tasks when ready, or Atlas will say why it couldn’t start.").message.contains("busy"))
    #expect(AtlasIssue("Too many pending runtime requests").message.contains("busy"))
    #expect(AtlasIssue("The runtime hasn’t responded for 120 seconds. Connection closed; workspaces retained.").message.contains("stopped responding"))
    #expect(AtlasIssue("Runtime is disconnected. Restart Atlas to reconnect.").message.contains("lost its connection"))
    #expect(AtlasIssue("Atlas isn’t connected to its task service yet.").message.contains("lost its connection"))
    #expect(AtlasIssue("Repository identity changed at /x").message.contains("replaced"))
    #expect(AtlasIssue("choose an installed executable").message == "choose an installed executable")
}

@Test func coverageUsesNamesPeopleRecognize() {
    #expect(ArchitectureCoverageText.analyzer("web_imports") == "JavaScript and TypeScript imports")
    #expect(ArchitectureCoverageText.analyzer("go_grpc") == "Go gRPC calls")
    #expect(ArchitectureCoverageText.analyzer("future_adapter") == "future_adapter")
    #expect(ArchitectureCoverageText.status(.supported) == "complete" && ArchitectureCoverageText.status(.unsupported) == "not analyzed")
}
