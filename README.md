In Spine, dependencies and CI configurations are shared among the subprojects. 

The code of this repository should be added to a target project as a Git submodule.

## Adding a submodule to your project

To add a submodule:
```bash
git submodule add https://github.com/SpineEventEngine/config config
``` 
This will only add a submodule with the reference to the repository.

To get the actual code for the `config` submodule, run the following command:
```bash
git submodule update --init --recursive
```

## Updating the project with a new configuration

Run the following command from the root of your project:
```bash
./config/pull
```

`pull` updates `config` to the tip of `origin/master`, then floats the
**config-managed** submodules — the shared [`agents`][agents-repo] submodule and
any shared submodule added later (those declaring a tracked `branch` in
`.gitmodules`) — to their branch tip, leaving each *on* the branch rather than in
a detached `HEAD`. Submodules your repository owns (a Hugo theme, a vendored
library) declare no tracked branch and are left untouched. It then copies the
shared files into your project.

> **Use `./config/pull`, not `git submodule update --recursive`.** A bare
> `git submodule update` restores the commit each submodule is *pinned* to in
> your superproject and will roll the shared submodules **backward**; only
> `pull` (or `git submodule update --remote`) advances them to the latest
> `master`.

The following files will be copied:

 * `.idea` — shared IntelliJ IDEA settings.
 * `.codecov.yml`
 * `.gitattributes` and `.gitignore` (created on first run if absent; `.gitignore` is overwritten on update).
 * `.github` — created on first run if absent. GitHub workflows from `.github-workflows/` are then merged into `.github/workflows/` on every update.
 * `buildSrc` — common build-time code, in Kotlin. `module.gradle.kts` in the consuming repo is preserved.
   So are the versions of Spine's own artifacts pinned in `io/spine/dependency/local/*.kt` when
   they are newer than `config`'s. A milestone such as `2.0.0-M2` counts as newer than every
   `2.0.0-SNAPSHOT.N`, and `2.0.0-M2-SNAPSHOT.001` as newer than `2.0.0-M1` but older than
   `2.0.0-M2`. Everything else in those files comes from `config`. `pull` prints a line for
   each pin it keeps, and a warning for each value that reads as no version, which it keeps
   too. See [`merge-local-pins.sh`](./scripts/merge-local-pins.sh).
 * `gradle/`, `gradlew`, `gradlew.bat` — the Gradle Wrapper.
 * `gradle.properties` — overwritten on update.
 * `CONTRIBUTING.md`, `CODE_OF_CONDUCT.md`.

### AI agent configuration

The `pull` script also wires up AI-agent configuration:

 * `AGENTS.md` and `CLAUDE.md` — copied entry points that direct any agent to
   `.agents/guidelines/_TOC.md`.
 * `.agents/memory/README.md` — the team-memory protocol (layout, file format, and when
   to commit a memory), replaced on every pull. The memories themselves are not.
 * Shared **skills, scripts, and guidelines are _not_ copied.** They live in the
   [`SpineEventEngine/agents`][agents-repo] repository, mounted as a floating Git submodule
   at `.agents/shared` (tracking `master`) and exposed through symlinks: `.agents/skills`,
   `.agents/scripts`, `.agents/guidelines`, `.claude/commands`, and `.claude/agents` — plus
   `.claude/skills` and `.junie/skills`, which alias `.agents/skills`. `pull`
   runs the idempotent [`adopt-shared-agents`](./adopt-shared-agents) script, which sets up
   the submodule on the first run and floats it to the latest `agents@master` (checked out
   *on* `master`, not a detached `HEAD`) on every subsequent run — so shared skills update
   everywhere with **no file churn** in consumer pull requests.
 * `.claude/settings.json` — the shared, committed permission allowlist distributed by
   `config` (Hugo-only repos receive a Hugo-tuned variant). `.claude/settings.local.json`
   is **not** distributed: it is Claude Code's gitignored, per-developer personal-override
   layer, so `pull` never creates, overwrites, or deletes it.
 * `.junie/guidelines.md` — JetBrains Junie guidelines.

Per-repo content is never overwritten: `docs/project.md` (linked from `.agents/project.md`),
`.agents/tasks/`, and the memories under `.agents/memory/` — `MEMORY.md` and the memory files.

The single source of truth for each workflow is its `SKILL.md` in the
[`agents`][agents-repo] repository; the Claude slash commands
and subagents are thin wrappers that point Claude Code at those files.
 
## Checking updated configuration

When changing the configuration (e.g. a version of a dependency, or adding a build script plugin),
it may be worth testing that the change does not break dependant projects. `ConfigTester` allows
 automating this process. This tool serves to probe the Spine repositories for compatibility with
the local changes in the `config` repository. The usage looks like this:

```kotlin
import java.nio.file.Path

// A reference to `config` to use along with the `ConfigTester`.
// Both paths are resolved against the project directory: a relative path would be
// resolved against the working directory of the Gradle daemon instead.
val config: Path = layout.projectDirectory.asFile.toPath()

// A temp folder to use to check out the sources of other repositories with the `ConfigTester`.
val tempFolder = layout.projectDirectory.dir("tmp").asFile

// Creates a Gradle task which checks out and builds the selected Spine repositories
// with the local version of `config` and `config/buildSrc`.
ConfigTester(config = config, tasks = tasks, tempFolder = tempFolder)
    .addRepo(SpineRepos.baseTypes)  // Builds `base-types` at `master`.
    .addRepo(SpineRepos.base)       // Builds `base` at `master`.
    .addRepo(SpineRepos.coreJvm)    // Builds `core-jvm` at `master`.

    // This is how one builds a specific branch of some repository:
    // .addRepo(SpineRepos.coreJvm, Branch("grpc-concurrency-fixes"))

    // Register the produced task under the selected name to invoke manually upon need.
    .registerUnder("buildDependants")
```

