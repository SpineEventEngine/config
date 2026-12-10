---
slug: maven-central-throttling
branch: maven-central-throttling
owner: unassigned
status: draft
started: 2026-08-20
related-memories:
  - projectbuilder-in-memory-caches   # lives in `core-jvm-compiler`; promote to `.agents/shared`
---

## Goal

No Spine SDK build — local or CI — fails because Maven Central refuses to
serve us. Remote artifact traffic becomes *per machine, once* instead of
*per build run*, so that our aggregate footprint stays far below Sonatype's
consumption limits, and a throttled repository can no longer abort a build
whose artifacts are already on disk.

## Context

### What changed upstream

In May 2026 Sonatype tightened the consumption limits of Maven Central.
Traffic is now measured per organisation / network / egress address, and
the highest-volume consumers receive `429 Too Many Requests` — CI runner
pools also see `403 Forbidden`. Per the [Sonatype FAQ][faq]:

- During a block **every** request from that egress fails, including
  artifacts that would otherwise be served from the CDN edge cache.
- Repeated requests **extend** the block, up to 24 hours. Retrying harder
  is the one reaction guaranteed to make it worse.
- Ephemeral environments and tools that bypass dependency caches are named
  explicitly as the traffic pattern that triggers enforcement.

This is an industry-wide adjustment, not an outage and not a Spine problem:
Gradle, Trivy, Renovate, and TeamCity all carry public issues about it, and
Bitrise now runs dedicated Gradle mirrors for its customers.

### What we observed (2026-08-19/20, `core-jvm-compiler`)

- **Local.** `:gradle-plugin:test` failed 17 specs; every failure bottomed
  out in `429` for a single POM. The block covered the whole machine —
  unrelated builds included — and lasted about three hours.
- **CI.** `Build on Windows` failed 69 seconds in, resolving
  `kotlin-stdlib` for the `:buildSrc` classpath: `403 Forbidden` from
  `repo.maven.apache.org`, before a line of project code ran. A re-run on
  a different runner passed.
- `status.maven.org` reported all systems operational throughout — the
  block was ours, and the diagnosis has to start with that assumption.

### Why our builds are exposed

Four independent causes, each fixable on its own:

1. **`ProjectBuilder` cannot reuse the dependency cache — ever.**
   `ProjectBuilderImpl` builds its services from `TestGlobalScopeServices`,
   which overrides `createCacheFactory` to return
   `TestInMemoryCacheFactory`. Every "persistent" cache, the module
   metadata store included, is an empty in-memory map in each test JVM.
   `withGradleUserHomeDir(...)` does not change this — resolver ids, the
   user home, and the on-disk metadata all look correct while resolution
   still reports a miss. Any spec that resolves a real dependency graph
   therefore re-downloads it in full on **every run**.

2. **Production plugin code resolves at configuration time.**
   Paths such as `CoreJvmCompilerSettings.buildClasspath()` materialise a
   project's `compileClasspath` eagerly, which is what drags resolution
   into unit tests at all — and, for consumers, into IDE sync.

3. **A repository *error* aborts resolution.** Unlike a miss, an error
   from one repository fails the whole resolution even when an earlier
   repository already holds the module. One throttled `mavenCentral()`
   entry breaks builds that do not need Central. Several of our TestKit
   settings templates also omitted the Spine registry and only worked
   because `~/.m2` happened to be warm.

4. **CI has no consolidation point.** Every job on every runner is a cold
   cache facing Central directly, including the `buildSrc` bootstrap that
   precedes any project configuration.

### Reference implementation

