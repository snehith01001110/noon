//! `java_index`'s tests (moved out by N8).

use super::*;

fn analyze(files: &[(&str, &str)]) -> BTreeMap<(String, String), (String, bool)> {
    let deadline = Instant::now() + Duration::from_secs(30);
    let mut analyzer = Analyzer::for_codegraph(deadline, Duration::from_secs(5));
    let mut listed = BTreeMap::new();
    let mut membership = BTreeMap::new();
    for (path, source) in files {
        analyzer
            .observe(
                path.as_bytes(),
                "regular",
                Some(source.as_bytes()),
                None,
                Some(source.len()),
            )
            .unwrap();
        listed.insert(path.as_bytes().to_vec(), "regular");
        membership.insert(path.as_bytes().to_vec(), format!("area:{path}"));
    }
    let analysis = analyzer.finish("p", &listed, &membership);
    let path = |id: &str| {
        String::from_utf8(
            base64::Engine::decode(
                &base64::engine::general_purpose::URL_SAFE_NO_PAD,
                id.rsplit(':').next().unwrap(),
            )
            .unwrap(),
        )
        .unwrap()
    };
    let mut out = BTreeMap::new();
    for items in analysis.evidence.values() {
        for e in items {
            out.insert(
                (path(&e.source_file_id), path(&e.target_file_id)),
                (e.resolver_kind.clone(), e.confidence.is_some()),
            );
        }
    }
    out
}

fn edge(a: &str, b: &str, resolver: &str, likely: bool) -> ((String, String), (String, bool)) {
    ((a.into(), b.into()), (resolver.into(), likely))
}

#[test]
fn imports_resolve_to_the_files_declaring_their_types() {
    let found = analyze(&[
        (
            "src/main/java/org/x/owner/Owner.java",
            "package org.x.owner;\nimport org.x.model.Person;\nimport java.util.List;\npublic class Owner extends Person { Pet pet; }",
        ),
        (
            "src/main/java/org/x/owner/Pet.java",
            "package org.x.owner;\nimport static org.x.util.Text.trim;\nimport org.x.model.*;\npublic class Pet extends NamedEntity { }",
        ),
        ("src/main/java/org/x/model/Person.java", "package org.x.model;\npublic class Person { public static class Inner {} }"),
        ("src/main/java/org/x/model/NamedEntity.java", "package org.x.model;\npublic class NamedEntity {}"),
        ("src/main/java/org/x/model/Unused.java", "package org.x.model;\npublic class Unused {}"),
        ("src/main/java/org/x/util/Text.java", "package org.x.util;\npublic final class Text { static String trim(String s) { return s; } }"),
        (
            "src/test/java/org/x/owner/OwnerTests.java",
            "package org.x.owner;\nimport org.x.model.Person.Inner;\nclass OwnerTests { Owner owner; Inner inner; }",
        ),
    ]);
    let expected: BTreeMap<_, _> = [
        edge(
            "src/main/java/org/x/owner/Owner.java",
            "src/main/java/org/x/model/Person.java",
            "java_unique_type",
            false,
        ),
        edge(
            "src/main/java/org/x/owner/Owner.java",
            "src/main/java/org/x/owner/Pet.java",
            "java_same_package",
            true,
        ),
        edge(
            "src/main/java/org/x/owner/Pet.java",
            "src/main/java/org/x/util/Text.java",
            "java_unique_type",
            false,
        ),
        edge(
            "src/main/java/org/x/owner/Pet.java",
            "src/main/java/org/x/model/NamedEntity.java",
            "java_package_wildcard",
            true,
        ),
        edge(
            "src/test/java/org/x/owner/OwnerTests.java",
            "src/main/java/org/x/model/Person.java",
            "java_unique_type",
            false,
        ),
        edge(
            "src/test/java/org/x/owner/OwnerTests.java",
            "src/main/java/org/x/owner/Owner.java",
            "java_same_package",
            true,
        ),
    ]
    .into_iter()
    .collect();
    assert_eq!(found, expected);
}

#[test]
fn a_type_several_modules_declare_resolves_to_the_nearest_only() {
    let found = analyze(&[
        (
            "a/src/org/x/Config.java",
            "package org.x;\npublic class Config {}",
        ),
        (
            "b/src/org/x/Config.java",
            "package org.x;\npublic class Config {}",
        ),
        (
            "a/src/org/y/Use.java",
            "package org.y;\nimport org.x.Config;\nclass Use {}",
        ),
        (
            "c/Use.java",
            "package org.z;\nimport org.x.Config;\nclass Use2 {}",
        ),
    ]);
    assert_eq!(
        found,
        [edge(
            "a/src/org/y/Use.java",
            "a/src/org/x/Config.java",
            "java_nearest_type",
            true
        )]
        .into_iter()
        .collect()
    );
}

