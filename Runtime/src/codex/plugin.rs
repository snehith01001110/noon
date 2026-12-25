//! Codex starts title generation in a temporary thread. Its whole-table
//! `mcp_servers` override loses transports supplied on the command line
//! (openai/codex#53087). Plugin servers are disabled separately for that
//! thread. Keep the declaration under Noon's private app data, outside the
//! workspace and the sandbox's writable scratch directories. Only the
//! interactive CLI sees the enablement flag for this task's cache link.

use anyhow::{ensure, Context, Result};
use atlas_syntax::toml_io;
use serde_json::{json, Value};
use std::{
    fs,
    io::{self, Read},
    os::{
        fd::AsRawFd,
        unix::fs::{symlink, DirBuilderExt, MetadataExt, PermissionsExt},
    },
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
                matches!(
                    key,
                    "profile" | "features" | "features.plugins" | "mcp_servers"
                )
            })
    })
}

/// The global feature probe can't see the worktree's own settings. Also,
/// Codex prefers an explicit server to a plugin with the same name. Check
/// again after setup on every start and resume. If either layer is ambiguous
/// keep the direct command and arguments that pin the server to this task.
pub(super) fn compatible_config(home: &Path, workspace: &Path) -> bool {
    layer_allows_plugin(home, b"config.toml").unwrap_or(false)
        && layer_allows_plugin(workspace, b".codex/config.toml").unwrap_or(false)
}

fn layer_allows_plugin(root: &Path, name: &[u8]) -> Result<bool> {
    const LIMIT: u64 = 1024 * 1024;
    let file = match crate::files::open_regular(root, name) {
        Ok(file) => file,
        Err(error) => {
            return Ok(error
                .downcast_ref::<io::Error>()
                .is_some_and(|e| e.kind() == io::ErrorKind::NotFound));
        }
    };
    let mut text = String::new();
    file.take(LIMIT + 1).read_to_string(&mut text)?;
    ensure!(text.len() as u64 <= LIMIT);
    let config: toml_io::Table = toml_io::from_str(&text)?;
    let plugins = config.get("features").and_then(|f| f.get("plugins"));
    let noon = config.get("mcp_servers").and_then(|m| m.get("noon"));
    Ok(plugins.is_none_or(|value| value.as_bool() == Some(true)) && noon.is_none())
}

pub(super) enum Server {
    Plugin(Link),
    Direct(toml_io::Value),
}

