//! `launch`'s tests (moved out to keep `launch.rs` under the size ratchet).

use super::*;

fn facts(files: &[(&str, &str)]) -> Facts {
    let mut f = Facts::default();
    for (path, source) in files {
        read(
            path.as_bytes(),
            source.as_bytes(),
            Instant::now() + Duration::from_secs(10),
            &mut f,
        );
    }
    f
}

const CLIENT: &str = r#"
public final class Client {
    private let process = Process()
    public init(executable: URL, dataDirectory: URL) throws {
        process.executableURL = executable
        try process.run()
    }
}
"#;

#[test]
fn a_lookup_passed_to_a_launching_initializer_is_followed() {
    let app = r#"
final class Store {
    func start() {
        Task {
            guard let executable = Bundle.main.url(forAuxiliaryExecutable: "tool") else { return }
            let client = try Client(executable: executable, dataDirectory: directory)
        }
    }
}
"#;
    let f = facts(&[("App/Store.swift", app), ("Core/Client.swift", CLIENT)]);
    assert_eq!(f.lookups.len(), 1);
    let lookup = &f.lookups[0];
    assert_eq!(lookup.name, "tool");
    assert_eq!(lookup.calls.len(), 1);
    assert_eq!(lookup.calls[0].0, "Client");
    let launcher = &f.launchers["Client"][0];
    assert_eq!(launcher.label, "executable");
    assert_eq!(launcher.steps.len(), 4);
}

#[test]
fn rebinding_interpolation_and_unrun_processes_are_not_followed() {
    let shadowed = r#"
func start() {
    guard let executable = Bundle.main.url(forAuxiliaryExecutable: "tool") else { return }
    let executable2 = executable
    if let executable = other { _ = try Client(executable: executable, dataDirectory: d) }
}
"#;
    let f = facts(&[("a.swift", shadowed), ("c.swift", CLIENT)]);
    assert!(f.lookups.is_empty() || f.lookups[0].calls.is_empty());
    let interpolated = r#"func s() { let x = Bundle.main.url(forAuxiliaryExecutable: "t\(n)") }"#;
    assert!(facts(&[("b.swift", interpolated)]).lookups.is_empty());
    let unrun = r#"
public final class Client {
    private let process = Process()
    public init(executable: URL) { process.executableURL = executable }
}
"#;
    assert!(facts(&[("c.swift", unrun)]).launchers.is_empty());
}

#[test]
fn types_are_counted_in_one_pass_over_the_text() {
    let a: &[u8] =
        b"final class Client {}\nextension Client {}\nlet ClientX = 1 // class Clientele";
    let b: &[u8] = b"struct  Client<T> {}\ntypealias Other = Client";
    let index = TypeIndex::build(&[a, b]);
    assert_eq!(index.counts("Client"), Some((2, 1)));
    assert_eq!(index.counts("Clientele"), Some((1, 0)));
    assert_eq!(index.counts("Other"), Some((1, 0)));
    assert_eq!(index.counts(&"A".repeat(300)), None);
}

/// The launch chains a set of files gives, as (lookup name, type) pairs.
fn chains(files: &[(&str, &str)]) -> Vec<(String, String)> {
    let f = facts(files);
    let texts: Vec<&[u8]> = files.iter().map(|(_, s)| s.as_bytes()).collect();
    let index = TypeIndex::build(&texts);
    let mut out = Vec::new();
    for l in &f.lookups {
        for (t, _, passed, _) in &l.calls {
            let parsed = (
                f.declared.get(t).copied().unwrap_or(0),
                f.extended.get(t).copied().unwrap_or(0),
            );
            let launches = f
                .launchers
                .get(t)
                .into_iter()
                .flatten()
                .any(|x| &x.label == passed);
            if parsed.0 == 1 && index.counts(t) == Some(parsed) && launches {
                out.push((l.name.clone(), t.clone()));
            }
        }
        for _ in &l.direct {
            out.push((l.name.clone(), "Process".into()));
        }
    }
    out
}

#[test]
fn each_binding_of_a_guard_follows_its_own_lookup() {
    let app = r#"
func start() throws {
    guard let helper = Bundle.main.url(forAuxiliaryExecutable: "helper"),
          let runtime = Bundle.main.url(forAuxiliaryExecutable: "runtime") else { return }
    _ = try Client(executable: helper, dataDirectory: d)
    print(runtime)
}
"#;
    assert_eq!(
        chains(&[("a.swift", app), ("c.swift", CLIENT)]),
        [("helper".to_owned(), "Client".to_owned())]
    );
}