/// N7a review: a type an unread file may also declare (Latin-1 source,
/// a Kotlin file) is only likely; a default-package type is never an
/// import's target.
#[test]
fn an_unread_namesake_or_the_unnamed_package_is_never_exact() {
    let deadline = Instant::now() + Duration::from_secs(30);
    let mut analyzer = Analyzer::for_codegraph(deadline, Duration::from_secs(5));
    let files: Vec<(&str, &[u8])> = vec![
        (
            "a/src/org/x/Config.java",
            b"package org.x;\npublic class Config {}",
        ),
        (
            "b/src/org/x/Config.java",
            b"package org.x;\n// caf\xe9\npublic class Config {}",
        ),
        (
            "b/src/org/y/Use.java",
            b"package org.y;\nimport org.x.Config;\nclass Use {}",
        ),
        ("c/org/k/Tool.java", b"package org.k;\npublic class Tool {}"),
        ("d/org/k/Tool.groovy", b"package org.k\nclass Tool {}"),
        (
            "c/org/k/UseTool.java",
            b"package org.m;\nimport org.k.Tool;\nclass UseTool {}",
        ),
        ("org.java", b"class org {}"),
        (
            "e/B.java",
            b"package e;\nimport org.unknown.Thing;\nclass B {}",
        ),
    ];
    let mut listed = BTreeMap::new();
    let mut membership = BTreeMap::new();
    for (path, source) in &files {
        analyzer
            .observe(
                path.as_bytes(),
                "regular",
                Some(source),
                None,
                Some(source.len()),
            )
            .unwrap();
        listed.insert(path.as_bytes().to_vec(), "regular");
        membership.insert(path.as_bytes().to_vec(), format!("area:{path}"));
    }
    let analysis = analyzer.finish("p", &listed, &membership);
    let mut found: Vec<(String, String, bool)> = analysis
        .evidence
        .values()
        .flatten()
        .map(|e| {
            let source = e.source_file_id.rsplit(':').next().unwrap().to_owned();
            (source, e.resolver_kind.clone(), e.confidence.is_some())
        })
        .collect();
    found.sort();
    let id = |p: &str| base64::Engine::encode(&base64::engine::general_purpose::URL_SAFE_NO_PAD, p);
    assert_eq!(
        found,
        [
            (
                id("b/src/org/y/Use.java"),
                "java_unique_read_type".to_owned(),
                true
            ),
            (
                id("c/org/k/UseTool.java"),
                "java_unique_read_type".to_owned(),
                true
            ),
        ]
    );
}

/// N8: a Kotlin file's package, imports and top-level declarations.
#[test]
fn a_kotlin_file_declares_its_types_functions_and_properties() {
    let p = parse(
        b"A.kt",
        b"@file:JvmName(\"X\")\npackage com.a.`b`\n\nimport com.a.c.Foo\nimport com.a.d.*\nimport com.a.e.Bar as Baz\n\nclass Owner(val p: Pet) : Person() { fun f() = Util.go() }\ninterface I\nobject O\ndata class D(val x: Int)\nenum class E { A }\ntypealias T = String\nfun top() { helper() }\nval prop = 1\n",
        Instant::now() + Duration::from_secs(5),
        Duration::from_secs(5),
    );
    assert_eq!(p.package.as_deref(), Some("com.a.b"));
    let imports: Vec<_> = p
        .imports
        .iter()
        .map(|i| (i.name.as_str(), i.wildcard))
        .collect();
    assert_eq!(
        imports,
        [
            ("com.a.c.Foo", false),
            ("com.a.d", true),
            ("com.a.e.Bar", false)
        ]
    );
    assert_eq!(p.types, ["Owner", "I", "O", "D", "E"]);
    assert_eq!(p.members, ["T", "top", "prop"]);
    let names: Vec<&str> = p.names.iter().map(|(n, _)| n.as_str()).collect();
    for name in ["Pet", "Person", "Util", "helper"] {
        assert!(names.contains(&name), "{name} {names:?}");
    }
    assert!(!names.contains(&"go"), "a member call isn't a bare name");
}

