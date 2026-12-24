//! Codex starts title generation in a temporary thread. Its whole-table
//! `mcp_servers` override loses transports supplied on the command line
//! (openai/codex#53087). Plugin servers are disabled separately for that
//! thread. Keep the declaration beside this observer's socket and expose it
//! through one task-specific cache link while the interactive CLI is running.

use anyhow::{ensure, Context, Result};
use serde_json::{json, Value};
use std::{
    fs,
    os::unix::fs::{symlink, DirBuilderExt, MetadataExt},
    path::{Path, PathBuf},
};

/// The discovery probe uses the ordinary profile. Keep the direct declaration
/// when a custom launch may have selected a different plugin policy.
pub(super) fn compatible_options(options: &[String]) -> bool {
    !options.iter().enumerate().any(|(index, arg)| {
        arg.starts_with("-p")
            || arg == "--profile"
            || arg.starts_with("--profile=")
            || arg == "--disable=plugins"
            || (arg == "--disable" && options.get(index + 1).is_some_and(|v| v == "plugins"))
            || crate::agent_options::codex_config(options, index).is_some_and(|config| {
                let key = config.split('=').next().unwrap_or_default().trim();
                matches!(key, "profile" | "features" | "features.plugins")
            })
    })
}

pub(super) enum Server {
    Plugin(Link),
    Direct(toml::Value),
}

impl Server {
    pub(super) fn declare(home: Option<&Path>, observer: &Path, mut server: Value) -> Result<Self> {
        server["startup_timeout_sec"] = json!(5);
        server["tool_timeout_sec"] = json!(5);
        server["default_tools_approval_mode"] = json!("approve");
        if let Some(home) = home {
            if let Ok(link) = Link::create(home, observer, &server) {
                return Ok(Self::Plugin(link));
            }
        }
        Ok(Self::Direct(toml::Value::try_from(server)?))
    }

    pub(super) fn add_args(&self, args: &mut Vec<String>) {
        match self {
            Self::Plugin(link) => {
                args.extend([
                    "-c".into(),
                    format!("plugins.noon@{}.enabled=true", link.market),
                ]);
            }
            Self::Direct(server) => {
                for key in [
                    "command",
                    "args",
                    "startup_timeout_sec",
                    "tool_timeout_sec",
                    "default_tools_approval_mode",
                ] {
                    args.extend([
                        "-c".into(),
                        format!("mcp_servers.noon.{key}={}", server[key]),
                    ]);
                }
            }
        }
    }
}

pub(super) struct Link {
    market: String,
    path: PathBuf,
    target: PathBuf,
}

impl Link {
    fn create(home: &Path, observer: &Path, server: &Value) -> Result<Self> {
        let cache = plugin_cache(home)?;
        clear_dangling_links(&cache);
        let name = observer
            .file_name()
            .and_then(|n| n.to_str())
            .context("missing observer name")?;
        let market = format!("noon-{name}");
        let target = observer.join("market");
        // Codex's installed layout for local plugins is market/name/local.
        let root = target.join("noon/local");
        fs::DirBuilder::new().mode(0o700).create(&target)?;
        fs::create_dir_all(root.join(".codex-plugin"))?;
        fs::write(
            root.join(".codex-plugin/plugin.json"),
            br#"{"name":"noon","version":"1.0.0","description":"Read-only tools for this Noon task"}"#,
        )?;
        fs::write(
            root.join(".mcp.json"),
            serde_json::to_vec(&json!({"mcpServers":{"noon":server}}))?,
        )?;
        // Last step publishes the complete bundle. A name collision fails
        // without touching the existing entry.
        let path = cache.join(&market);
        symlink(&target, &path)?;
        Ok(Self {
            market,
            path,
            target,
        })
    }
}

impl Drop for Link {
    fn drop(&mut self) {
        unlink_ours(&self.path, &self.target);
    }
}

fn plugin_cache(home: &Path) -> Result<PathBuf> {
    ensure!(home.is_absolute());
    let mut path = home.canonicalize()?;
    check_directory(&path)?;
    for component in ["plugins", "cache"] {
        path.push(component);
        if let Err(error) = fs::DirBuilder::new().mode(0o700).create(&path) {
            if error.kind() != std::io::ErrorKind::AlreadyExists {
                return Err(error.into());
            }
        }
        check_directory(&path)?;
    }
    Ok(path)
}

fn check_directory(path: &Path) -> Result<()> {
    let meta = fs::symlink_metadata(path)?;
    ensure!(meta.is_dir() && meta.uid() == unsafe { libc::geteuid() } && meta.mode() & 0o022 == 0);
    Ok(())
}

fn unlink_ours(path: &Path, target: &Path) {
    if fs::read_link(path).is_ok_and(|actual| actual == target) {
        let _ = fs::remove_file(path);
    }
}