#[test]
fn captures_tuples_and_typealiases_withhold_the_claim() {
    let lookup =
        r#"guard let runtime = Bundle.main.url(forAuxiliaryExecutable: "runtime") else { return }"#;
    let capture = format!("func s() throws {{\n{lookup}\nlet go = {{ [runtime = other] in _ = try? Client(executable: runtime, dataDirectory: d) }}\n}}");
    let tuple = format!("func s() throws {{\n{lookup}\ndo {{ let (runtime, _) = (other, 1); _ = try Client(executable: runtime, dataDirectory: d) }}\n}}");
    let alias = format!("struct Store {{ typealias Client = Fake\nfunc s() throws {{\n{lookup}\n_ = try Client(executable: runtime, dataDirectory: d)\n}} }}");
    for app in [capture, tuple, alias] {
        assert!(
            chains(&[("a.swift", &app), ("c.swift", CLIENT)]).is_empty(),
            "{app}"
        );
    }
}

#[test]
fn later_clauses_of_if_guard_and_while_rebind() {
    let lookup =
        r#"guard let runtime = Bundle.main.url(forAuxiliaryExecutable: "runtime") else { return }"#;
    let forms = [
        "if let a = Optional(1), let runtime = Optional(other) { _ = try Client(executable: runtime, dataDirectory: d) }",
        "while let a = Optional(1), let runtime = it.next() { _ = try Client(executable: runtime, dataDirectory: d) }",
        "let go = { guard let a = Optional(1), let runtime = Optional(other) else { return }; _ = try? Client(executable: runtime, dataDirectory: d) }",
    ];
    for form in forms {
        let app = format!("func s() throws {{\n{lookup}\n{form}\n}}");
        assert!(
            chains(&[("a.swift", &app), ("c.swift", CLIENT)]).is_empty(),
            "{form}"
        );
    }
    let client = r#"
public final class Client {
    private let process = Process()
    public init(executable: URL, dataDirectory: URL) throws {
        if let a = Optional(1), let executable = Optional(dataDirectory) { process.executableURL = executable }
        try process.run()
    }
}
"#;
    assert!(facts(&[("c.swift", client)]).launchers.is_empty());
}

/// SM26: the app's current shape. The lookup's constant goes through a
/// tuple into a deferred `let`, assigned in each branch, and the
/// initializer runs in a loop inside a closure.
const STORE: &str = r#"
final class Store {
    func connect(first: Bool) {
        polling = Task { [weak self] in
            do {
                let executable: URL, directory: URL, flag: Bool
                if let location = saved, !first {
                    (executable, directory, flag) = (location.executable, location.directory, false)
                } else {
                    guard let bundled = Bundle.main.url(forAuxiliaryExecutable: "runtime") else { throw Failure() }
                    (executable, directory, flag) = (bundled, Folder.data, true)
                    saved = (bundled, directory)
                }
                var client: Client! = nil
                while client == nil {
                    let candidate = try Client(executable: executable, dataDirectory: directory)
                    client = candidate
                }
            } catch {}
        }
    }
}
"#;

#[test]
fn a_deferred_let_assigned_through_a_tuple_is_followed() {
    assert_eq!(
        chains(&[("a.swift", STORE), ("c.swift", CLIENT)]),
        [("runtime".to_owned(), "Client".to_owned())]
    );
    // The proof walks through the assignment and the declaration.
    let f = facts(&[("a.swift", STORE), ("c.swift", CLIENT)]);
    let claims: Vec<&str> = f.lookups[0].calls[0]
        .3
        .iter()
        .map(|(_, _, c)| c.as_str())
        .collect();
    assert_eq!(
        claims,
        [
            "assigns it to executable",
            "executable is a local declared with let, assigned once",
            "passes executable to Client(executable:)"
        ]
    );
    // A direct assignment is followed too.
    let direct = STORE.replace(
        "(executable, directory, flag) = (bundled, Folder.data, true)",
        "executable = bundled; directory = Folder.data; flag = true",
    );
    assert_eq!(
        chains(&[("a.swift", &direct), ("c.swift", CLIENT)]).len(),
        1
    );
}

