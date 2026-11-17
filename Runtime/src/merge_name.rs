//! The name a merge commit gives a task (split from merge.rs, N9).
use crate::database::Session;

/// PL24: a task as the user reads it: their own name, else the agent's title, else
/// the instructions. A task's copy has neither name of its own: its task's are used.
pub fn task_name(session: &Session, task: Option<&Session>) -> String {
    let named = |t: &Option<String>| {
        t.as_deref()
            .filter(|t| !t.trim().is_empty())
            .map(str::to_owned)
    };
    let source = task.unwrap_or(session);
    named(&source.user_title)
        .or_else(|| named(&source.agent_title))
        .unwrap_or_else(|| session.title.clone())
}

/// The merge commit's name for a task: the first line of its name or instructions
/// with text, without control characters, at most 120 characters. Lines end where
/// the app's name for the task ends them (Swift's `isNewline`).
pub fn commit_subject(instructions: &str) -> String {
    let line = instructions
        .split(|c| {
            matches!(
                c,
                '\n' | '\r' | '\u{0B}' | '\u{0C}' | '\u{85}' | '\u{2028}' | '\u{2029}'
            )
        })
        .find(|line| !line.trim().is_empty())
        .unwrap_or_default();
    let subject: String = line
        .trim()
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .take(120)
        .collect();
    subject.trim_end().to_owned()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_merge_is_named_by_the_first_line_of_its_instructions() {
        assert_eq!(
            commit_subject("\n  Fix the login bug  \n\nLog:\nerror at x"),
            "Fix the login bug"
        );
        assert_eq!(commit_subject("a\tb\r\nc"), "a b");
        assert_eq!(commit_subject("one\rtwo"), "one");
        assert_eq!(commit_subject("\u{2028}one\u{2029}two"), "one");
        assert_eq!(commit_subject(&"é".repeat(200)), "é".repeat(120));
    }
}
