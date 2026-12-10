# Why `core-jvm`'s Publish job got a `429` from Maven Central

The failure: the [`Publish` run 48407904843][run] of `core-jvm`,
job 148675151311, attempt 1, on 2026-12-09. Attempt 2 of the same run got
past this step.

## TL;DR

1. `:publicationState` really does talk only to our own registries,
   Artifact Registry and GitHub Packages. But the task never got to run.
2. The task is **defined in `buildSrc`**. Gradle cannot even find a task
   named `publicationState` until it has built `buildSrc`, and building
   `buildSrc` means downloading its whole toolchain: the `kotlin-dsl`
   plugin, the Kotlin Gradle plugin, Dokka, detekt, Shadow, and the rest.
   That is about 500 HTTP requests.
3. Those downloads come from Maven Central. Some of them go there
   directly. Others first go to the Gradle Plugin Portal, which replies
   with a redirect to `repo.maven.apache.org`.
4. The publish job turns off the Gradle cache on purpose, for SLSA
   Build L3. So **every** publish run makes all ~500 requests from scratch.
5. Since May 2026, Sonatype blocks a whole network address that sends too
   many requests, for hours, and each retry makes the block longer. Our
   retry settings wait 75 seconds in total, so they could not outlast a
   block that lasts hours. They also add requests to it.
6. The earlier reliability work protected the **uploads** to our
   registries. It never addressed the **downloads** from Central that run
   before them.

The rest of this report goes through each point slowly, with the code and
the log lines behind it.

---

## 1. What the step runs

`.github/workflows/publishing.yml` (on `master`), lines 146–155:

```yaml
- name: Check whether the version is already published
  id: state
  run: |
    ./gradlew :publicationState --stacktrace \
      -Dorg.gradle.internal.repository.max.tentatives=5 \
      -Dorg.gradle.internal.repository.initial.backoff=5000
```

The task does only that. In `PublicationState.kt`,
`collect()` takes the repositories that each project **publishes to**:

```kotlin
private fun Project.remoteRepositories(): List<MavenArtifactRepository> =
    extensions.findByType(PublishingExtension::class.java)
        ?.repositories                              // publishing { repositories { … } }
        ?.withType(MavenArtifactRepository::class.java)
        ?.filter { … url.scheme in remoteSchemes }
        .orEmpty()
```

`Inspector` then sends plain HTTP requests (`RemoteFile.exists(url, …)`)
for `maven-metadata.xml`, for each publication file, and for the SBOMs,
at those URLs only. Maven Central is never a publishing destination, so
**the task itself never contacts Central.**

The trouble is everything Gradle has to do **before** the task can run.

## 2. Why `buildSrc` gets compiled

### 2.1 This `buildSrc` is not arbitrary

`core-jvm/buildSrc` is `config/buildSrc`: `migrate` copies it into every
consumer. All our build logic lives there, the publishing logic included:

```
buildSrc/src/main/kotlin/io/spine/gradle/publish/PublicationState.kt   ← the task class
buildSrc/src/main/kotlin/io/spine/gradle/publish/SpinePublishing.kt    ← registers it
```

`SpinePublishing.kt`, line 335:

```kotlin
PublicationState.registerOn(project.rootProject)
```

`registerOn` then creates the task:

```kotlin
val task = root.tasks.register(taskName, PublicationState::class.java) { … }
```

### 2.2 Gradle's order of work

On every `./gradlew <anything>`, Gradle works in this fixed order:

```
1. Initialization   read settings.gradle.kts, find the projects
2. buildSrc         if a buildSrc/ directory exists, build it fully:
                      a. resolve its buildscript classpath (its plugins)
                      b. resolve its compileClasspath (its libraries)
                      c. compile its Kotlin (≈235 files in config's buildSrc)
                      d. put the result on the classpath of every build script
3. Configuration    run the build.gradle.kts files of the root and its subprojects
4. Execution        run the requested tasks
```

Step 2 can't be skipped for `:publicationState`. The root project's
`build.gradle.kts` uses `spinePublishing { … }`, and the `PublicationState`
class lives in `buildSrc`. Until `buildSrc` is built, the task doesn't
exist: Gradle has nothing to run.

This build failed in step **2a**, before a single Kotlin file was compiled.
The log:

```
21:20:25  Starting a Gradle Daemon
21:23:10  FAILURE: Build failed with an exception.
          * What went wrong:
          A problem occurred configuring project ':buildSrc'.
          > Could not resolve all artifacts for configuration 'classpath'.
             > Could not resolve org.jetbrains.kotlin:kotlin-stdlib:2.4.21.
               Required by:
                 buildscript of project ':buildSrc'
                 buildscript of project ':buildSrc'
                   > org.gradle.kotlin.kotlin-dsl:org.gradle.kotlin.kotlin-dsl.gradle.plugin:6.7.13
                   > org.gradle.kotlin:gradle-kotlin-dsl-plugins:6.7.13
```