#[test]
fn deferred_lets_that_could_launch_something_else_are_not_followed() {
    let cases = [
        // Mutable: it could be replaced before the call.
        (
            "let executable: URL, directory: URL, flag: Bool",
            "var executable: URL\n                let directory: URL, flag: Bool",
        ),
        // Rebound in the loop.
        (
            "let candidate = try Client(",
            "let executable = other\n                    let candidate = try Client(",
        ),
        // The constant twice in the tuple.
        ("(bundled, Folder.data, true)", "(bundled, bundled, true)"),
        // A second assignment of the constant.
        (
            "saved = (bundled, directory)",
            "saved = (bundled, directory); other = bundled",
        ),
    ];
    for (from, to) in cases {
        let app = STORE.replace(from, to);
        assert_ne!(app, STORE, "{from}");
        assert!(
            chains(&[("a.swift", &app), ("c.swift", CLIENT)]).is_empty(),
            "{to}"
        );
    }
    // The call only in the other branch, before any assignment of the constant.
    let other = r#"
func s(first: Bool) throws {
    let executable: URL
    if first {
        executable = other
        _ = try Client(executable: executable, dataDirectory: d)
    } else {
        guard let bundled = Bundle.main.url(forAuxiliaryExecutable: "runtime") else { return }
        executable = bundled
    }
}
"#;
    assert!(chains(&[("a.swift", other), ("c.swift", CLIENT)]).is_empty());
    // The assigning path leaves before the call: `return`, `throw`, or a
    // `guard`'s `else`, which must exit.
    for exit in ["return", "throw Failure(executable)"] {
        let early = format!(
            "func s(first: Bool) throws {{\n    let executable: URL\n    if first {{\n        guard let bundled = Bundle.main.url(forAuxiliaryExecutable: \"runtime\") else {{ return }}\n        executable = bundled\n        print(executable)\n        {exit}\n    }} else {{ executable = other }}\n    _ = try Client(executable: executable, dataDirectory: d)\n}}\n"
        );
        assert!(
            chains(&[("a.swift", &early), ("c.swift", CLIENT)]).is_empty(),
            "{exit}"
        );
    }
    let guarded = r#"
func t(ok: Bool) throws {
    let executable: URL
    guard ok else {
        guard let bundled = Bundle.main.url(forAuxiliaryExecutable: "runtime") else { return }
        executable = bundled
        log(executable)
        return
    }
    executable = other
    _ = try Client(executable: executable, dataDirectory: d)
}
"#;
    assert!(chains(&[("a.swift", guarded), ("c.swift", CLIENT)]).is_empty());
    // A comment can't shift a tuple position.
    let commented = STORE.replace(
        "(executable, directory, flag) = (bundled, Folder.data, true)",
        "(// c\n executable, directory, flag) = (other, bundled // c\n, true)",
    );
    assert!(chains(&[("a.swift", &commented), ("c.swift", CLIENT)]).is_empty());
    // Declared outside the closure that assigns it.
    let outside = r#"
func s() throws {
    let executable: URL
    let go = {
        guard let bundled = Bundle.main.url(forAuxiliaryExecutable: "runtime") else { return }
        executable = bundled
    }
    go()
    _ = try Client(executable: executable, dataDirectory: d)
}
"#;
    assert!(chains(&[("a.swift", outside), ("c.swift", CLIENT)]).is_empty());
}

#[test]
fn initializers_with_a_replaced_or_ambiguous_process_do_not_launch() {
    let twice = r#"
public final class Client {
    private let process = Process()
    public init(executable: URL, dataDirectory: URL) throws {
        process.executableURL = executable
        process.executableURL = dataDirectory
        try process.run()
    }
}
"#;
    let shadow = r#"
public final class Client {
    private let process = Process()
    public init(executable: URL, dataDirectory: URL) throws {
        let process = Process()
        process.executableURL = executable
        try self.process.run()
    }
}
"#;
    let captured = r#"
public final class Client {
    private let process = Process()
    public init(executable: URL, dataDirectory: URL) throws {
        let configure = { [executable = dataDirectory] in self.process.executableURL = executable }
        configure()
        try process.run()
    }
}
"#;
    for client in [twice, shadow, captured] {
        assert!(
            facts(&[("c.swift", client)]).launchers.is_empty(),
            "{client}"
        );
    }
}

