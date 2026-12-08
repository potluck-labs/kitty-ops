# Domain Docs

How the engineering skills should consume this repo's domain documentation when exploring the codebase.

## Copies and local docs

This repo has two kinds of domain doc. The copies come word for word from the `kitty` repo (ADR 0002). The local docs belong to this repo alone. See "Shared docs" in `CLAUDE.md`.

| | Copied from `kitty`: never edit here | Local: edit here |
|---|---|---|
| Glossary | `GLOSSARY.md` | `GLOSSARY-LOCAL.md` |
| ADRs | `docs/adr/*.md` | `docs/adr/local/*.md` |

## Before exploring, read these

- **`GLOSSARY.md`** and **`GLOSSARY-LOCAL.md`** at the repo root.
- **`docs/adr/`** and **`docs/adr/local/`**: read ADRs that touch the area you're about to work in.

If any of these files don't exist, **proceed silently**. Don't flag their absence, and don't create them upfront.

## Writing terms and ADRs

- **A new term** goes only in `GLOSSARY-LOCAL.md`, in the same format as `GLOSSARY.md`. Create the file when the first local term is resolved. A local term never redefines a term in `GLOSSARY.md`.
- **A new ADR** goes only in `docs/adr/local/`, numbered from 0001 in that folder, such as `docs/adr/local/0001-<slug>.md`. Cite it as "local ADR 0001". "ADR 0001" alone always means the copy from `kitty`.
- **A change to `GLOSSARY.md` or to an ADR directly in `docs/adr/`**: don't make it. Stop and tell the human that it must change in `kitty` first. It arrives here later through a ticket that carries the new text.
- **A local term or decision that seems to matter to another repo**: say so. The human moves it to `kitty`.

## File structure

```
/
├── GLOSSARY.md            ← copy from kitty
├── GLOSSARY-LOCAL.md      ← this repo's own terms
└── docs/adr/
    ├── 0002-separate-repos-with-shared-docs-pushed-down.md   ← copies from kitty
    ├── ...
    └── local/
        └── 0001-<slug>.md                  ← this repo's own decisions
```

## Use the glossary's vocabulary

When your output names a domain concept (in an issue title, a refactor proposal, a hypothesis, a test name), use the term as defined in `GLOSSARY.md` or `GLOSSARY-LOCAL.md`. Don't drift to synonyms the glossary explicitly avoids.

If the concept you need isn't in either glossary yet, that's a signal: either you're inventing language the project doesn't use (reconsider) or there's a real gap (note it for `/domain-modeling`).

## Flag ADR conflicts

If your output contradicts an existing ADR, surface it explicitly rather than silently overriding:

> _Contradicts ADR 0002 (separate repos), but worth reopening because…_

A conflict with a copied ADR is reopened in `kitty`, not here.