Causes 1 and 3 are already solved in `core-jvm-compiler` (merged in
[core-jvm-compiler#111]). The pattern to generalise:

| File                                          | Role                                                                                                                      |
|-----------------------------------------------|---------------------------------------------------------------------------------------------------------------------------|
| `base/src/testFixtures/.../StubResolution.kt` | `forbidNetworkResolution()` puts a stub project in offline mode; `stubRepository` locates the local fixture repo          |
| `gradle-plugin/build.gradle.kts`              | `stubRepoDeps` configuration + `prepareStubRepo` task mirror the needed artifacts out of the enclosing build's warm cache |
| `gradle-plugin/src/test/.../StandardRepos.kt` | serves that directory first, with `metadataSources { artifact() }`                                                        |

The result was verified under an **active** Central block: the previously
failing specs passed with zero network access. Offline mode is the load-
bearing part — a gap fails loudly with "No cached version available for
offline mode" and names the artifact to add, instead of silently reaching
for the network.

## Plan

### Phase 1 — CI stops facing Central cold  (`config`)

- [ ] Audit the JVM workflows `config` distributes: confirm what
      `gradle/actions/setup-gradle` caches today and whether the
      `buildSrc` bootstrap classpath is covered by it.
- [ ] Evaluate seeding runners from a read-only dependency cache
      (`GRADLE_RO_DEP_CACHE`) — designed for exactly this
      "ephemeral environment reuses a warm cache" case.
- [ ] Make the re-run policy explicit in the workflow docs: a `403`/`429`
      from Central is an infrastructure signal; re-run the job once (a new
      runner means a new egress), never loop.
- [x] (deferred 2026-08-20; done 2026-11-02) Give the Windows CI job a cache
      to restore from.
      Diagnosed and costed; held pending evidence that it is needed.
      - `windows-latest` runs in exactly one workflow — `build-on-windows.yml`,
        triggered `on: pull_request` only. Every workflow that runs on the
        default branch (`build-on-ubuntu`, `publish`, `revalidate-versions`)
        is `ubuntu-latest`.
      - GitHub Actions caches are readable across branches only from the
        default branch, and `gradle/actions/setup-gradle` saves entries only
        from the default branch. With no Windows job on `master`, no shared
        Windows entry is ever written, so every Windows PR job resolves the
        `buildSrc` bootstrap from Central cold. That is precisely the
        2026-08-19 `403` on `kotlin-stdlib`, 69 seconds in.
      - Options weighed: (a) a scheduled Windows run on `master` that seeds the
        cache and doubles as the safety net; (b) `cache-read-only: false` on the
        PR job — same-PR reuse only, and per-PR entries risk LRU-evicting the
        Ubuntu entry from the 10 GB repo budget; (c) `GRADLE_RO_DEP_CACHE`,
        which still needs a seeded cache and therefore depends on (a);
        (d) running Windows CI less often.
      - **Decision.** Change nothing for now. `master` builds exist to publish;
        their non-publishing part is a safety net, and standing up a Windows
        run purely to seed a cache is not worth the spend after a single
        incident. Observe CI instead.
      - **Re-open when** another Central `403`/`429` fails a CI job. Option (a)
        is the first move; the `setup-gradle` read-only default is worth
        confirming from a real run's Gradle job summary at that point.
      - **Re-opened 2026-11-02 on build time, not on a new `403`.** In
        `tool-base`, Windows CI (median ~15 min) is the slowest required
        check, so it sets the time-to-green of every PR. Its runs confirm the
        diagnosis: `cache-read-only: true`, "Gradle User Home cache not
        found", "0 restored, 0 saved"; the first project task starts ~213 s
        in, against ~98 s on Ubuntu with a restored cache.
      - **Done.** `build-on-windows.yml` also runs on `push` to
        `**master`/`**main` — option (a), but on `push` rather than on a
        schedule. A schedule in a distributed template would run daily in
        every consumer, active or not, and would leave the cache stale right
        after a dependency refresh, when the most PRs run. On `push`, the cost
        scales with merges, and the merge that changes the dependencies
        re-seeds the cache.

### Phase 1b — The publish job reads Central through a mirror  (`config`)

**Opened 2026-12-09** on the trigger set under Phase 1: `core-jvm`'s
`Publish` ([run 48407904843], attempt 1) failed in its first Gradle call,
`:publicationState`. Configuring `:buildSrc` resolved `kotlin-stdlib`,
`kotlin-gradle-plugin` and friends 2.4.21 for the `kotlin-dsl` plugin; the
Plugin Portal redirected to `repo.maven.apache.org`, which answered `429`.
The five attempts the step allows (5 + 10 + 20 + 40 s) were spent and Gradle
disabled the repository. Attempt 2, on another runner, passed the step.

Why the earlier measures did not cover it:

- `publishing-reliability` hardened traffic to *our* registries: PUT retries,
  `RemoteFile` reads, the `PublicationState` pre-check. Downloads from Central
  are outside all of it.
- `publishing.yml` runs `setup-gradle` with `cache-disabled: true` on purpose
  (SLSA Build L3: a branch-wide GitHub cache could feed the build), so every
  merge resolves the whole `buildSrc` classpath and the project graph from
  Central cold. This is the one job where Phase 1's cache remedies are ruled
  out by design.
- Retries absorb a short throttle, not a per-egress block, which lasts hours
  and is extended by further requests.

Constraints any fix must respect:

- **No credentials.** `:publicationState` runs before any secret is
  decrypted, and `publish` has no `id-token: write`, so no OIDC / Workload
  Identity Federation token either. The source must be readable anonymously.
- **Same commit as the workflow.** The script may live in `config` and be
  read from the consumer's `config` submodule: `migrate` pins `publish.yml`
  to the very `config` commit it records as the submodule, and the job
  already runs `./config/scripts/decrypt.sh` and the consumer's own build
  scripts, which could declare any repository anyway. Inlining the script in
  the workflow would add no protection.
- **Central stays the fallback.** A mirror lags upstream; a version released
  minutes ago must still resolve.

#### Candidate sources

- **Google's public Central mirror**,
  `https://maven-central.storage-download.googleapis.com/maven2/`. No ops,
  no cost, anonymous. Probed 2026-12-09: serves the three POMs that failed
  above; `kotlin-stdlib` metadata `lastUpdated` 2026-12-02, so it lags by
  days. Served by Google, so Sonatype's per-egress limits do not apply.
- **Artifact Registry *remote* repository** (upstream Maven Central) in
  `spine-event-engine`. Created once by a GCP admin; costs storage and
  internet egress. Ours to control, caches on first fetch. Anonymous reads
  need an `allUsers` reader grant, which lets anyone spend our egress
  through it.
- **Self-hosted Nexus/Artifactory** (Phase 5). A server to run (VM +
  egress); superseded by the remote repository if we need our own.

**Decided 2026-12-09 (Alexander):**

- Google's mirror first: we already trust Google's services elsewhere.
  Artifact Registry's remote repository stays the escalation path.
- Install the script into `$GRADLE_USER_HOME/init.d/` rather than passing
  `--init-script`; revisit if it proves awkward.
- The build workflows adopt it too — any load taken off Central helps.

#### Steps

- [x] Write `scripts/central-mirror.init.gradle.kts`. It:
  - adds the mirror *first* (`addFirst`) to `settings.pluginManagement
    .repositories` in `settingsEvaluated` (keeping the implicit Plugin Portal
    when the build declares none), to `dependencyResolutionManagement
    .repositories` when the build declares any, and to
    `buildscript.repositories` of every project in `beforeProject`; under
    `PREFER_PROJECT` it adds the mirror to a project's `repositories` only
    once the project has repositories of its own — any project repository
    makes Gradle ignore the settings list, so a settings-only project would
    otherwise be left with the mirror alone (found in review of config#856,
    reproduced and fixed with a scratch build);
  - excludes `io.spine*` groups from the mirror, as `standardToSpineSdk()`
    already does for Central;
  - does **not** exclude other plugin markers (the `io.spine` filter goes
    by group, so it covers Spine markers): the Portal redirects a marker of
    a plugin published to Central (`com.osacky.doctor`) to Central, so
    excluding them left a Central request in the first verification run;
  - leaves every repository the build declares in place as the fallback.
    Known limit: the fallback is per module, not per file — Gradle fetches
    a module's files from the repository that served its metadata, so a POM
    on the mirror without its JAR fails resolution (review of config#856).
  - covers settings plugins too: the mirror goes into the plugin
    repositories in `beforeSettings`, with a provisional Portal standing in
    for the implicit one; `settingsEvaluated` removes that Portal when the
    build declares plugin repositories of its own. Verified 2026-12-10 with
    scratch builds (declared, implicit, custom-only plugin repositories) and
    a cold `config` `help` (489 mirror / 22 Portal / 0 Central; foojay
    asked on the mirror first). Raised in review of config#856.
- [x] Verify (2026-12-09, `config` itself, `./gradlew help` with a cold
      `GRADLE_USER_HOME` holding only the script in `init.d/` and an empty
      `-Dmaven.repo.local`, `--debug` to count requests):
  - the script is applied to both `buildSrc` and the root build under
    Gradle 9.9.3;
  - 494 GETs went to the mirror, 24 to the Plugin Portal (Portal-only
    plugins), **0** to `repo.maven.apache.org` (no redirect either);
  - mirror misses (`404`, Portal-only plugin POMs) fell through to the next
    repository, as intended;
  - no local Spine checkout sets a `repositoriesMode`, so all use
    `PREFER_PROJECT`; the script still handles the other modes.
- [ ] Verify on CI: the first `Publish`, Ubuntu and Windows runs after a
      consumer pulls this `config` (Windows exercises the `pwsh` step).
      Not done locally: a full `core-jvm` `publishToMavenLocal` with Central
      blackholed (needs `/etc/hosts`, i.e. `sudo`).
- [x] Wire it into `publishing.yml`, the distributed `build-on-ubuntu.yml`,
      `build-on-windows.yml`, `increment-guard.yml`, `publish-api-docs.yml`,
      and `config`'s own `detekt-code-analysis.yml`: a step after
      `setup-gradle` copies it from `./config/scripts/` (`./scripts/` in
      `config`) into `$GRADLE_USER_HOME/init.d/`. The `-D` retry flags stay
      for the residual Central traffic.
- [ ] Confirm the mirror's sync policy, and that it is a maintained public
      service, from Google's own documentation.
- [x] Document for developers how to shield a local machine during a block:
      pass the script to the build with `--init-script` (the script's KDoc
      says so). Not `~/.gradle/init.d/`: there it would apply to every
      Gradle build on the machine, sending the coordinates of other
      projects' private modules to Google (only `io.spine*` is excluded).
      Corrected 2026-12-10; the first wording suggested `init.d`.
- [ ] Record the Phase 3 tension: `standardToSpineSdk()` deliberately puts
      Central *first*, while Phase 3 proposes it last. The mirror sidesteps
      that question for CI; settle Phase 3 separately.

#### Re-open / escalate when

- a `Publish` run fails on a `404`/`5xx` from the mirror itself, or on a
  version the mirror lacks while Central is blocked → create the Artifact
  Registry remote repository and swap the URL in the init script.

### Phase 2 — Shared offline stub fixture  (`tool-base`)

**On hold (2026-08-21) — upstream fix in flight.** The root cause is now
filed as [gradle/gradle#38915], and [gradle/gradle#38918] — an open
community PR, `Fixes #38915` — replaces `TestInMemoryCacheFactory` with
`DefaultCacheFactory` in `ProjectBuilder` services, so stub projects would
reuse the real dependency cache. If it lands, the fixture rollout below
shrinks to a Gradle wrapper upgrade (`bump-gradle`) across repos, and
`core-jvm-compiler` keeps its local fixture merely as a zero-network
guarantee rather than a necessity.

Hold conditions:

- Keep `core-jvm-compiler`'s local fixture as is; do NOT migrate
  `compiler`/`validation` onto the pattern yet.
- Re-check the PR's state before starting any item below. As of filing it
  is untriaged (no milestone, external contributor), so the timeline is
  uncertain — do not wait indefinitely.
- Resume this phase as planned if the PR is rejected, stalls past a
  quarter, or another `ProjectBuilder`-driven block occurs before a fixed
  Gradle release is adopted here.

- [ ] Promote the `StubResolution` pattern into `plugin-testlib`, so that
      `compiler`, `validation`, and `core-jvm-compiler` share one
      implementation: offline enforcement, the stub-repository property,
      and a reusable `prepareStubRepo`-style task.
- [ ] Document the failure mode in the fixture's KDoc — the
      `TestInMemoryCacheFactory` fact is non-obvious and cost this session
      several hours to isolate.
- [ ] Migrate `core-jvm-compiler` onto the shared fixture and delete its
      local copy.

#### Considered and set aside: migrating `ProjectBuilder` tests to TestKit

Examined 2026-08-20 as an alternative to the stub fixture. TestKit would cure
the re-download pathology — it runs a real build with a real on-disk Gradle
user home, so `TestInMemoryCacheFactory` does not apply — but it does not fit
these specs:

- **CI traffic is not fixed, only moved.** `plugin-testlib` pins the TestKit
  dir to `<repo-root>/.gradle-test-kit` (`RootProject.testKitTempDir()`),
  which `setup-gradle` does not cache. On an ephemeral runner that cache is
  cold every run, so migrated specs would resume per-run full downloads from
  Central — through a different directory. Locally it also duplicates the
  whole graph once per checkout.
- **Assertion power is lost.** The affected specs are white-box: they assert
  on the in-process `Project` model (extensions, task wiring). TestKit is
  black-box across the Tooling API process boundary — task outcomes and
  output only — and each spec pays real-build startup.
- **No guarantee.** TestKit reduces traffic but leaves it unbounded and
  silent; the stub fixture is provably zero-network and fails loudly on
  a gap.

Gradle's docs draw the same line implicitly: `ProjectBuilder` is for
"lightweight, isolated" unit tests, TestKit for behavior "in a real build" —
and say nothing about resolution or caches in `ProjectBuilder` tests,
because in the intended taxonomy such tests never resolve a real graph.
The in-memory-cache behavior is documented nowhere public (searched
2026-08-20); this task's write-up appears to be the only record of it.
Per-test rule going forward: specs asserting on configuration stay on
`ProjectBuilder` + stub fixture; specs needing real build behavior belong
in TestKit anyway.

### Phase 3 — Repository ordering discipline  (`config`, then consumers)

- [ ] In the shared repository helpers (`standardToSpineSdk()`,
      `standardSpineSdkRepositories()`), fix the order as
      `mavenLocal()` → Spine registry → Central, so Central is consulted
      only for what genuinely lives there.
- [ ] Sweep TestKit settings/build templates across repos for
      `pluginManagement` blocks that omit the Spine registry — they resolve
      Spine artifacts through Central's 404 path today, and break outright
      when Central errors.

### Phase 4 — Less configuration-time resolution  (plugin repos)

- [ ] Convert eager `Configuration.getFiles()` calls in plugin production
      code into lazy `Provider`s resolved at execution time. This shrinks
      what tests can trigger, and doubles as configuration-cache
      readiness work.

### Phase 5 — Escalation, only if Phases 1–4 are not enough

- [ ] Stand up a caching repository manager (Nexus/Artifactory) as the
      single Central-facing consumer for the org, injected through an
      init script distributed by `config`. Sonatype names repository
      managers as the sanctioned consolidation point. Held as an
      infrastructure card because it adds operational surface the
      test-design fixes avoid.

### Guardrails

- [ ] Promote the `projectbuilder-in-memory-caches` memory from
      `core-jvm-compiler` into `.agents/shared`, so every repo's agents
      inherit it.
- [ ] Add a short "429 discipline" note to the shared guidelines: check
      `status.maven.org` first; never poll or retry during a block; a
      block is per-egress, so a green build elsewhere does not disprove it.

## Acceptance

1. `./gradlew build` in `core-jvm-compiler`, `compiler`, and `validation`
   completes with the network firewalled off after one warm-up run.
2. A test suite run twice performs **zero** remote requests on the second
   run (verify with `--offline`, or by watching the runner's egress).
3. CI green on a runner whose Gradle cache is cold, without Central
   serving the `buildSrc` bootstrap.
4. A consumer's `Publish` job completes with `repo.maven.apache.org`
   unreachable (Phase 1b).

## Diagnostics — is it us?

```bash
curl -sS -D - -o /dev/null https://repo.maven.apache.org/maven2/\
com/google/auto/service/auto-service-annotations/1.1.1/\
auto-service-annotations-1.1.1.pom | head -3
```

`429`/`403` plus `server: cloudflare` and no `Retry-After` is a
consumption block. Cross-check `status.maven.org` to rule out an actual
incident. Then **stop making requests** from that machine and wait.

## Log

- 2026-08-20 — drafted from the incident during
  [core-jvm-compiler#111]; Phase 2's pattern is already implemented and
  proven there, the rest is untouched.
- 2026-08-20 — Phase 1: traced the CI half of the incident to the Windows
  job never running on the default branch, so no shared Gradle cache entry
  can exist for it. Windows workflow changes **deferred by decision** —
  watch CI and revisit on the next Central-caused CI failure.
- 2026-08-20 — Phase 2: considered migrating the affected `ProjectBuilder`
  specs to TestKit instead of the stub fixture; set aside (see the note under
  Phase 2). Confirmed upstream context: [gradle/gradle#37880] tracks the
  repository-error-aborts-resolution behavior (cause 3), and no public Gradle
  source documents the `ProjectBuilder` in-memory-cache behavior (cause 1).
- 2026-08-21 — filed [gradle/gradle#38915] for cause 1 (the
  `ProjectBuilder` in-memory-cache behavior); [gradle/gradle#38918]
  appeared the same day fixing it via `DefaultCacheFactory`. **Phase 2
  rollout put on hold** pending the PR's fate — see the note under
  Phase 2 for the hold and resume conditions.

- 2026-12-09 — re-opened on a CI failure: `core-jvm`'s `Publish` got `429`
  from Central while configuring `:buildSrc` in a job that runs without a
  cache by design. Drafted Phase 1b (a public Central mirror injected by
  `publishing.yml`); an Artifact Registry remote repository is the fallback.

[faq]: https://central.sonatype.org/faq/429-error/
[run 48407904843]: https://github.com/SpineEventEngine/core-jvm/actions/runs/48407904843
[core-jvm-compiler#111]: https://github.com/SpineEventEngine/core-jvm-compiler/pull/111
[gradle/gradle#37880]: https://github.com/gradle/gradle/issues/37880
[gradle/gradle#38915]: https://github.com/gradle/gradle/issues/38915
[gradle/gradle#38918]: https://github.com/gradle/gradle/pull/38918
