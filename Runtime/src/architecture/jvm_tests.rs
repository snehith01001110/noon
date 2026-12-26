//! `jvm`'s tests (moved out to keep `jvm.rs` under the size ratchet).

use super::*;
use crate::architecture::inventory::{Entry, Inventory, Kind, Stats};
use crate::architecture::packages::{Budget, Declarations};

fn declarations(files: &[(&str, &str)]) -> Declarations {
    let mut sorted: Vec<(String, Vec<u8>)> = files
        .iter()
        .map(|(p, c)| (p.to_string(), c.as_bytes().to_vec()))
        .collect();
    sorted.sort();
    let entries = sorted
        .iter()
        .map(|(path, bytes)| Entry {
            path: path.as_bytes().to_vec(),
            kind: Kind::Regular {
                digest: [7; 32],
                size: bytes.len() as u64,
                executable: false,
                oversized: false,
            },
        })
        .collect();
    let kept = sorted
        .into_iter()
        .filter(|(p, _)| crate::architecture::inventory::is_declaration(p.as_bytes()))
        .map(|(p, b)| (p.into_bytes(), b))
        .collect();
    let inventory = Inventory {
        entries,
        kept,
        head: String::new(),
        index_sha256: String::new(),
        stamps_sha256: String::new(),
        stats: Stats::default(),
        peripheral: Default::default(),
        attributes_unread: false,
    };
    crate::architecture::packages::declarations(
        &inventory,
        Budget {
            entities: 40_000,
            relations: 80_000,
            bytes: 40 * 1024 * 1024,
        },
    )
}

#[test]
fn gradle_and_maven_modules_are_packages_with_their_references() {
    let out = declarations(&[
        ("settings.gradle.kts", "rootProject.name = \"shop\"\ninclude(\":core\", \":web\")\ninclude(\":tools:gen\") // include(\":old\")\n"),
        ("build.gradle.kts", "plugins { java }\n"),
        ("core/build.gradle.kts", "plugins { `java-library` }\n"),
        ("core/src/main/java/a/Core.java", "package a;"),
        ("web/build.gradle.kts", "plugins { id(\"org.springframework.boot\") }\ndependencies {\n  implementation(project(\":core\"))\n  testImplementation(projects.tools.gen)\n}\n"),
        ("web/src/main/java/a/Web.java", "package a;"),
        ("tools/gen/build.gradle", "apply plugin: 'java'\n"),
        ("tools/gen/src/Gen.java", ""),
        ("old/build.gradle", ""),
        ("old/src/Old.java", ""),
        ("svc/pom.xml", "<project><artifactId>svc</artifactId><dependencies><dependency><artifactId>lib</artifactId><scope>test</scope></dependency></dependencies><build><plugins><plugin><artifactId>spring-boot-maven-plugin</artifactId></plugin></plugins></build></project>"),
        ("svc/src/S.java", ""),
        ("lib/pom.xml", "<project><artifactId>lib</artifactId></project>"),
        ("lib/src/L.java", ""),
        ("pom.xml", "<project><artifactId>parent</artifactId><packaging>pom</packaging><modules><module>svc</module></modules></project>"),
    ]);
    let mut modules: Vec<(String, String, EntityKind)> = out
        .entities
        .iter()
        .filter(|e| e.adapter == GRADLE || e.adapter == MAVEN)
        .map(|e| (e.adapter.clone(), e.name.clone(), e.kind))
        .collect();
    modules.sort_by(|a, b| (&a.0, &a.1).cmp(&(&b.0, &b.1)));
    assert_eq!(
        modules,
        [
            ("gradle".into(), "core".into(), EntityKind::Library),
            ("gradle".into(), "tools:gen".into(), EntityKind::Library),
            ("gradle".into(), "web".into(), EntityKind::Application),
            ("maven".into(), "lib".into(), EntityKind::Library),
            ("maven".into(), "svc".into(), EntityKind::Application),
        ]
    );
    let names: BTreeMap<&str, &str> = out
        .entities
        .iter()
        .map(|e| (e.id.as_str(), e.name.as_str()))
        .collect();
    let mut references: Vec<(&str, &str, Vec<&str>)> = out
        .relations
        .iter()
        .filter(|r| r.family == Family::References)
        .map(|r| {
            (
                names[r.source.as_str()],
                names[r.target.as_str()],
                r.conditions.iter().map(|c| c.subject.as_str()).collect(),
            )
        })
        .collect();
    references.sort();
    assert_eq!(
        references,
        [
            ("svc", "lib", vec!["test"]),
            ("web", "core", vec![]),
            ("web", "tools:gen", vec!["test"])
        ]
    );
}

