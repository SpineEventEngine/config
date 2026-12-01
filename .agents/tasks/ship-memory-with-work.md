---
slug: ship-memory-with-work
branch: ship-memory-with-work
owner: claude
status: in-review
started: 2026-12-01
---

## Goal

Team-memory edits ship on the branch, and in the PR, of the work that taught
them — and every consumer gets that rule on its next `./config/pull`, not only
`config`.

## Context

- `.agents/memory/README.md` → "Write protocol" said: write memory
  **uncommitted**, and "do not auto-commit" it with an unrelated PR. A memory-only
  PR costs a full CI run for a Markdown edit, so the team overruled it
  (`time` PR #204, commit `1213f2ad`, carries the new wording).
- Consumers got the README copied once, by the `cp -R .agents ..` that `migrate`
  dropped in `5e1006c8` (2026-06-02). Since then `pull` treats all of
  `.agents/memory/` as repo-owned, so editing `config`'s copy changes nothing
  downstream. `AGENTS.md`, which `pull` does refresh, points agents at that README
  for the write protocol.
- Option (b), moving the protocol into the `agents` guidelines, still leaves each
  consumer's stale README saying "do not commit", so it needs (a) anyway.

## Plan

- [x] README: new steps 1–2 (ship with the work; surface it and list the commit
      in the PR description); a note that `pull` owns this file.
- [x] `migrate`: copy `.agents/memory/README.md` on every pull, next to
      `AGENTS.md`; `MEMORY.md` and the entries stay repo-owned.
- [x] Docs that called all of `.agents/memory/` repo-owned: `README.md`,
      `docs/project.md`, the `migrate` and `adopt-shared-agents` comments.
- [x] `AGENTS.md` review filter, and its copy in `.github/copilot-instructions.md`:
      memory entries are consumer-owned, so reviewers in consumers must no longer
      skip them; the README stays skipped.
- [x] `scripts/test-migrate-memory-protocol.sh`: real `migrate` against a fake
      `config`; README refreshed, `MEMORY.md` and entries untouched, a consumer
      without `.agents/` gets the README alone, second run is a no-op. 12/12 pass;
      `master`'s `migrate` fails 4. The other seven `scripts/test-*.sh` pass.

## Log

- 2026-12-01 — drafted; executing (the session was asked to work autonomously
  through the PR).
- 2026-12-01 — implemented. Survey of the 49 unarchived org repos: 10 carry a
  memory README; 9 still hold config's original seed (`899d9e55`), `elastic` has
  its own (flat layout, no categories), which its next pull replaces.
  `.agents/tasks/README.md` has the same seed-once shape but never changed since
  seeding, so every consumer still matches; left alone.