#[test]
fn swiftpm_manifests_that_narrow_sources_are_uncertain() {
    use crate::architecture::inventory::{Inventory, Stats};
    let inventory = |manifest: &str| Inventory {
        entries: Vec::new(),
        kept: [(b"Pkg/Package.swift".to_vec(), manifest.as_bytes().to_vec())]
            .into_iter()
            .collect(),
        head: String::new(),
        index_sha256: String::new(),
        stamps_sha256: String::new(),
        stats: Stats::default(),
        peripheral: Default::default(),
        attributes_unread: false,
    };
    let manifest_filters =
        |i: &Inventory, dir: &[u8]| manifest_filters(i, dir, &mut BTreeMap::new());
    assert!(manifest_filters(
        &inventory(r#".executableTarget(name: "App", exclude: ["x.swift"])"#),
        b"Pkg/Sources/App"
    ));
    assert!(manifest_filters(
        &inventory(r#".target(name: "App", sources: ["a"])"#),
        b"Pkg/Sources/App"
    ));
    assert!(!manifest_filters(
        &inventory(r#".executableTarget(name: "App")"#),
        b"Pkg/Sources/App"
    ));
    assert!(
        manifest_filters(&inventory(""), b"Other/Sources/App"),
        "no manifest above"
    );
}

#[test]
fn a_lookup_in_a_file_with_an_unrelated_syntax_error_is_followed() {
    let app = r#"
final class Store {
    func start() {
        guard let executable = Bundle.main.url(forAuxiliaryExecutable: "tool") else { return }
        let client = try Client(executable: executable, dataDirectory: directory)
    }
    func other() {
        if let attempt = try? await client.status() { publish(attempt) } else { fail() }
    }
}
"#;
    let f = facts(&[("App/Store.swift", app), ("Core/Client.swift", CLIENT)]);
    assert_eq!(f.lookups.len(), 1);
    assert_eq!(f.lookups[0].calls.len(), 1);
}

#[test]
fn a_direct_local_launch_is_followed() {
    let app = r#"
func start() throws {
    let executable = Bundle.main.url(forAuxiliaryExecutable: "tool")
    let p = Process()
    p.executableURL = executable
    try p.run()
}
"#;
    let f = facts(&[("a.swift", app)]);
    assert_eq!(f.lookups[0].direct.len(), 1);
}

#[test]
fn deep_nesting_is_refused_quickly() {
    use crate::codegraph::index_main::thread_time;
    // The review's shape: thousands of nested `do` blocks, lookups at the bottom.
    let depth = 8_000;
    let mut app = String::from("func s() throws {\n    let e0: URL, e1: URL, e2: URL, e3: URL\n");
    for _ in 0..depth {
        app.push_str("do {\n");
    }
    for i in 0..4 {
        app.push_str(&format!("guard let b{i} = Bundle.main.url(forAuxiliaryExecutable: \"runtime\") else {{ return }}\ne{i} = b{i}\n"));
    }
    for _ in 0..depth {
        app.push_str("}\n");
    }
    app.push_str("_ = try Client(executable: e0, dataDirectory: d)\n}\n");
    let started = thread_time();
    let found = chains(&[("a.swift", &app), ("c.swift", CLIENT)]);
    assert!(
        thread_time() - started < Duration::from_secs(10),
        "{:?}",
        thread_time() - started
    );
    assert!(found.is_empty(), "past 64 levels nothing is claimed");
}

#[test]
fn empty_synchronized_folder_keys_are_no_exceptions() {
    let group = |body: &str| {
        let pbx = format!(
            "// !$*UTF8*$!\n{{ objects = {{ G = {{ isa = PBXFileSystemSynchronizedRootGroup; {body} path = App; sourceTree = \"<group>\"; }}; }}; rootObject = G; }}\n"
        );
        let (plist, _) = crate::swift_modules::pbxproj(pbx.as_bytes()).expect("parses");
        plist["objects"]["G"].clone()
    };
    // As Xcode re-saves a project: empty keys, nothing excepted.
    assert!(!synchronized_excepted(&group("")));
    assert!(!synchronized_excepted(&group(
        "exceptions = ( ); explicitFileTypes = { }; explicitFolders = ( );"
    )));
    // Any real entry still makes the folder uncertain.
    assert!(synchronized_excepted(&group("exceptions = ( E );")));
    assert!(synchronized_excepted(&group(
        "explicitFileTypes = { a.txt = sourcecode.swift; };"
    )));
    assert!(synchronized_excepted(&group("explicitFolders = ( Res );")));
    assert!(synchronized_excepted(&group("exceptions = E;")));
    let mut other = group("");
    other["isa"] = "PBXGroup".into();
    assert!(synchronized_excepted(&other));
}
