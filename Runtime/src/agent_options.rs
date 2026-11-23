//! PL5: the options a user chose for a task's agent (its model, how far it may go
//! without asking, anything else), placed before Noon's own on its command line.
//! The app maps its words to each agent's options (Core's `AgentOptions`); the
//! runtime refuses what Noon sets itself, so no option can undo Noon's hooks, its
//! session, its MCP server, its copies' folders or the trust it records.
use anyhow::{bail, Result};

const MAX: usize = 32;
const MAX_BYTES: usize = 1024;
const OWNED: [&str; 6] = [
    "--plugin-dir",
    "--session-id",
    "--mcp-config",
    "--resume",
    "--continue",
    "--add-dir",
];
/// Claude Code's options that resume another session or run the agent outside
/// Noon's terminal and workspace (checked on 2.1.330's --help).
const CLAUDE_OWNED: [&str; 10] = [
    "--from-pr",
    "--teleport",
    "--fork-session",
    "--worktree",
    "--tmux",
    "--bg",
    "--background",
    "--cloud",
    "--environment",
    "--remote-control",
];
const OWNED_CONFIG: [&str; 4] = [
    "hooks",
    "mcp_servers.noon",
    "projects",
    "tui.terminal_title",
];

/// Claude Code's short flags that take no value, so a letter after one in a
/// cluster is another flag (`-p`, `-v`, `-h`; `-d` and `-r` take a value).
const CLAUDE_BOOLEAN_SHORT: [char; 3] = ['p', 'v', 'h'];

pub fn validate(options: &[String], provider: &str) -> Result<()> {
    let claude = provider == "Claude Code";
    if options.len() > MAX {
        bail!("At most {MAX} agent options");
    }
    for (index, option) in options.iter().enumerate() {
        if option.len() > MAX_BYTES || option.contains('\0') {
            bail!("An agent option must be at most {MAX_BYTES} bytes");
        }
        if option == "--" {
            bail!("Agent options can't hold a bare --: the instructions follow it");
        }
        let name = option.split('=').next().unwrap_or(option);
        if OWNED.contains(&name) {
            bail!("Noon sets {name} itself");
        }
        if claude && CLAUDE_OWNED.contains(&name) {
            bail!("{name} would take the agent out of Noon's session or workspace");
        }
        // Claude Code's short forms of --continue, --resume and --worktree (also
        // joined: -r<id>), and after its boolean short flags in one cluster (`-pc`
        // reads as `-p -c`).
        if claude && !option.starts_with("--") {
            let mut short = option.strip_prefix('-').unwrap_or("").chars();
            let first = short.find(|c| !CLAUDE_BOOLEAN_SHORT.contains(c));
            match first {
                Some(flag @ ('c' | 'r')) => bail!("Noon sets -{flag} itself"),
                Some('w') => bail!("-w would take the agent out of Noon's workspace"),
                _ => {}
            }
        }
        if claude {
            continue;
        }
        // Codex: `-c KEY=VALUE`, `-c=KEY=VALUE`, `-cKEY=VALUE`, `--config[=]KEY=VALUE`.
        let config = if option == "-c" || option == "--config" {
            options.get(index + 1).map(String::as_str)
        } else {
            option.strip_prefix("--config=").or_else(|| {
                option
                    .strip_prefix("-c")
                    .filter(|_| !option.starts_with("--"))
            })
        };
        if let Some(value) = config {
            let key = value.trim_start_matches(['=', '"', '\'', ' ']).trim();
            if OWNED_CONFIG.iter().any(|owned| key.starts_with(owned)) {
                bail!("Noon sets that part of Codex's configuration itself");
            }
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    fn v(items: &[&str]) -> Vec<String> {
        items.iter().map(|s| s.to_string()).collect()
    }

    #[test]
    fn noons_own_options_and_a_bare_double_dash_are_refused() {
        for bad in [
            v(&["--plugin-dir", "/x"]),
            v(&["--session-id=abc"]),
            v(&["--mcp-config", "{}"]),
            v(&["--resume"]),
            v(&["--"]),
            v(&["-c", "hooks.Stop=[]"]),
            v(&["-c", "mcp_servers.noon.command=\"x\""]),
            v(&["--config=projects={}"]),
            v(&["-chooks.Stop=[]"]),
            v(&["--add-dir", "/elsewhere"]),
        ] {
            assert!(validate(&bad, "Codex").is_err(), "{bad:?}");
        }
        for bad in [v(&["-c=hooks.Stop=[]"]), v(&["-c", "=hooks.x=1"])] {
            assert!(validate(&bad, "Codex").is_err(), "{bad:?}");
        }
        for bad in [
            v(&["-c"]),
            v(&["-r", "abc"]),
            v(&["-rabc"]),
            v(&["--continue"]),
            v(&["-pc"]),
            v(&["-pr", "abc"]),
            v(&["-vpc"]),
            v(&["-hrabc"]),
            v(&["-w"]),
            v(&["-pw", "tree"]),
            v(&["--worktree=x"]),
            v(&["--from-pr", "12"]),
            v(&["--teleport"]),
            v(&["--fork-session"]),
            v(&["--tmux=classic"]),
            v(&["--bg"]),
            v(&["--background"]),
            v(&["--cloud", "fix it"]),
            v(&["--environment", "ccpool_x"]),
            v(&["--environment=ccpool_x"]),
            v(&["--remote-control"]),
        ] {
            assert!(validate(&bad, "Claude Code").is_err(), "{bad:?}");
        }
        // A value-taking flag's value isn't a flag: `-dc` is --debug's filter "c".
        for good in [v(&["-dc"]), v(&["-nc"]), v(&["--effort", "high"])] {
            assert!(validate(&good, "Claude Code").is_ok(), "{good:?}");
        }
        for good in [
            v(&["--model", "opus", "--permission-mode", "plan"]),
            v(&[
                "-m",
                "gpt-5",
                "--sandbox",
                "read-only",
                "--ask-for-approval",
                "never",
            ]),
            v(&["-c", "model_reasoning_effort=\"high\""]),
            v(&["--dangerously-skip-permissions"]),
        ] {
            assert!(validate(&good, "Codex").is_ok(), "{good:?}");
        }
        assert!(validate(
            &v(&["--model", "opus", "--permission-mode", "plan"]),
            "Claude Code"
        )
        .is_ok());
        // EF1: Effort's options pass for both agents.
        assert!(validate(&v(&["--effort", "xhigh"]), "Claude Code").is_ok());
        assert!(validate(&v(&["-c", "model_reasoning_effort=\"max\""]), "Codex").is_ok());
        assert!(validate(&vec!["x".to_string(); 33], "Codex").is_err());
    }
}
