//! FB3: a task's Changes read races the agent writing its files. Git hashes a
//! file it finds changed, and a file shrinking or being replaced under it fails
//! the whole read ("short read while indexing", "cannot hash", or no message at
//! all), so the realistic soak saw one failed `session.changes` a run. The read
//! changes nothing, so it is asked once more after a moment; a second failure is
//! reported as before.

use anyhow::Result;
use std::time::Duration;

/// How a Git read that ran out of its time begins its error.
pub const TIMED_OUT: &str = "Git inspection timed out";

/// How long to wait before asking again: long enough for a write in progress to
/// finish, short against the app's 3 s poll.
pub const RETRY_AFTER: Duration = Duration::from_millis(150);

/// Whether `error` is a Git failure worth one more try: Git's own failure, not a
/// timeout, a cancellation or a refusal of the request.
pub fn transient(error: &anyhow::Error) -> bool {
    let text = format!("{error:#}");
    text.contains("Git inspection failed")
}

/// `read`, again once after `RETRY_AFTER` when it failed transiently.
pub fn retrying<T>(mut read: impl FnMut() -> Result<T>) -> Result<T> {
    match read() {
        Err(error) if transient(&error) => {
            std::thread::sleep(RETRY_AFTER);
            read()
        }
        other => other,
    }
}

/// Git's diagnostic, or its exit status when it printed none (the first soak's
/// failure said only "Git inspection failed: ").
pub fn describe(diagnostic: &[u8], status: &std::process::ExitStatus) -> String {
    let text = String::from_utf8_lossy(diagnostic);
    if text.trim().is_empty() {
        format!("no message ({status})")
    } else {
        text.into_owned()
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use anyhow::anyhow;

    #[test]
    fn a_transient_git_failure_is_read_again_once() {
        let mut calls = 0;
        let result = retrying(|| {
            calls += 1;
            if calls == 1 {
                Err(anyhow!(
                    "Git inspection failed: error: short read while indexing a.ts"
                ))
            } else {
                Ok(7)
            }
        });
        assert_eq!((result.unwrap(), calls), (7, 2));
        // A second failure is the answer.
        let mut calls = 0;
        let result: Result<i32> = retrying(|| {
            calls += 1;
            Err(anyhow!("Git inspection failed: fatal: cannot hash a.ts"))
        });
        assert!(result.is_err());
        assert_eq!(calls, 2);
    }

    #[test]
    fn timeouts_and_refusals_are_not_retried() {
        for message in [
            "Git inspection timed out; refresh to try again",
            "Workspace is still preparing",
            "Repository inspection cancelled during runtime shutdown",
        ] {
            let mut calls = 0;
            let _: Result<()> = retrying(|| {
                calls += 1;
                Err(anyhow!(message))
            });
            assert_eq!(calls, 1, "{message}");
        }
    }

    #[test]
    fn an_empty_diagnostic_says_the_exit_status() {
        use std::os::unix::process::ExitStatusExt;
        let status = std::process::ExitStatus::from_raw(128 << 8);
        assert!(describe(b"", &status).contains("128"));
        assert!(describe(b"  \n", &status).starts_with("no message"));
        assert_eq!(describe(b"fatal: x\n", &status), "fatal: x\n");
    }
}
