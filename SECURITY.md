# Security

Noon runs coding agents with your permissions and owns their workspaces,
terminals and Git operations. A flaw in it can reach your code and your
machine, so please report one privately.

## Reporting a vulnerability

- **Preferred:** open a private advisory:
  [Report a vulnerability](https://github.com/snehith01001110/noon/security/advisories/new)
  (the repository's Security tab).
- **Otherwise:** email snehithn5@gmail.com with "Noon security" in the
  subject.

Don't open a public issue, pull request or discussion about a vulnerability.
Include the Noon version, macOS (and the Linux host, if one is involved),
what an attacker needs, and the steps that show it. The maintainer will
answer, agree a fix and a date with you, and credit you in the release notes
unless you'd rather not be named. Please keep a report private until a fixed
release is out, or for 90 days, whichever comes first.

## Supported versions

Only the latest release is fixed. It's at
[noon-releases](https://github.com/snehith01001110/noon-releases/releases/latest),
and installed copies update through Noon → Check for Updates….

## In scope

- the app (`Noon.app`) and its helpers (`atlas-runtime`, `atlas-layout`);
- the runtime Noon installs on an SSH host (`~/.noon`), and its connection;
- the hooks and the read-only MCP server Noon gives the agents it runs;
- workspace creation, cleanup and merge, and anything that could delete or
  expose work Noon was told to keep;
- the update feed and its signature checks;
- Noon for iPhone: its pairing, the phone gateway (`noon-phone-gateway`)
  and its key, the phone socket, the removal of the `authorized_keys` lines
  older versions wrote, the server its notifications go
  through (`noon-phone/push`), and the iPhone app ([docs/PHONE.md](docs/PHONE.md)).

Out of scope:

- vulnerabilities in Claude Code, Codex or other agents themselves;
- attacks that need control of your user account already;
- limits the documentation already describes, such as programs a
  repository's own Git configuration runs (Noon Help, "Agents share your
  repository's Git settings"), unless you find a way past what is
  described.
