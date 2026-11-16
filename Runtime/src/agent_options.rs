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
const OWNED_CONFIG: [&str; 3] = ["hooks", "mcp_servers.noon", "projects"];

pub fn validate(options: &[String]) -> Result<()> {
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
        let config = if option == "-c" || option == "--config" {
            options.get(index + 1).map(String::as_str)
        } else {
            option
                .strip_prefix("--config=")
                .or_else(|| option.strip_prefix("-c").filter(|rest| !rest.is_empty()))
        };
        if let Some(value) = config {
            let key = value.trim_start_matches(['"', '\'']).trim();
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
            assert!(validate(&bad).is_err(), "{bad:?}");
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
            assert!(validate(&good).is_ok(), "{good:?}");
        }
        assert!(validate(&vec!["x".to_string(); 33]).is_err());
    }
}
