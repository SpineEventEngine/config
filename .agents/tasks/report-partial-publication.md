---
slug: report-partial-publication
branch: report-partial-publication
owner: claude
status: in-review
started: 2026-12-16
---

## Goal

When a `Publish` run leaves a version published in part, the run stays red, finishes
the other uploads, and states which files are missing from which registry and what
to do about it.

## Context

- `core-jvm` run 49881560591 failed on a `409` from GitHub Packages for one file of
  `spine-server` `2.0.0-SNAPSHOT.1061`, most likely on Gradle's retry of a half-stored
  PUT. The file then answered `404` to a read, so the version could not be completed.
- The run said only "Publish failed", and advised a re-run whose sole purpose was to
  learn that the version needs a bump.
- Decided: a gap in any registry is a failure that needs fixing. No registry is
  secondary, and nothing repairs a version: the next one replaces it.

## Plan

- [x] `publishing.yml`: publish with `--continue`.
- [x] `requireBeforeUploads` in `PublishingExts`: uploads, `publishPlugins` included,
      depend on the manifests and on `checkCredentials` of the whole build. So,
      `--continue` cannot upload part of a version that does not build, or lacks
      the credentials for a repository.
- [x] `PublicationState`: write the explanation to `build/publication/report.txt`.
- [x] `publishing.yml`: report the state after a failed upload in an annotation and
      the job summary.
- [x] Tests: `ContinuedPublicationIgTest`, `PublicationStateIgTest`.
- [ ] After merge: watch the first `Publish` runs of consumers that pull this `config`.

## Log

- 2026-12-16 — plan approved, implemented.
- 2026-12-16 — review findings applied: the uploads wait for the whole build, as modules
  may open `spinePublishing` on their own (`logging`), and `publishPlugins` waits for
  the credentials check. `:buildSrc:build detekt` green, 333 tests. The state check
  named the 7 missing files of the real `.1061`; dry runs of `publish` in `compiler`,
  `core-jvm-compiler`, `tool-base`, and `logging` put every upload after the checks.
- npm publishing (`publishJs`) does not wait for these checks. No consumer is known to use it.
