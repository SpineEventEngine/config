/*
 * Copyright 2026 CodeMatters, Lda.
 *
 * Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file
 * except in compliance with the License. You may obtain a copy of the License at
 *
 * https://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software distributed under
 * the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND,
 * either express or implied. See the License for the specific language governing permissions
 * and limitations under the License.
 */

import org.gradle.api.artifacts.dsl.RepositoryHandler
import org.gradle.api.initialization.resolve.RepositoriesMode
import org.gradle.api.logging.Logging

/**
 * Puts Google's public mirror of Maven Central ahead of every repository a build
 * declares, so that CI reads Central's artifacts from the mirror.
 *
 * Maven Central blocks the network addresses that send it the most requests,
 * GitHub's hosted runners among them, for hours at a time. Retrying makes a block
 * longer. The mirror is served by Google and is not subject to those limits.
 * It lags Central by days, so the repositories the build declares stay in place
 * after it: an artifact the mirror lacks resolves from Central as before.
 *
 * The CI workflows copy this script into `$GRADLE_USER_HOME/init.d/`, where Gradle
 * applies it to every build of the tree, `buildSrc` included. A runner exists for
 * that one build, so nothing else is affected.
 *
 * On a developer machine, pass it to a single build instead, e.g. while Central
 * blocks the machine:
 *
 * ```bash
 * ./gradlew build --init-script config/scripts/central-mirror.init.gradle.kts
 * ```
 *
 * Do not put it into `~/.gradle/init.d/` there. It would then apply to every Gradle
 * build on the machine, including those of other projects. Only `io.spine` modules
 * are kept from the mirror, so the build of another project would send Google the
 * coordinates of its private modules, and read Central's artifacts from the mirror
 * without having asked for it.
 */
val mirrorName = "GoogleMavenCentralMirror"

val mirrorUrl = "https://maven-central.storage-download.googleapis.com/maven2/"

val mirrorLogger = Logging.getLogger("central-mirror")

/**
 * Whether the build lets projects declare repositories.
 *
 * Under `FAIL_ON_PROJECT_REPOS` a project repository fails the build; under
 * `PREFER_SETTINGS` it is ignored with a warning. In both cases the mirror goes
 * to the settings repositories only.
 */
var projectRepositoriesAllowed = true

/**
 * Adds the mirror as the first repository, unless it is already there.
 *
 * The mirror is not asked for Spine modules, which only the Spine repositories
 * serve, so a request answered by `404` is saved for each.
 *
 * Plugin markers are not excluded, although most of them live on the Gradle
 * Plugin Portal only. The Portal answers for a plugin published to Central,
 * such as `com.osacky.doctor`, with a redirect to Central, which a block then
 * fails. The mirror serves such a marker instead, at the cost of a `404` for
 * each marker that only the Portal hosts.
 */
fun RepositoryHandler.prependMirror() {
    if (findByName(mirrorName) != null) {
        return
    }
    val mirror = maven {
        name = mirrorName
        setUrl(mirrorUrl)
        content {
            excludeGroupByRegex("io\\.spine.*")
        }
    }
    remove(mirror)
    addFirst(mirror)
}

settingsEvaluated {
    val plugins = pluginManagement.repositories
    if (plugins.isEmpty()) {
        // An empty list stands for the Gradle Plugin Portal. Adding the mirror
        // alone would drop it, so it is declared explicitly.
        plugins.gradlePluginPortal()
    }
    plugins.prependMirror()

    val resolution = dependencyResolutionManagement
    if (resolution.repositories.isNotEmpty()) {
        resolution.repositories.prependMirror()
    }
    projectRepositoriesAllowed =
        resolution.repositoriesMode.get() == RepositoriesMode.PREFER_PROJECT
    mirrorLogger.info(
        "Maven Central mirror `$mirrorUrl` added to the build `${rootProject.name}`."
    )
}

beforeProject {
    buildscript.repositories.prependMirror()
    if (projectRepositoriesAllowed) {
        prependMirrorOnceProjectDeclaresRepositories()
    }
}

/**
 * Adds the mirror to the project repositories, but only once the project has
 * repositories of its own.
 *
 * A project that declares any repository makes Gradle ignore the settings
 * repositories for it. Adding the mirror to a project that declares none would
 * leave the mirror as its only repository, cutting it off from the fallbacks and
 * the Spine repositories in the settings list, which has the mirror already.
 *
 * Repositories an `allprojects` block of a parent added are there by now; the
 * project's own build script adds its repositories later, so the first of those
 * brings the mirror in.
 */
fun Project.prependMirrorOnceProjectDeclaresRepositories() {
    if (repositories.isNotEmpty()) {
        repositories.prependMirror()
        return
    }
    repositories.whenObjectAdded {
        if (name != mirrorName) {
            repositories.prependMirror()
        }
    }
}
