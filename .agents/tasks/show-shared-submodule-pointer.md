---
slug: show-shared-submodule-pointer
branch: claude/jovial-leakey-862b42
owner: claude
status: in-review
started: 2026-12-16
---

## Goal

Treat the pointer of `.agents/shared` the way we treat that of `config`: remove
`ignore = all`, so that a pointer left out of a `./config/pull` commit is visible.

## Context

- The setting came with the submodule (PR #677), when its pointer was never meant to be
  committed. Since PR #839, each `./config/pull` commits it.
- It hid a moved pointer from `git status` and `git diff`, a staged one from
  `git diff --cached`, and a committed one from `git show --stat`. Sessions left the
  pointer out of their PRs without noticing.
- `config` is floated by `init-submodules` in the same way and has always been visible.
- Accepted costs: fresh worktrees often show `.agents/shared` as modified, and PRs that
  commit different pointers conflict. Both already hold for `config`.

## Plan

- [x] `.gitmodules`: remove the setting.
- [x] `adopt-shared-agents`: stop declaring it, and remove it from consumers. Each gets
      this with its next `./config/pull`.
- [x] `AGENTS.md`: when to commit the two pointers, and when to leave them out.
- [x] Update the comments of `init-submodules` and `pull`.
- [x] `scripts/test-pull-stages-shared-pointer.sh`: adoption removes the setting, and
      `git status` shows a pointer left out.