The configuration named `classpath` is the classpath of `buildSrc`'s own
build script. It holds the plugins listed in `buildSrc/build.gradle.kts`:

```kotlin
plugins {
    java
    groovy
    `kotlin-dsl`      // ← org.gradle.kotlin.kotlin-dsl:6.7.13
}
```

`java` and `groovy` ship inside the Gradle distribution. `kotlin-dsl`
doesn't: it is downloaded, and it brings in the Kotlin Gradle plugin
**2.4.21** with its compiler plugins (`kotlin-sam-with-receiver`,
`kotlin-assignment`, `kotlin-gradle-plugin-api`,
`kotlin-gradle-plugin-annotations`, `kotlin-gradle-plugins-bom`,
`kotlin-stdlib`, …). All of these artifacts are hosted on Maven Central.

### 2.3 How many requests

If step 2a had succeeded, step 2b would have resolved
`buildSrc/build.gradle.kts`:

```kotlin
dependencies {
    api("com.github.jk1:gradle-license-report:…")
    api(platform("org.jetbrains.kotlin:kotlin-bom:…"))
    dependOnAuthCommon()                       // artifactregistry-auth-common
    listOf(
        "com.fasterxml.jackson.core:jackson-databind:…",
        "com.google.guava:guava:…",
        "com.google.protobuf:protobuf-gradle-plugin:…",
        "com.gradleup.shadow:shadow-gradle-plugin:…",
        "io.gitlab.arturbosch.detekt:detekt-gradle-plugin:…",
        "org.jetbrains.dokka:dokka-gradle-plugin:…",
        "org.jetbrains.kotlin:kotlin-gradle-plugin:…",
        "org.jetbrains.kotlinx:kover-gradle-plugin:…",
        "org.spdx:spdx-gradle-plugin:…",
        … // 17 coordinates in all
    ).forEach { implementation(it) }
}
```

Each coordinate pulls in its own dependencies. One POM per module, plus
parent POMs, BOMs, Gradle module files and the JARs, adds up to hundreds
of files.

Measured on 2026-12-09 with a cold Gradle home and an empty `~/.m2`,
running `./gradlew help` in `config`, which builds the same `buildSrc`:

| Destination                                 | Requests |
|---------------------------------------------|---------:|
| Maven Central (or the mirror, with the fix) |    ≈ 490 |
| Gradle Plugin Portal                        |     ≈ 25 |

So **about 500 requests reach Maven Central before `:publicationState`
sends its first request to Artifact Registry.**

## 3. "But the log says `plugins.gradle.org`"

Look closely at one cause from the log:

```
> Repository Gradle Central Plugin Repository is disabled due to earlier error below:
   > Could not resolve org.jetbrains.kotlin:kotlin-gradle-plugin-annotations:2.4.21.
      > Could not get resource 'https://plugins.gradle.org/m2/org/jetbrains/kotlin/
                                kotlin-gradle-plugin-annotations/2.4.21/….pom'.
         > Could not GET 'https://repo.maven.apache.org/maven2/org/jetbrains/kotlin/
                          kotlin-gradle-plugin-annotations/2.4.21/….pom'.
            > Received status code 429 from server: Too Many Requests
```

Gradle asked the Plugin Portal first, because `buildSrc/settings.gradle.kts`
puts it first:

```kotlin
pluginManagement {
    repositories {
        gradlePluginPortal()   // ← asked first
        mavenLocal()
        mavenCentral()
    }
}
```

The Portal stores only Gradle plugins. For a regular library such as
`kotlin-gradle-plugin-annotations`, `plugins.gradle.org/m2` doesn't serve
the file itself. It replies with an **HTTP redirect to
`repo.maven.apache.org`**. Gradle follows the redirect, and Central
answers `429`.

So "we use the Plugin Portal" doesn't mean "we don't use Central": the
Portal sends most of a plugin's dependencies straight on to Central. All 9
`429`s in the log are on `https://repo.maven.apache.org`.

## 4. Why we get blocked when we "only" make 500 requests

**We didn't, at least not by volume alone.** In May 2026 Sonatype changed
how it limits consumption (see the [Sonatype FAQ on `429`][faq]):

- Traffic is counted **per organisation, network or egress address**,
  not per project or per account.
- When the limit is exceeded, **every** request from that address fails,
  even for files that are cached at the CDN edge.
- **Repeated requests extend the block**, up to 24 hours.
- Sonatype names "ephemeral environments that bypass dependency caches"
  as the traffic pattern that triggers blocks.

