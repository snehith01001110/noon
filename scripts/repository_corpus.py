"""Reviewed, synthetic repository expectations for G10-H1.

This module declares inputs and expected results, never reads runtime output.
All manifests are inert fixture text; no dependency or repository program runs.
"""
from dataclasses import dataclass, field


@dataclass(frozen=True)
class Relation:
    source: str
    target: str
    kind: str
    resolver: str
    line: int = 1
    column: int | None = None
    proof: tuple[str, ...] = ()
    target_location: tuple[int, int] | None = None


@dataclass
class Profile:
    name: str
    tier: str
    files: dict[str, str | bytes]
    relations: tuple[Relation, ...] = ()
    gaps: tuple[str, ...] = ()
    required_diagnostics: tuple[str, ...] = ()
    forbidden: tuple[tuple[str, str], ...] = ()
    ignored: dict[str, str] = field(default_factory=dict)


def profile(name, tier, files, **kwargs):
    return Profile(name, tier, {"README.md": "fixture\n", **files}, **kwargs)


def profiles():
    """One representative of each roadmap profile, plus separate stress variants."""
    return [
        profile("frontend-web", "verified_static_subset", {
            "package.json": '{"name":"web","scripts":{"prepare":"exit 99"}}',
            "tsconfig.json": '{"compilerOptions":{"paths":{"@model":["./src/model/Store.ts"]}}}',
            "src/ui/View.tsx": "import type {Store} from '@model';\nconst view = <div/>;\n",
            "src/model/Store.ts": "export interface Store {}\n",
            "src/model/Decoy.ts": "export interface Decoy {}\n",
            "src/ui/Text.jsx": '// import "../model/Decoy.ts";\nconst text="../model/Decoy.ts";\n',
            "src/ui/legacy.cjs": "const model = require('../model/Store.ts');\n",
            "styles/site.css": '@import "base.css";\n',
            "styles/base.css": "body {color: blue;}\n",
        }, relations=(
            Relation("src/ui/View.tsx", "src/model/Store.ts", "type_import", "typescript_paths", column=26, proof=("tsconfig.json",)),
            Relation("styles/site.css", "styles/base.css", "css_import", "web_resource_exact"),
            Relation("src/ui/legacy.cjs", "src/model/Store.ts", "commonjs_require", "commonjs_relative_exact", column=23),
        ), forbidden=(("src/ui/Text.jsx", "src/model/Decoy.ts"),),
            gaps=("Framework route/component relationships are not analyzed.", "CommonJS package, conditional and custom-loader resolution remain unsupported.")),
        profile("node-backend-library", "verified_static_subset", {
            "package.json": '{"name":"server","type":"module"}',
            "app/main.mjs": "import '../lib/model.js';\n",
            "lib/model.js": "export const model=1;\n",
            "lib/dynamic.js": "export const value=1;\n",
            "app/legacy.cjs": "const x = require('../lib/model.js');\n",
            "app/lazy.mjs": "import('../lib/dynamic.js');\n",
        }, relations=(Relation("app/main.mjs", "lib/model.js", "import", "relative_explicit", column=8),
                      Relation("app/legacy.cjs", "lib/model.js", "commonjs_require", "commonjs_relative_exact", column=19)),
            required_diagnostics=("dynamic_imports_unsupported",),
            forbidden=(("app/lazy.mjs", "lib/dynamic.js"),),
            gaps=("CommonJS package, conditional and custom-loader resolution remain unsupported.", "Literal dynamic imports are not analyzed.", "Conditional package exports are not supported.")),
        profile("python-backend-cli-library", "verified_static_subset", {
            "pyproject.toml": '[project]\nname="cli"\n[tool.setuptools.package-dir]\n""="code"\n',
            "code/pkg/__init__.py": "",
            "code/pkg/model.py": "class Model: pass\n",
            "tests/main.py": "import pkg.model\n",
            "code/namespace/model.py": "class Model: pass\n",
            "tests/unsupported.py": "import namespace.model\nif True:\n    import pkg.model\n",
        }, relations=(Relation("tests/main.py", "code/pkg/model.py", "import", "python_static_import", column=8, proof=("pyproject.toml", "code/pkg/__init__.py")),),
            required_diagnostics=("python_nested_imports_unsupported", "python_unresolved_imports"),
            forbidden=(("tests/unsupported.py", "code/namespace/model.py"), ("tests/unsupported.py", "code/pkg/model.py")),
            gaps=("Namespace packages are not resolved.", "Conditional/function imports and dynamic Python loading are not analyzed.")),
        profile("data-analytics", "mixed_verified_and_inventory", {
            "pyproject.toml": '[project]\nname="analysis"\n',
            "src/analysis/__init__.py": "",
            "src/analysis/model.py": "class Model: pass\n",
            "scripts/report.py": "import analysis.model\n",
            "supabase/migrations/001.sql": "create table venue(id int);\n",
            "supabase/migrations/002.sql": "create view live_venue as select * from venue;\n",
            "notebooks/report.ipynb": '{"cells":[{"cell_type":"code","source":["import analysis.model"],"outputs":[]}],"metadata":{},"nbformat":4,"nbformat_minor":5}',
            "assets/data.csv": "id,value\n1,2\n",
        }, relations=(Relation("scripts/report.py", "src/analysis/model.py", "import", "python_static_import", column=8, proof=("pyproject.toml", "src/analysis/__init__.py")),),
            forbidden=(("supabase/migrations/002.sql", "supabase/migrations/001.sql"), ("notebooks/report.ipynb", "src/analysis/model.py")),
            gaps=("SQL object and migration relationships are not analyzed.", "Notebook cells and their execution order are not analyzed.")),
        profile("apple-app-library", "verified_static_subset", {
            "Package.swift": '// swift-tools-version: 6.0\nimport PackageDescription\nlet package = Package(name: "Fixture", targets: [.target(name: "App"), .target(name: "Other")])\n',
            "Sources/App/Model/Store.swift": "struct Store {}\n",
            "Sources/App/UI/View.swift": "let store: Store = Store()\n",
            "Sources/Other/Store.swift": "struct Store {}\n",
            "Sources/Other/Text.swift": '// Store\nlet value = "Store"\n',
            "Sources/App/Legacy.m": '#import "Missing.h"\n',
            "Resources/icon.png": b"\x89PNG\r\n\x1a\nfixture",
        }, relations=(Relation("Sources/App/UI/View.swift", "Sources/App/Model/Store.swift", "swift_type_reference", "swift_unique_explicit_type", column=12, proof=("Package.swift",), target_location=(1, 8)),),
            required_diagnostics=("swift_semantic_unavailable",),
            forbidden=(("Sources/App/UI/View.swift", "Sources/Other/Store.swift"), ("Sources/Other/Text.swift", "Sources/Other/Store.swift")),
            gaps=("Objective-C references are inventory-only.", "Swift inferred/member/macro references remain partial; compiler evidence requires opt-in.")),
        profile("jvm-android", "inventory_only", {
            "settings.gradle.kts": 'include(":app", ":lib")\n',
            "app/build.gradle.kts": 'dependencies { implementation(project(":lib")) }\n',
            "app/src/main/kotlin/View.kt": "import fixture.Store\nclass View(val store: Store)\n",
            "lib/build.gradle.kts": "plugins {}\n",
            "lib/src/main/java/Store.java": "package fixture; public class Store {}\n",
        }, forbidden=(("app/src/main/kotlin/View.kt", "lib/src/main/java/Store.java"),),
            gaps=("Java/Kotlin import and Maven/Gradle target relationships are not analyzed.",)),
        profile("dotnet", "inventory_only", {
            "Fixture.sln": "Microsoft Visual Studio Solution File\n",
            "App/App.csproj": '<Project><ItemGroup><ProjectReference Include="../Lib/Lib.csproj" /></ItemGroup></Project>',
            "App/Main.cs": "using Fixture; class App { Store store; }\n",
            "Lib/Lib.csproj": "<Project />",
            "Lib/Store.cs": "namespace Fixture { public class Store {} }\n",
            "Tools/Tool.fs": "module Tool\nlet value = 1\n",
        }, forbidden=(("App/Main.cs", "Lib/Store.cs"), ("App/App.csproj", "Lib/Lib.csproj")),
            gaps=("C#/F# source and .NET project/solution relationships are not analyzed.",)),
        profile("go", "verified_static_subset", {
            "go.work": "go 1.23\nuse (\n./apps/server\n./libs/model\n)\n",
            "apps/server/go.mod": "module fixture/server\ngo 1.23\n",
            "apps/server/main.go": 'package main\nimport "fixture/model"\n',
            "libs/model/go.mod": "module fixture/model\ngo 1.23\n",
            "libs/model/model.go": "package model\ntype Store struct {}\n",
        }, relations=(Relation("apps/server/main.go", "libs/model/model.go", "go_import", "go_local_package_member", line=2, column=8, target_location=(1,9), proof=("apps/server/go.mod", "go.work", "libs/model/go.mod")),),
            gaps=("Go replacement, vendor, build-conditioned, cgo and external package inputs remain unsupported.",)),
        profile("rust", "verified_static_subset", {
            "Cargo.toml": '[workspace]\nmembers=["crates/app","crates/model"]\n',
            "crates/app/Cargo.toml": '[package]\nname="app"\nversion="0.1.0"\nedition="2021"\n[dependencies]\nmodel={path="../model"}\n',
            "crates/app/src/main.rs": "use model::Store;\nfn main() {}\n",
            "crates/model/Cargo.toml": '[package]\nname="model"\nversion="0.1.0"\nedition="2021"\n',
            "crates/model/src/lib.rs": "pub struct Store;\n",
        }, relations=(Relation("crates/app/src/main.rs", "crates/model/src/lib.rs", "rust_use", "rust_local_crate_input", line=1, column=5, proof=("Cargo.toml", "crates/app/Cargo.toml", "crates/model/Cargo.toml")),),
            gaps=("Rust symbol/visibility lookup, conditional/macro/build inputs and broader Cargo configuration remain unsupported.",)),
        profile("native-c-cpp", "inventory_only", {
            "CMakeLists.txt": "add_subdirectory(app)\nadd_subdirectory(lib)\n",
            "app/main.cpp": '#include "Store.h"\nint main() {}\n',
            "lib/Store.h": "struct Store {};\n",
            "lib/store.c": '#include "Store.h"\n',
            "generated/README.md": "Generated sources are not available.\n",
        }, forbidden=(("app/main.cpp", "lib/Store.h"), ("lib/store.c", "lib/Store.h")),
            gaps=("C/C++ includes, macros and build/compile-command resolution are not analyzed.",)),
        profile("ruby-php", "inventory_only", {
            "Gemfile": 'source "https://example.invalid"\n',
            "composer.json": '{"autoload":{"psr-4":{"Fixture\\\\":"lib/"}}}',
            "app/main.rb": 'require_relative "../lib/model"\n',
            "lib/model.rb": "class Model; end\n",
            "app/main.php": "<?php use Fixture\\Store; new Store();\n",
            "lib/Store.php": "<?php namespace Fixture; class Store {}\n",
        }, forbidden=(("app/main.rb", "lib/model.rb"), ("app/main.php", "lib/Store.php")),
            gaps=("Ruby loading and PHP imports/Composer autoload relationships are not analyzed.",)),
        profile("infrastructure-config", "inventory_only", {
            "compose.yaml": "services:\n  api:\n    depends_on: [db]\n  db:\n    image: postgres\n",
            "infra/main.tf": 'module "db" { source = "./modules/db" }\n',
            "infra/modules/db/main.tf": 'resource "example_db" "main" {}\n',
            "deploy/api.yaml": "kind: Deployment\nmetadata:\n  name: api\n",
            "deploy/db.yaml": "kind: Service\nmetadata:\n  name: db\n",
        }, forbidden=(("infra/main.tf", "infra/modules/db/main.tf"), ("deploy/api.yaml", "deploy/db.yaml")),
            gaps=("Terraform, Compose and Kubernetes configured relationships are not analyzed.",)),
        profile("docs-static-assets", "verified_resources_only", {
            "docs/index.html": '<link rel="stylesheet" href="../styles/site.css">\n<img src="../assets/logo.svg">\n',
            "docs/guide.md": "[Other](../README.md)\n",
            "styles/site.css": "body {color: blue;}\n",
            "assets/logo.svg": "<svg/>\n",
            "assets/archive.bin": b"\x00\xfffixture",
            "NOTICE": "extensionless inventory\n",
        }, relations=(
            Relation("docs/index.html", "styles/site.css", "html_stylesheet", "web_resource_exact"),
            Relation("docs/index.html", "assets/logo.svg", "html_asset", "web_resource_exact", line=2),
        ), forbidden=(("docs/guide.md", "README.md"),),
            gaps=("Markdown links and binary asset semantics are not analyzed.",)),
        profile("mixed-monorepo", "mixed_verified_and_inventory", {
            "package.json": '{"workspaces":["packages/*"]}',
            "packages/ui/package.json": '{"name":"ui","dependencies":{"@fixture/model":"workspace:*"}}',
            "packages/ui/src/View.ts": "import '@fixture/model';\n",
            "packages/ui/src/legacy.cjs": "const view = require('./View.ts');\n",
            "packages/model/package.json": '{"name":"@fixture/model","exports":"./src/Store.ts"}',
            "packages/model/src/Store.ts": "export const Store=1;\n",
            "apps/one/pyproject.toml": '[project]\nname="one"\n',
            "apps/one/main.py": "import local\nimport shared\n",
            "apps/one/local.py": "value=1\n",
            "apps/two/pyproject.toml": '[project]\nname="two"\n',
            "apps/two/local.py": "value=2\n",
            "apps/two/shared.py": "value=3\n",
            "crates/tool/Cargo.toml": '[package]\nname="tool"\nversion="0.1.0"\n',
            "crates/tool/src/main.rs": "fn main() {}\n",
        }, relations=(
            Relation("packages/ui/src/View.ts", "packages/model/src/Store.ts", "import", "workspace_package_literal", column=8, proof=("package.json", "packages/ui/package.json", "packages/model/package.json")),
            Relation("apps/one/main.py", "apps/one/local.py", "import", "python_static_import", column=8, proof=("apps/one/pyproject.toml",)),
            Relation("packages/ui/src/legacy.cjs", "packages/ui/src/View.ts", "commonjs_require", "commonjs_relative_exact", column=22),
        ), forbidden=(("apps/one/main.py", "apps/two/local.py"), ("apps/one/main.py", "apps/two/shared.py")),
            required_diagnostics=("python_unresolved_imports",),
            gaps=("The mixed Rust package lacks an explicit supported edition, so relationships are withheld with partial scope.", "CommonJS package and custom-loader resolution remain unsupported inside workspace packages.")),
    ]


