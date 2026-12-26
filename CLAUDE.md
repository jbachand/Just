# CLAUDE.md

Claude Code reads this file in a clone of Just. The guidance for every coding agent is in AGENTS.md, imported here
so there is one copy:

@AGENTS.md

## Claude Code specifics

- `/just-first-port` (in `.claude/skills/just-first-port`) runs the first-port procedure from
  [docs/FIRST_PORT.md](docs/FIRST_PORT.md): find one real candidate in the developer's own app, propose it, and
  after their yes prove it (HydraDOM next to a `WKWebView` for a page, `just-sdk --offline` for a script) and
  integrate it on a branch. Offer it when a developer is new to Just or HydraDOM, or asks how to start.
- Run `swift test` with output sent to a file (see AGENTS.md, "Build and test"); a hung test prints nothing.