A GitHub-hosted runner is exactly that kind of environment: a fresh VM
with an empty Gradle home, in a cloud network whose outgoing addresses
are not ours alone. Every other CI job going out through the same address
counts against the same limit. Our cold download of 500 requests per
publish run adds to that, and each publish run repeats it. Whether our
share or someone else's tipped the address over the limit, we can't know.
What we do know is that the block applies to the address. This is the
same thing we saw on 2026-08-19, when `Build on Windows` got a `403` on
`kotlin-stdlib` 69 seconds into the run, and a re-run on another runner
passed.

That is also why **attempt 2 got past the check**: it got another runner, or the same
address after its block had lifted. The failure depends on which runner
a run gets, so it comes and goes.

## 5. Why a single `429` fails the whole build

The plugins of `buildSrc` are resolved from the `pluginManagement`
repositories, in this order:

```kotlin
pluginManagement {
    repositories {
        gradlePluginPortal()   // 1. asked first; it redirected to Central, which answered 429
        mavenLocal()           // 2. ~/.m2, empty on a fresh runner
        mavenCentral()         // 3. repo.maven.apache.org
    }
}
```

You might expect Gradle to fall back to repositories 2 and 3 after the
Portal fails. It doesn't, by design:

- A **miss** (`404`) moves Gradle on to the next repository.
- An **error** (`429`, `403`, `5xx`, timeout) is retried. Once the retries
  are spent, Gradle **disables the repository** for the rest of the build
  (`Repository Gradle Central Plugin Repository is disabled due to earlier
  error`) and **fails** the resolution right there. It won't silently take
  the module from somewhere else, because then the build's result would
  depend on which server happened to answer.

So the build never got past repository 1. A fallback wouldn't have
helped anyway. On CI, `mavenLocal()` is empty and could only miss. The
only repository that could have served the file, `mavenCentral()`, is the
same `repo.maven.apache.org` whose answer the Portal had relayed, under
the same block.

## 6. Why the earlier safeguards didn't work

### 6.1 The retries are too short for a block, and they make it worse

The flags in the step:

```
-Dorg.gradle.internal.repository.max.tentatives=5      # default 3
-Dorg.gradle.internal.repository.initial.backoff=5000  # default 1000 ms
```

`ErrorHandlingModuleComponentRepository` reads them. They give five
attempts per request, with waits that double:

```
attempt 1 → 429, wait  5 s
attempt 2 → 429, wait 10 s
attempt 3 → 429, wait 20 s
attempt 4 → 429, wait 40 s
attempt 5 → 429 → give up, disable the repository
             total wait: 75 s
```

That is enough to ride out a **brief** throttle: a few seconds of
overload at the CDN. It can't outlast a **block on the address**, which
lasts hours. And since each attempt is a new request from the blocked
address, the retries are just the "repeated requests" that the FAQ says
**extend** the block.

The timing matches. The daemon started at 21:20:25 and the build failed
at 21:23:10, 2 min 45 s later. That is roughly the 75 s budget spent on
the requests that run one after another, plus the setup.

The comment above the step says so: *"Spent attempts fail the build; the
report step below then says to re-run the workflow."* In other words, the
retries were never meant to beat a block. Their only answer to one was
"re-run later".

### 6.2 The cache is disabled on purpose, so every run starts cold

```yaml
# No cache, see the top of the file. The cost is a cold dependency
# download once per merge to `master`.
- uses: gradle/actions/setup-gradle@v6
  with:
    cache-disabled: true
```

The header of the workflow explains why. A GitHub cache is shared by
every workflow on the branch, and the Gradle home holds task outputs. A
consumer-owned workflow could therefore plant a cache entry that this
build would then use. For SLSA Build L3, the publish job must not trust
that cache.

The price is written in that same comment: a cold download on every
merge to `master`. When the job was designed, that cost build time. Under
the new Sonatype rules it also costs reliability: **the publish job makes
the exact traffic pattern Sonatype penalises, every time it runs.**

The build workflows (`build-on-ubuntu.yml`, `build-on-windows.yml`) do
use the cache. That is why they hit this less often, though still
sometimes: on cache misses, on new dependency versions, and on Windows
before 2026-11-02, when its job got a cache.

### 6.3 The publishing-reliability work covered uploads, not downloads

The earlier work on the reliability of `Publish` fixed real
failures on the **upload** side:

```
-Dorg.gradle.internal.network.retry.max.attempts=5      # PUT retries
-Dorg.gradle.internal.network.retry.initial.backOff=5000
-Dorg.gradle.internal.publish.checksums.insecure=true
concurrency: group: maven-publishing-${{ github.repository }}
```

It also added the `:publicationState` check itself, so that a duplicate
or repeated run ends green instead of hitting a `400` on an overwrite.

