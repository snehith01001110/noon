import Foundation
import Testing
@testable import AtlasCore

// PL12: a remote's address to its web pages, the branch's readable name.

@Test func remoteAddressesBecomeTheirWebHomesWithoutCredentials() {
    let cases: [(String, String?, RemoteWeb.Host?)] = [
        ("git@github.com:snehith/atlas.git", "https://github.com/snehith/atlas", .github),
        ("https://github.com/snehith/atlas.git", "https://github.com/snehith/atlas", .github),
        ("https://user:ghp_secret@github.com/snehith/atlas", "https://github.com/snehith/atlas", .github),
        ("ssh://git@github.com:22/snehith/atlas.git", "https://github.com/snehith/atlas", .github),
        ("git@github.example.com:team/tool.git", "https://github.example.com/team/tool", .github),
        ("https://gitlab.com/group/sub/project.git", "https://gitlab.com/group/sub/project", .gitlab),
        ("https://code.internal:8443/team/tool.git", "https://code.internal:8443/team/tool", .unknown),
        ("git@bitbucket.org:team/repo.git", "https://bitbucket.org/team/repo", .bitbucket),
        ("/srv/git/bare.git", nil, nil),
        ("file:///srv/git/bare.git", nil, nil),
        ("../other", nil, nil),
    ]
    for (address, home, kind) in cases {
        let web = RemoteWeb(remote: address)
        #expect(web?.home?.absoluteString == home, "\(address)")
        #expect(web?.kind == kind, "\(address)")
        #expect(web.map { !$0.home!.absoluteString.contains("secret") } ?? true)
    }
}

@Test func comparePagesForEachHostAndNoneForAnUnknownOne() {
    let github = RemoteWeb(remote: "git@github.com:o/r.git")!
    #expect(github.compare(base: "main", branch: "noon/fix-login-ab12")?.absoluteString
            == "https://github.com/o/r/compare/main...noon/fix-login-ab12?expand=1")
    let gitlab = RemoteWeb(remote: "https://gitlab.com/g/r.git")!
    #expect(gitlab.compare(base: "main", branch: "noon/x-1")?.absoluteString
            == "https://gitlab.com/g/r/-/merge_requests/new?merge_request%5Bsource_branch%5D=noon/x-1&merge_request%5Btarget_branch%5D=main")
    let bitbucket = RemoteWeb(remote: "git@bitbucket.org:t/r.git")!
    #expect(bitbucket.compare(base: "main", branch: "noon/x-1")?.absoluteString == "https://bitbucket.org/t/r/pull-requests/new?source=noon/x-1&dest=main")
    #expect(RemoteWeb(remote: "https://code.internal/t/r")!.compare(base: "main", branch: "x") == nil)
}

@Test func theBranchNameIsAReadableSlugAndAValidRef() {
    #expect(BranchName.suggested(title: "Fix the login bug!", sessionID: "AB12cd34-…") == "noon/fix-the-login-bug-ab12")
    #expect(BranchName.suggested(title: "  ¿Qué? 日本語 ", sessionID: "9f00") == "noon/qu-9f00")
    #expect(BranchName.suggested(title: "日本語", sessionID: "9f00") == "noon/task-9f00")
    let long = BranchName.suggested(title: String(repeating: "word ", count: 30), sessionID: "abcd")
    #expect(long.count <= "noon/".count + 40 + 5 && !long.contains("--") && BranchName.isValid(long))
    for bad in ["", "-x", "a..b", "a b", "x.lock", "a~1", "a:b", "x/", "a@{b"] { #expect(!BranchName.isValid(bad), "\(bad)") }
    #expect(BranchName.isValid("noon/fix-the-login-bug-ab12"))
}