#[test]
fn literals_follow_parentheses_lines_and_commas() {
    let (found, computed, _) = literals(" ':a', \":b:c\"\nrest", 0);
    assert_eq!(
        found.iter().map(|f| f.0.as_str()).collect::<Vec<_>>(),
        [":a", ":b:c"]
    );
    assert!(!computed);
    let (found, computed, _) = literals("(\n  \"a\",\n  \"b\"\n)\nnext", 0);
    assert_eq!(found.len(), 2);
    assert!(!computed);
    let (found, computed, _) = literals(" ':a',\n  ':b'\n':c'", 0);
    assert_eq!(found.len(), 2);
    assert!(!computed);
    let (_, computed, _) = literals("(*modules.toTypedArray())", 0);
    assert!(computed);
}

#[test]
fn comments_are_blanked_outside_strings() {
    let clean = uncommented(
        "include ':a' // include ':b'\n/* include ':c' */ x = \"//kept\"",
        false,
    );
    assert!(clean.contains("':a'") && !clean.contains("':b'") && !clean.contains("':c'"));
    assert!(clean.contains("//kept"));
    assert_eq!(
        clean.len(),
        "include ':a' // include ':b'\n/* include ':c' */ x = \"//kept\"".len()
    );
    let xml = uncommented("<a><!-- <artifactId>x</artifactId> --><b/></a>", true);
    assert!(!xml.contains("artifactId"));
}

#[test]
fn a_pom_names_its_own_artifact_and_its_dependencies() {
    let pom = Pom::read(
        "<project><parent><artifactId>parent</artifactId></parent>\n\
         <artifactId>web</artifactId><packaging>jar</packaging>\n\
         <dependencyManagement><dependencies><dependency><artifactId>managed</artifactId></dependency></dependencies></dependencyManagement>\n\
         <dependencies><dependency><groupId>g</groupId><artifactId>core</artifactId></dependency>\n\
         <dependency><artifactId>testkit</artifactId><scope>test</scope></dependency></dependencies>\n\
         <build><plugins><plugin><artifactId>spring-boot-maven-plugin</artifactId></plugin></plugins></build></project>",
    );
    assert_eq!(pom.artifact.as_ref().map(|a| a.0.as_str()), Some("web"));
    assert_eq!(pom.packaging.as_deref(), Some("jar"));
    assert!(pom.application);
    let deps: Vec<_> = pom
        .dependencies
        .iter()
        .map(|d| (d.artifact.as_str(), d.test))
        .collect();
    assert_eq!(deps, [("core", false), ("testkit", true)]);
}

#[test]
fn module_paths_and_accessors() {
    assert_eq!(module_dir(b"", ":core"), Some(b"core".to_vec()));
    assert_eq!(
        module_dir(b"java", "web:api"),
        Some(b"java/web/api".to_vec())
    );
    assert_eq!(module_dir(b"", ":"), Some(Vec::new()));
    assert_eq!(accessor("core-api"), "coreapi");
    assert_eq!(
        words("include x; includeBuild y; myinclude z", "include").count(),
        1
    );
    assert!(gradle_application(
        "plugins {\n  alias(libs.plugins.nowinandroid.android.application)\n}"
    ));
    assert!(gradle_application(
        "plugins { alias(libs.plugins.spring.boot) }"
    ));
    assert!(!gradle_application(
        "plugins { alias(libs.plugins.nowinandroid.android.library) }"
    ));
}