All of it concerns how **our** registries (Artifact Registry, GitHub
Packages) respond to **PUT** requests. `NetworkOperationBackOffAndRetry`
wraps uploads only. Downloads of `buildSrc`'s dependencies from Central
get only the `repository.*` pair from 6.1, and 6.1 shows what it can and
cannot do.

### 6.4 Nothing put anything between the runner and Central

Before PR #856, the dependencies of `buildSrc` had a single source: the
Plugin Portal's redirect, or `mavenCentral()` directly. Both lead to
`repo.maven.apache.org`. With no mirror and no cache in between, when
Central refused the runner's address, the job had nowhere else to get
the files.

## 7. What PR #856 changes

SpineEventEngine/config#856 adds `config/scripts/central-mirror.init.gradle.kts`.
Every CI workflow copies it into `$GRADLE_USER_HOME/init.d/` on the
runner before the first Gradle command:

```yaml
- name: Read Maven Central through a mirror
  run: |
    init_d="${GRADLE_USER_HOME:-$HOME/.gradle}/init.d"
    mkdir -p "$init_d"
    cp ./config/scripts/central-mirror.init.gradle.kts "$init_d/"
```

Gradle applies every script in `init.d` to **every** build in the tree,
`buildSrc` included, before any settings file runs. The script puts
Google's public mirror of Central at the front of each repository list:

```kotlin
val mirrorUrl = "https://maven-central.storage-download.googleapis.com/maven2/"

fun RepositoryHandler.prependMirror() {
    …
    val mirror = maven {
        name = mirrorName
        setUrl(mirrorUrl)
        content { excludeGroupByRegex("io\\.spine.*") }  // our artifacts are not on Central
    }
    remove(mirror)
    addFirst(mirror)
}

beforeSettings {
    pluginManagement.repositories.prependMirror()           // → settings and buildSrc plugins
    pluginManagement.repositories.gradlePluginPortal { … }  // stands in for the implicit Portal
}
settingsEvaluated {
    …                                    // drop that Portal if the build declares its own
}
beforeProject {
    buildscript.repositories.prependMirror()
    …                                                       // + project repositories
}
```

Now `kotlin-gradle-plugin-annotations:2.4.21` is found on the **first**
repository, the mirror, so Gradle never asks the Portal and never follows
the redirect to Central. The mirror is not subject to Sonatype's limits.

Measured in the same cold `./gradlew help` run on `config`: **0 requests
to `repo.maven.apache.org`**, ≈ 490 to the mirror, ≈ 22 to the Portal
(plugins the mirror doesn't carry). The `foojay` resolver, a plugin of
`buildSrc/settings.gradle.kts`, is looked up on the mirror first as well.

This doesn't touch the SLSA reasoning behind `cache-disabled: true`. The
script is a file from the pinned `config` commit, not something restored
from a cache that others can write to. The retry flags stay in place for
brief network trouble, which is the case they actually cover.

### On a developer machine: `--init-script`, not `init.d`

`init.d` suits a runner because a runner is a throwaway VM that runs one
build, ours. On a developer machine, `~/.gradle/init.d/` would apply the
script to **every** Gradle build on the machine, other projects included,
until someone deletes the file. That would cause these problems:

- **Private coordinates leak to Google.** Only `io.spine*` groups are kept
  from the mirror. Gradle asks repositories in order until one has the
  module, so a build that depends on, say, `com.acme.internal:billing`
  from a corporate repository would ask the mirror for it first. The
  answer is a `404`, but the group and artifact names have still been
  sent to a third party.
- **Other projects' supply changes unasked.** A project that deliberately
  reads only from its own repository manager would start taking Central's
  artifacts from Google.
- **It gets forgotten.** It would keep working long after the block that
  prompted it has ended.

So while Central blocks a machine, pass the script to a single build:

```bash
./gradlew build --init-script config/scripts/central-mirror.init.gradle.kts
```

A script passed with `--init-script` reaches the same builds as one in
`init.d`, `buildSrc` included, but only for that one command. A run of
`./gradlew help --init-script …` in `config` logged the mirror added to
both `config` and `buildSrc`. The script's KDoc gives the same advice.

### What it doesn't cover yet

- The fallback to the declared repositories works per module, not per
  file. Gradle downloads a module's files from the repository that served
  its metadata, so a module whose POM the mirror has but whose JAR it
  lacks fails to resolve, even if Central has the JAR. Such a gap should
  be rare and brief; a re-run gets past it once the mirror has the file.
- It needs to be confirmed on CI: the first Publish, Ubuntu and Windows
  runs after the merge should show no `repo.maven.apache.org` requests.

[run]: https://github.com/SpineEventEngine/core-jvm/actions/runs/48407904843/job/148675151311
[faq]: https://central.sonatype.org/faq/429-error/
