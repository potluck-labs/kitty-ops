## Agent skills

### Issue tracker

Issues live in GitHub Issues on `potluck-labs/kitty-ops`, managed with the `gh` CLI. See `docs/agents/issue-tracker.md`.

### Domain docs

Single-context: one `GLOSSARY.md` and `docs/adr/` at the repo root. See `docs/agents/domain.md`.

## Shared docs

`GLOSSARY.md`, the ADRs directly in `docs/adr/`, and the files in `contracts/` are word-for-word copies from the `kitty` repo. Never edit them, except in a PR that closes a ticket carrying the new text from `kitty`. If one of them looks wrong or needs a change, stop and tell the human to change it in `kitty` first.

Decisions and terms that matter only to this repo go in `docs/adr/local/` and `GLOSSARY-LOCAL.md`. Cite a local ADR as "local ADR 0001".