/// N7b review: kinds come from applied plugins only.
#[test]
fn only_applied_plugins_make_an_application() {
    let app = |source: &str| gradle_application(&uncommented(source, false));
    assert!(app("plugins { application }"));
    assert!(app("plugins {\n    `application`\n}"));
    assert!(app(
        "plugins { id 'org.springframework.boot' version '3.3.0' }"
    ));
    assert!(app("plugins { id(\"com.android.application\") }"));
    assert!(app("apply plugin: 'application'"));
    assert!(!app("plugins { id 'java-library' }\ndependencies { implementation 'org.springframework.boot:spring-boot-starter-data-jpa' }"));
    assert!(!app(
        "plugins { id 'org.springframework.boot' version '3.3.0' apply false }"
    ));
    assert!(!app(
        "plugins {\n  // id 'com.android.application'\n  id 'java'\n}"
    ));
    // N7b review: an unclosed block ending in a multi-byte character.
    assert!(!app("plugins { id 'x' é"));
    assert!(app("plugins { application\n// é"));
    assert!(!app("dependencyManagement { imports { mavenBom(\"org.springframework.boot:spring-boot-dependencies:3.3.0\") } }"));
}

/// N7b review: `project(':lib')` stays inside its own build, and a
/// Maven dependency matches a module's groupId when both say one.
#[test]
fn references_stay_inside_their_build_and_group() {
    let out = declarations(&[
        ("samples/a/settings.gradle", "include ':app', ':lib'"),
        ("samples/a/app/build.gradle", "dependencies { implementation project(':lib') }"),
        ("samples/a/app/src/A.java", ""),
        ("samples/a/lib/build.gradle", ""),
        ("samples/a/lib/src/L.java", ""),
        ("samples/b/settings.gradle", "include ':app', ':lib'"),
        ("samples/b/app/build.gradle", "dependencies { implementation project(':lib') }"),
        ("samples/b/app/src/A.java", ""),
        ("samples/b/lib/build.gradle", ""),
        ("samples/b/lib/src/L.java", ""),
        ("m/core/pom.xml", "<project><groupId>org.acme</groupId><artifactId>core</artifactId></project>"),
        ("m/core/src/C.java", ""),
        ("m/web/pom.xml", "<project><parent><groupId>org.acme</groupId></parent><artifactId>web</artifactId><dependencies><dependency><groupId>${project.groupId}</groupId><artifactId>core</artifactId></dependency><dependency><groupId>com.google.zxing</groupId><artifactId>core</artifactId></dependency></dependencies></project>"),
        ("m/web/src/W.java", ""),
    ]);
    let dirs: BTreeMap<&str, String> = out
        .entities
        .iter()
        .map(|e| {
            (
                e.id.as_str(),
                e.owned_paths
                    .first()
                    .map(|p| {
                        String::from_utf8(
                            crate::architecture::text::decode_path(p, true).unwrap_or_default(),
                        )
                        .unwrap_or_default()
                    })
                    .unwrap_or_default(),
            )
        })
        .collect();
    let mut references: Vec<(String, String)> = out
        .relations
        .iter()
        .filter(|r| r.family == Family::References)
        .map(|r| {
            (
                dirs[r.source.as_str()].clone(),
                dirs[r.target.as_str()].clone(),
            )
        })
        .collect();
    references.sort();
    assert_eq!(
        references,
        [
            ("m/web".to_owned(), "m/core".to_owned()),
            ("samples/a/app".to_owned(), "samples/a/lib".to_owned()),
            ("samples/b/app".to_owned(), "samples/b/lib".to_owned()),
        ]
    );
}

/// N7b review: hostile manifests stay linear (a run must not pass its
/// deadline on one committed file).
#[test]
fn hostile_build_files_and_poms_stay_fast() {
    use crate::codegraph::index_main::thread_time;
    let mib = 1024 * 1024;
    let open_includes = "include(".repeat(mib / 8);
    let projects = format!("dependencies {{ {} }}", "project(':a') ".repeat(mib / 14));
    let pom = format!(
        "<project><artifactId>x</artifactId>{}{}</project>",
        "<build></build>".repeat(mib / 32),
        "<dependency><artifactId>y</artifactId></dependency>".repeat(mib / 100)
    );
    let started = thread_time();
    let out = declarations(&[
        ("settings.gradle", open_includes.as_str()),
        ("a/build.gradle", projects.as_str()),
        ("a/src/A.java", ""),
        ("b/settings.gradle", "include ':c'"),
        ("b/c/build.gradle", projects.as_str()),
        ("b/c/src/C.java", ""),
        ("p/pom.xml", pom.as_str()),
        ("p/src/P.java", ""),
    ]);
    let elapsed = thread_time() - started;
    assert!(elapsed < std::time::Duration::from_secs(10), "{elapsed:?}");
    assert!(out.entities.iter().any(|e| e.adapter == MAVEN));
}
