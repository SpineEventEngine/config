---
slug: plugin-portal-preflight
branch: plugin-portal-preflight
owner: claude
status: in-review
started: 2026-12-21
related-memories:
  - plugin-publications-created-late
---

## Goal

A rejection by the Gradle Plugin Portal fails a publication before any upload to
a Maven repository. The version stays `unpublished`, so a fix and a re-run can
publish it.

## Context

- `tool-base` run 50878291830 (2026-12-21) was the first non-snapshot publication of
  its plugins. It uploaded all Maven publications, and the Portal then rejected two
  of the three plugin modules: "The provided tag(s) 'gradle' are forbidden. All
  forbidden tags are: 'gradle', 'plugin'." The version was left published but not
  attested, and was deleted from both Maven repositories by hand.
- The third module, `gradle-root-plugin`, was accepted. `io.spine.root` and
  `io.spine.settings` `2.0.0-M1` are on the Portal.
- The Portal checks a declaration on its server, and only at an upload. Plugin modules
  disable `publishPlugins` for snapshots, so the first milestone is the first time
  the Portal sees a declaration.
- `com.gradle.plugin-publish` 2.2.1, read from its sources: with `--validate-only`,
  `publishPlugins` runs the same local checks, then posts the same request (plugin ID,
  version, coordinates, tags, URLs, artifact digests) to
  `/api/v1/publish/versions/validate/<id>`, signed with the key and the secret,
  rather than to `/api/v1/publish/versions/new/<id>`. It uploads and activates
  nothing. What the server checks for this request is not documented.
- Probed by the owner on 2026-12-21, with the Portal keys, on `jvm-tool-plugins` of
  `tool-base` `2.0.0-M1`: the validation failed with the tag `gradle`, and passed
  without it. Neither run left a version on the Portal.
- Probed by the owner the same day on `gradle-root-plugin`, whose `io.spine.root`
  `2.0.0-M1` the Portal had from the failed run: the validation failed with "Plugin:
  'io.spine.root', version: '2.0.0-M1' exists already." The Portal still lists that
  one version, unchanged.
- The option follows the task name it applies to. After the selector `publishPlugins`
  it reaches the task of every project. After a task path, it reaches that task alone,
  and the tasks named before it upload. Checked against a loopback stand-in for
  the Portal.

## Decisions

- The validation is a workflow step, not a task required before uploads. A module
  has one `publishPlugins` task, which either validates or uploads in an invocation.
  A second task of the same type needs the classes of the plugin, which are not on
  the classpath of `buildSrc`. Putting them there would break every `plugins { }`
  request that names the version of the plugin.
- `pluginPortalUploads` lists the enabled `publishPlugins` tasks, so the step skips
  the validation where Gradle would fail on a missing task, and where a disabled one
  would have its dependencies built for nothing.
- `checkPluginTags` moves to the shared `buildSrc`. It fails `check`, and every
  upload requires it, so the known rule needs neither credentials nor the Portal.
- The step stops a repeated run when the Portal has a plugin of the version and no
  Maven repository has a file of it, which `publicationState` reports as
  `unpublished`. This is wanted: `publish` depends on `publishPlugins`, so without
  the step the run would upload to the Maven repositories, fail at the Portal, and
  leave the version published and not attested. The way out is the next version, or
  switching the upload of that plugin off for this one, and the step says so.

## Plan

- [x] `PluginPortal.kt`: `CheckPluginTags`, `PluginPortalUploads`, and their
      registration from `SpinePublishing.configured()`.
- [x] `PublishingExts`: `requireBeforeUploads` names the upload task through
      `PluginPortal`.
- [x] `publishing.yml`: the `Validate the publication to the Gradle Plugin Portal`
      step, and the comments around it.
- [x] Tests: `PluginPortalIgTest`, and a case in `ContinuedPublicationIgTest`.
- [x] Probe with the Portal credentials whether `--validate-only` reports a forbidden
      tag. It does.
- [x] Probe whether `--validate-only` reports a version that is already on the Portal.
      It does.
- [ ] `tool-base`: drop its own `checkPluginTags` from `module.gradle.kts` when it
      pulls this `config`, as two tasks of one name fail the configuration.
- [ ] After merge: watch the first non-snapshot `Publish` run of a consumer with
      a plugin module.

## Log

- 2026-12-21 — designed and implemented; staged for review, not committed.
- 2026-12-21 — verified: `./gradlew :buildSrc:test detekt` passes. The two commands of
  the new step were run with `com.gradle.plugin-publish` 2.2.1 against a loopback
  stand-in for the Portal: a disabled upload is not listed, a forbidden tag fails
  `checkPluginTags` before any request, and clean declarations send `validate`
  requests only.
- 2026-12-21 — the owner probed the Portal (see Context): a validation rejects
  a forbidden tag. Comments and KDoc brought in line.
- 2026-12-21 — committed as `e7c734ca`.
- 2026-12-21 — the owner probed the Portal again: a validation rejects a version
  it already has. Comments, KDoc, and the advice of the step brought in line.
- 2026-12-21 — pull request 864 opened. The should-fix suggestions of the pre-PR
  reviewers applied: wording of the KDoc, the separator between plugins in
  the message of `checkPluginTags`, the log line of `pluginPortalUploads`, and
  the constant for the task group.
- 2026-12-21 — on the owner's review: the comments of the new step in
  `publishing.yml` say what it does and what its commands need, without the history
  of how it came about. That history is in this file and in the pull request.