/// N8: Java and Kotlin import each other's declarations; a Kotlin
/// top-level function is importable and called by its bare name.
#[test]
fn java_and_kotlin_resolve_into_each_other() {
    let found = analyze(&[
        ("core/src/org/x/Person.java", "package org.x;\npublic class Person {}"),
        ("app/src/org/y/Owner.kt", "package org.y\nimport org.x.Person\nimport org.z.slugify\nclass Owner : Person() { val s = slugify(\"a\"); val p = Pet() }"),
        ("app/src/org/y/Pet.kt", "package org.y\nclass Pet"),
        ("util/src/org/z/Text.kt", "package org.z\nfun slugify(s: String) = s\nfun other() = helper()"),
        ("util/src/org/z/Help.kt", "package org.z\nfun helper() = 1"),
        ("app/src/org/y/Use.java", "package org.y;\nimport org.y.Owner;\nclass Use { Owner o; }"),
    ]);
    let expected: BTreeMap<_, _> = [
        edge(
            "app/src/org/y/Owner.kt",
            "core/src/org/x/Person.java",
            "java_unique_type",
            false,
        ),
        edge(
            "app/src/org/y/Owner.kt",
            "util/src/org/z/Text.kt",
            "java_unique_type",
            false,
        ),
        edge(
            "app/src/org/y/Owner.kt",
            "app/src/org/y/Pet.kt",
            "java_same_package",
            true,
        ),
        edge(
            "util/src/org/z/Text.kt",
            "util/src/org/z/Help.kt",
            "java_same_package",
            true,
        ),
        edge(
            "app/src/org/y/Use.java",
            "app/src/org/y/Owner.kt",
            "java_unique_type",
            false,
        ),
    ]
    .into_iter()
    .collect();
    assert_eq!(found, expected);
}

#[test]
fn odd_sources_parse_without_panics_and_context_drops_imports() {
    for source in [
        "",
        "package",
        "import ;",
        "class {",
        "\u{0}\u{1}",
        "package a.b; import a.b.*; @interface A {} record R(int x) {} enum E { X }",
    ] {
        for name in [b"A.java".as_slice(), b"A.kt"] {
            let p = parse(
                name,
                source.as_bytes(),
                Instant::now() + Duration::from_secs(5),
                Duration::from_secs(5),
            );
            let _ = p.clone().context();
        }
    }
    let p = parse(
        b"A.java",
        b"package a . b;\nimport a.b.C;\nrecord R(int x) {}\nenum E { X }\n@interface Note {}\ninterface I {}",
        Instant::now() + Duration::from_secs(5),
        Duration::from_secs(5),
    );
    assert_eq!(p.package.as_deref(), Some("a.b"));
    assert_eq!(p.types, ["R", "E", "Note", "I"]);
    let context = p.context();
    assert!(context.imports.is_empty() && context.names.is_empty());
    assert_eq!(context.types.len(), 4);
    assert!(parse(
        b"A.java",
        b"\xff\xfe",
        Instant::now() + Duration::from_secs(5),
        Duration::from_secs(5)
    )
    .diagnostics
    .contains_key("java_invalid_utf8"));
}

/// N8 review: Kotlin files ending inside an annotation, with no final
/// whitespace, hung the grammar's scanner past every time limit.
#[test]
fn kotlin_files_ending_inside_an_annotation_parse_and_finish() {
    let (done, wait) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        for source in [
            "class A {\n  val x: Int\n  @",
            "class A {\n  val x: Int\n  @Ann",
            "@Config(application = HiltTest",
            "@OptIn(Experimenta",
        ] {
            let p = parse(
                b"A.kt",
                source.as_bytes(),
                Instant::now() + Duration::from_secs(5),
                Duration::from_secs(5),
            );
            let _ = p.context();
            let _ =
                crate::symbols::definitions(crate::symbols::Language::Kotlin, source.as_bytes());
        }
        done.send(()).unwrap();
    });
    assert!(
        wait.recv_timeout(Duration::from_secs(20)).is_ok(),
        "a Kotlin parse didn't finish"
    );
}

/// N8 review: a Kotlin top-level function named like a package segment is
/// never a prefix match; a bare name an explicit import names is that one.
#[test]
fn kotlin_members_match_only_whole_imports() {
    let found = analyze(&[
        ("com/app/Util.kt", "package com.app\nfun data() = 1\nfun stringResource() = 2"),
        ("com/app/data/Dao.kt", "package com.app.data\nclass Dao"),
        ("com/app/K.kt", "package com.app\nimport com.app.data.GeneratedDao\nimport androidx.ui.stringResource\nclass K { val s = stringResource() }"),
        ("com/app/J.java", "package com.app;\nimport com.app.data.GeneratedDao;\nimport com.app.data.*;\nclass J { Dao d; }"),
        ("com/app/F.kt", "package com.other\nimport com.app.data\nval x = data()"),
    ]);
    let expected: BTreeMap<_, _> = [
        edge(
            "com/app/J.java",
            "com/app/data/Dao.kt",
            "java_package_wildcard",
            true,
        ),
        edge("com/app/F.kt", "com/app/Util.kt", "java_unique_type", false),
    ]
    .into_iter()
    .collect();
    assert_eq!(found, expected);
}