/// If a supervisor was killed, private_tmp sweeps the abandoned observer
/// directory on restart. Only unlink matching, now dangling Noon links.
fn clear_dangling_links(cache: &Path) {
    let Ok(entries) = fs::read_dir(cache) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(suffix) = name
            .to_str()
            .and_then(|n| n.strip_prefix("noon-atlas-codex-"))
        else {
            continue;
        };
        if suffix.is_empty()
            || suffix.len() > 16
            || !suffix.bytes().all(|b| b.is_ascii_alphanumeric())
        {
            continue;
        }
        let target = Path::new("/tmp")
            .join(format!("atlas-codex-{suffix}"))
            .join("market");
        if matches!(target.try_exists(), Ok(false)) {
            unlink_ours(&entry.path(), &target);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::codex::Observer;
    use std::os::unix::fs::PermissionsExt;

    fn launch(home: &Path, owner: &str) -> (Observer, PathBuf) {
        let mut observer = Observer::new(owner, home).unwrap();
        let name = observer
            .directory
            .path()
            .file_name()
            .unwrap()
            .to_str()
            .unwrap();
        let link = home.join("plugins/cache").join(format!("noon-{name}"));
        observer
            .declare(Path::new("/data dir"), "project", Some(home))
            .unwrap();
        (observer, link)
    }

    #[test]
    fn the_plugin_belongs_to_one_invocation_and_keeps_the_server_contract() {
        let home = tempfile::tempdir().unwrap();
        let (first, link) = launch(home.path(), "first");
        let (second, other) = launch(home.path(), "second");
        assert_ne!(link, other);
        let args = first.args("make a change").unwrap();
        assert!(args.contains(&format!(
            "plugins.noon@{}.enabled=true",
            link.file_name().unwrap().to_str().unwrap()
        )));
        assert!(!args.iter().any(|s| s.starts_with("mcp_servers.")));
        assert!(args.contains(&r#"tui.terminal_title=["thread-title"]"#.into()));
        let root = link.join("noon/local");
        let config: Value =
            serde_json::from_slice(&fs::read(root.join(".mcp.json")).unwrap()).unwrap();
        let server = &config["mcpServers"]["noon"];
        assert_eq!(server["command"], json!(std::env::current_exe().unwrap()));
        assert_eq!(
            server["args"],
            json!([
                "mcp",
                "--data-dir",
                "/data dir",
                "--project",
                "project",
                "--session",
                "first",
                "--events",
                first.directory.path().join("events.sock"),
                "--agent",
                "codex"
            ])
        );
        assert_eq!(server["tool_timeout_sec"], 5);
        assert_eq!(server["startup_timeout_sec"], 5);
        assert_eq!(server["default_tools_approval_mode"], "approve");
        assert_eq!(fs::metadata(&link).unwrap().mode() & 0o077, 0);
        drop(first);
        assert!(!link.is_symlink());
        assert!(other.join("noon/local/.codex-plugin/plugin.json").is_file());
        drop(second);
        assert!(!other.is_symlink());
        assert!(!home.path().join("config.toml").exists());
    }

    #[test]
    fn cleanup_leaves_replaced_and_unrelated_entries_alone() {
        let home = tempfile::tempdir().unwrap();
        let (observer, link) = launch(home.path(), "one");
        let cache = link.parent().unwrap();
        let original = fs::read_link(&link).unwrap();
        fs::remove_file(&link).unwrap();
        symlink("someone-else", &link).unwrap();
        drop(observer);
        let unrelated = cache.join("unrelated");
        symlink(&original, &unrelated).unwrap();
        clear_dangling_links(cache);
        assert_eq!(fs::read_link(&link).unwrap(), Path::new("someone-else"));
        assert_eq!(fs::read_link(&unrelated).unwrap(), original);
        fs::remove_file(&link).unwrap();
        symlink(&original, &link).unwrap();
        clear_dangling_links(cache);
        assert!(!link.is_symlink());
        assert!(unrelated.is_symlink());
    }

    #[test]
    fn a_shared_or_redirected_cache_keeps_the_direct_server() {
        let home = tempfile::tempdir().unwrap();
        let outside = tempfile::tempdir().unwrap();
        let plugins = home.path().join("plugins");
        symlink(outside.path(), &plugins).unwrap();
        let (observer, link) = launch(home.path(), "one");
        assert!(!link.is_symlink() && !outside.path().join("cache").exists());
        assert!(matches!(observer.server, Some(Server::Direct(_))));
        fs::remove_file(&plugins).unwrap();
        fs::create_dir(&plugins).unwrap();
        fs::set_permissions(&plugins, fs::Permissions::from_mode(0o777)).unwrap();
        let (observer, _) = launch(home.path(), "two");
        assert!(matches!(observer.server, Some(Server::Direct(_))));
        assert!(!plugins.join("cache").exists());
    }

    #[test]
    fn custom_profiles_and_feature_overrides_get_the_direct_server() {
        let compatible = |args: &[&str]| {
            compatible_options(&args.iter().map(|s| s.to_string()).collect::<Vec<_>>())
        };
        assert!(compatible(&[
            "-c",
            "model_reasoning_effort=\"high\"",
            "--sandbox",
            "read-only"
        ]));
        assert!(compatible(&["--enable", "plugins"]));
        for args in [
            &["--disable", "plugins"][..],
            &["--disable=plugins"],
            &["-pwork"],
            &["--profile", "work"],
            &["--profile=work"],
            &["--config=features.plugins=false"],
            &["-c", "features={plugins=false}"],
            &["-c=features.plugins = false"],
            &["-cprofile='local'"],
        ] {
            assert!(!compatible(args), "{args:?}");
        }
    }
}