The [`build.gradle.kts`](./build.gradle.kts) is already tuned to test changes
against these projects: 
 * [`base`][base],
 * [`base-types`][base-types], and
 * [`core-jvm`][core-jvm].

This takes slightly over half an hour, depending on the local configuration.
If you need to change the list of repositories, please update `addRepo()` calls to `ConfigTester`.

The command to start the build process is:
```bash
./gradlew clean buildDependants 
```

## `.github-workflows` directory

This directory contains GitHub Workflow scripts that do not apply to the `config` repository, and
as such cannot be placed under `.github/workflows`: each carries its own trigger, and from there
it would run here.

These scripts are copied by the `pull` script when `config` is applied to a new repository.

One of them goes to a different set of repositories:
[`gradle-wrapper-validation.yml`](.github-workflows/gradle-wrapper-validation.yml) is copied only
into Hugo-only repositories that carry a Gradle Wrapper, and `migrate` removes it from every
other repository. A JVM repository runs Gradle through `gradle/actions/setup-gradle`, which
validates the wrapper itself. A Hugo-only repository keeps its wrapper only to run Hugo through
Gradle tasks, and no `setup-gradle` step there checks that the wrapper is genuine.

`config` also *hosts* one workflow it never copies: the reusable
[`publishing.yml`](.github/workflows/publishing.yml). Its only trigger is `workflow_call`, so it
runs for a consumer, inside that consumer's run, when the distributed `publish.yml` calls it by
commit. It therefore lives under `.github/workflows`, where GitHub resolves reusable workflows,
and `migrate` keeps it out of consumers through its `CONFIG_ONLY_WORKFLOWS` list. Keeping the
publication steps in `config` is what makes `config` the signer of every consumer's artifact
attestation; the comments in `publishing.yml` explain the mechanism.

The API documentation is published apart from the artifacts, by the distributed
[`publish-api-docs.yml`](.github-workflows/publish-api-docs.yml). It is a workflow of its own,
not a caller of one hosted here, since nothing it publishes is attested.

### Skipping the coverage upload in a single repository

The distributed [`build-on-ubuntu.yml`](.github-workflows/build-on-ubuntu.yml) uploads a coverage
report to Codecov. A repository that does not measure coverage, such as one that holds only
annotation types, opts out by setting the GitHub Actions repository variable `SKIP_COVERAGE`
to `true`:

```bash
gh variable set SKIP_COVERAGE --body true --repo SpineEventEngine/<repository>
```

The build and the tests still run; only the upload is skipped. While the variable is not set,
or has any other value, the report is uploaded as usual.

### Replacing a distributed workflow in a single repository

Occasionally a repository needs a CI workflow that diverges from the uniform one
distributed here — for example, [`gcloud-java`][gcloud-java] decrypts a
service-account key on Ubuntu and skips the Datastore-emulator suites on the
Windows runner. Keep the repo-specific variant under a **distinct name** (e.g.
`build-on-ubuntu-gcloud.yml`) and add a directive comment naming the distributed
file it stands in for:

```yaml
# config:replaces build-on-ubuntu.yml
name: Ubuntu CI with Google Cloud SDK
```

`migrate` reads these `config:replaces` directives and will not copy the named
generic workflow into that repository, so only the repo-specific variant runs.
The directive is an ordinary YAML comment, so GitHub Actions ignores it.

`migrate` never deletes a generic workflow just because a variant replaced
it: when you first introduce a variant, delete the generic file
(e.g. `build-on-ubuntu.yml`) by hand once. From then on, `./config/pull`
leaves the variant in place and does not re-add the generic.

### Retiring a distributed workflow

Dropping a workflow from this repository is not enough to stop it in the
consumers — `migrate` overlays files and never deletes them, so every
repository that received the workflow earlier keeps running it. Retiring one
therefore takes two steps: delete it here, and add an explicit removal to
`migrate` (see the block near the end of that script that removes
`gradle-wrapper-validation.yml` from JVM repositories for the pattern). The
removal uses `git rm`, so the deletion is staged into the pull's own commit.

If the retired workflow was a **required status check** in a repository's
branch protection, drop it there as well. Otherwise GitHub keeps waiting for
a status that no workflow will ever report again, and every pull request in
that repository blocks on it.

## Verifying published artifacts

Every `Publish` run attests the files it publishes: the `attest` job of the reusable
`publishing.yml` above signs SLSA build provenance for each of them. If that job fails, the files
stay published without provenance until it is re-run; the comments in `publishing.yml` describe
the recovery. A run that finds its commit's version already published, such as a duplicate run
of one push, uploads and attests nothing: the provenance belongs to the run that uploaded the
files. How consumers check the provenance of a file is described on spine.io, in
[Verifying artifacts][verifying-artifacts].

## Further reading

  * [GitHub: Working with submodules][working-with-submodules]
  * [Pro Git: Git Tools - Git Submodules][submodule-tools]
  
[agents-repo]: https://github.com/SpineEventEngine/agents
[gcloud-java]: https://github.com/SpineEventEngine/gcloud-java
[base]: https://github.com/SpineEventEngine/base
[base-types]: https://github.com/SpineEventEngine/base-types
[core-jvm]: https://github.com/SpineEventEngine/core-jvm
[verifying-artifacts]: https://spine.io/docs/security/verifying-artifacts/
[working-with-submodules]: https://blog.github.com/2016-02-01-working-with-submodules
[submodule-tools]: https://git-scm.com/book/en/v2/Git-Tools-Submodules 