def malformed_profile():
    return profile("malformed-and-unusual", "verified_static_subset", {
        "tsconfig.json": '{"compilerOptions":broken}',
        "app/main.ts": "import '@model';\n",
        "app/broken.js": "import '../lib/model.js';\nconst = broken;\n",
        "app/good.js": "import '../lib/model.js';\n",
        "lib/model.js": "export const value=1;\n",
        "lib/日本語.txt": "unicode inventory\n",
        "lib/space name.txt": "space inventory\n",
        "app/escape.js": "import '../../outside.js';\n",
        "healthy/tsconfig.json": '{}',
        "healthy/app/main.js": "import '../lib/model.js';\n",
        "healthy/lib/model.js": "export const value=1;\n",
    }, relations=(Relation("healthy/app/main.js", "healthy/lib/model.js", "import", "relative_explicit", column=8),),
        forbidden=(("app/main.ts", "lib/model.js"), ("app/broken.js", "lib/model.js"), ("app/good.js", "lib/model.js")),
        required_diagnostics=("javascript_parse_errors", "web_configuration_unavailable"),
        gaps=("Malformed nearest TypeScript configuration withholds resolution in its affected scope, including relative references; an independent valid scope remains analyzed.",))


def large_profile():
    files = {"lib/target.js": "export const value=1;\n"}
    for n in range(420):
        files[f"assets/{n:04}.txt"] = f"asset {n}\n"
    for n in range(80):
        files[f"app/module{n:03}.js"] = "import '../lib/target.js';\n"
    files["app/oversize.js"] = "//" + "x" * (1024 * 1024) + "\nimport '../lib/target.js';\n"
    return profile("bounded-large", "verified_static_subset", files,
        relations=tuple(Relation(f"app/module{n:03}.js", "lib/target.js", "import", "relative_explicit", column=8) for n in range(80)),
        required_diagnostics=("javascript_file_budget",),
        forbidden=(("app/oversize.js", "lib/target.js"),),
        gaps=("The oversized source remains inventory-only under the 1 MiB web parsing limit.",))