impl Server {
    pub(super) fn declare(home: Option<&Path>, data: &Path, mut server: Value) -> Result<Self> {
        server["startup_timeout_sec"] = json!(5);
        server["tool_timeout_sec"] = json!(5);
        server["default_tools_approval_mode"] = json!("approve");
        if let Some(home) = home {
            if let Ok(link) = Link::create(home, data, &server) {
                return Ok(Self::Plugin(link));
            }
        }
        Ok(Self::Direct(toml_io::Value::try_from(server)?))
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

const MARKET_PREFIX: &str = "noon-atlas-codex-";
const SUFFIX_LEN: usize = 16;

pub(super) struct Link {
    market: String,
    path: PathBuf,
    bundle: tempfile::TempDir,
    // Released after the private bundle has been removed.
    _lease: fs::File,
}

impl Link {
    fn create(home: &Path, data: &Path, server: &Value) -> Result<Self> {
        let cache = checked_subdirectory(home, &["plugins", "cache"])?;
        let storage = checked_subdirectory(data, &["codex-plugins"])?;
        clear_abandoned(&storage, &cache);
        let bundle = tempfile::Builder::new()
            .prefix(MARKET_PREFIX)
            .rand_bytes(SUFFIX_LEN)
            .permissions(fs::Permissions::from_mode(0o700))
            .tempdir_in(storage)?;
        let lease = claim(bundle.path())?;
        let market = bundle
            .path()
            .file_name()
            .and_then(|n| n.to_str())
            .context("missing plugin name")?
            .to_owned();
        // Codex's installed layout for local plugins is market/name/local.
        let root = bundle.path().join("noon/local");
        fs::create_dir_all(root.join(".codex-plugin"))?;
        fs::write(
            root.join(".codex-plugin/plugin.json"),
            br#"{"name":"noon","version":"1.0.0","description":"Read-only tools for this Noon task"}"#,
        )?;
        fs::write(
            root.join(".mcp.json"),
            serde_json::to_vec(&json!({"mcpServers":{"noon":server}}))?,
        )?;
        // Publishing is atomic. A collision leaves the existing entry alone.
        let path = cache.join(&market);
        symlink(bundle.path(), &path)?;
        Ok(Self {
            market,
            path,
            bundle,
            _lease: lease,
        })
    }
}

impl Drop for Link {
    fn drop(&mut self) {
        unlink_ours(&self.path, self.bundle.path());
    }
}

fn checked_subdirectory(root: &Path, components: &[&str]) -> Result<PathBuf> {
    ensure!(root.is_absolute());
    let mut path = root.canonicalize()?;
    check_directory(&path)?;
    for component in components {
        path.push(component);
        if let Err(error) = fs::DirBuilder::new().mode(0o700).create(&path) {
            if error.kind() != io::ErrorKind::AlreadyExists {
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

/// Never wait on another chat. A killed supervisor releases its lease even
/// if it didn't have a chance to remove the bundle or cache link.
fn claim(path: &Path) -> Result<fs::File> {
    check_directory(path)?;
    let file = crate::files::open_nofollow(path)?;
    ensure!(file.metadata()?.is_dir());
    ensure!(unsafe { libc::flock(file.as_raw_fd(), libc::LOCK_EX | libc::LOCK_NB) } == 0);
    Ok(file)
}

fn clear_abandoned(storage: &Path, cache: &Path) {
    let Ok(entries) = fs::read_dir(storage) else {
        return;
    };
    for entry in entries.flatten() {
        let name = entry.file_name();
        let Some(suffix) = name.to_str().and_then(|n| n.strip_prefix(MARKET_PREFIX)) else {
            continue;
        };
        if suffix.len() != SUFFIX_LEN || !suffix.bytes().all(|b| b.is_ascii_alphanumeric()) {
            continue;
        }
        let target = entry.path();
        // A contender can see a newly created directory before its creator
        // locks it. The first child appears only after the lease is held.
        if !entry.file_type().is_ok_and(|kind| kind.is_dir())
            || !target
                .join("noon")
                .symlink_metadata()
                .is_ok_and(|m| m.is_dir())
        {
            continue;
        }
        let Ok(_lease) = claim(&target) else { continue };
        unlink_ours(&cache.join(name), &target);
        // Only Noon's own private, leased directory. Nothing in Codex's
        // home is ever recursively deleted.
        let _ = fs::remove_dir_all(target);
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::codex::Observer;

    fn launch(home: &Path, owner: &str) -> (Observer, PathBuf) {
        let mut observer = Observer::new(owner, home).unwrap();
        let data = home.join("Noon data");
        fs::create_dir_all(&data).unwrap();
        observer.declare(&data, "project", Some(home)).unwrap();
        let link = match &observer.server {
            Some(Server::Plugin(link)) => link.path.clone(),
            _ => home.join("plugins/cache/unavailable"),
        };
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
                home.path().join("Noon data"),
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
        let storage = home.path().join("Noon data/codex-plugins");
        clear_abandoned(&storage, cache);
        assert_eq!(fs::read_link(&link).unwrap(), Path::new("someone-else"));
        assert_eq!(fs::read_link(&unrelated).unwrap(), original);
        assert!(!original.exists());
    }

    #[test]
    fn a_crash_releases_only_its_own_private_bundle_for_cleanup() {
        let home = tempfile::tempdir().unwrap();
        let (observer, link) = launch(home.path(), "live");
        let storage = home
            .path()
            .join("Noon data/codex-plugins")
            .canonicalize()
            .unwrap();
        let live = fs::read_link(&link).unwrap();
        assert!(live.starts_with(&storage));
        assert!(!live.starts_with(observer.directory.path()));
        let cache = link.parent().unwrap();
        let dead = storage.join(format!("{MARKET_PREFIX}0123456789abcdef"));
        let stale = cache.join(dead.file_name().unwrap());
        fs::create_dir_all(dead.join("noon/local")).unwrap();
        symlink(&dead, &stale).unwrap();
        let unrelated = storage.join("other");
        fs::create_dir_all(unrelated.join("noon")).unwrap();
        let lease = claim(&dead).unwrap();
        clear_abandoned(&storage, cache);
        assert!(dead.is_dir() && stale.is_symlink());
        drop(lease);
        clear_abandoned(&storage, cache);
        assert!(!dead.exists() && !stale.is_symlink());
        assert!(live.is_dir() && link.is_symlink() && unrelated.is_dir());
        drop(observer);
        assert!(!live.exists() && !link.is_symlink());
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
    fn ambiguous_configs_fall_back_but_unrelated_settings_keep_titles_and_tools() {
        let home = tempfile::tempdir().unwrap();
        let workspace = tempfile::tempdir().unwrap();
        let available = || compatible_config(home.path(), workspace.path());
        assert!(available());
        fs::write(
            home.path().join("config.toml"),
            "[mcp_servers.notes]\ncommand='notes'",
        )
        .unwrap();
        let project = workspace.path().join(".codex");
        fs::create_dir(&project).unwrap();
        let config = project.join("config.toml");
        fs::write(&config, "[features]\nplugins = true").unwrap();
        assert!(available());
        fs::write(&config, "[features]\nplugins = false").unwrap();
        assert!(!available());
        fs::write(&config, "[mcp_servers.noon]\ncommand = 'other'").unwrap();
        assert!(!available());
        fs::write(&config, "not valid toml").unwrap();
        assert!(!available());
        fs::write(&config, " ".repeat(1024 * 1024 + 1)).unwrap();
        assert!(!available());
        fs::remove_file(&config).unwrap();
        symlink(home.path().join("config.toml"), &config).unwrap();
        assert!(!available());
        fs::remove_file(&config).unwrap();
        fs::remove_dir(&project).unwrap();
        symlink(home.path(), &project).unwrap();
        assert!(!available());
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
            &["-c", "mcp_servers={noon={command='other'}}"],
            &["--config=mcp_servers={}"],
        ] {
            assert!(!compatible(args), "{args:?}");
        }
    }
}
