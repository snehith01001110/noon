//! The agents' coordination (PROVIDER_RELEASE_CONTRACT.md): what Noon tells an agent
//! about the other tasks of its project.
//!
//! `facts` answers the questions (who else is here, what is known about a
//! file, what this task shares, where a name is, what changed since the agent
//! was last told) from the runtime's stores, read-only, bounded, each answer
//! saying how fresh it is. The hook adapter (AC2) and the MCP server (AC3)
//! render its answers; neither writes to a store.

pub mod contested;
pub mod facts;
pub mod hooks;
pub mod mcp;
pub mod text;
pub mod tools;

#[cfg(test)]
mod callers_tests;
#[cfg(test)]
mod contested_tests;
#[cfg(test)]
mod copies_tests;
#[cfg(test)]
mod gaps_tests;
#[cfg(test)]
mod goals_tests;
#[cfg(test)]
mod merges_tests;
#[cfg(test)]
mod names_tests;
#[cfg(test)]
mod patches_tests;
#[cfg(test)]
mod tests;
#[cfg(test)]
mod words_tests;
