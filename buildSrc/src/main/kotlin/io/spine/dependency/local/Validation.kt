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

package io.spine.dependency.local

/**
 * Dependencies on Spine Validation SDK.
 *
 * The SDK is developed in two repositories, which are versioned independently:
 *
 *  * [`validation-runtime`](https://github.com/SpineEventEngine/validation-runtime/) —
 *    the library used by the generated code. See [runtimeVersion].
 *
 *  * [`validation-compiler`](https://github.com/SpineEventEngine/validation-compiler/) —
 *    the Validation compiler, which generates the validation code. See [compilerVersion].
 */
@Suppress(
    "ConstPropertyName" /* We use a custom convention for artifact properties. */,
    "unused" /* Some subprojects do not use all Validation artifacts. */,
)
object Validation {
    /**
     * The version of the Validation [runtime] library.
     */
    const val runtimeVersion = "2.0.0-M2-SNAPSHOT.001"

    /**
     * The version of the Validation compiler artifacts.
     *
     * These are the artifacts of the [group] declared by this object.
     * The runtime library has its own version, [runtimeVersion].
     */
    const val compilerVersion = "2.0.0-M1"

    /**
     * The version of the Validation compiler artifacts.
     *
     * @deprecated Use [compilerVersion] instead.
     */
    @Deprecated("Use `compilerVersion` instead.", ReplaceWith("compilerVersion"))
    const val version = compilerVersion

    const val group = Spine.toolsGroup
    private const val prefix = "validation"

    const val gradlePluginModule = "$group:$prefix-gradle-plugin"
    const val gradlePluginLib = "$gradlePluginModule:$compilerVersion"

    /**
     * The Maven module of the Validation runtime library.
     *
     * Before version `2.0.0-M2-SNAPSHOT.001`, the library was published
     * as [jvmRuntimeModule].
     */
    const val runtimeModule = "${Spine.group}:spine-$prefix-runtime"

    /**
     * The former Maven module of the Validation runtime library.
     *
     * The last version published under this name is `2.0.0-M1`.
     *
     * Gradle does not know that [runtimeModule] replaces this module. If a dependency
     * brings this module transitively, both can get on the same classpath with the same
     * classes. Use this constant to substitute the module with [runtime], or to exclude it.
     */
    const val jvmRuntimeModule = "${Spine.group}:spine-$prefix-jvm-runtime"

    /**
     * Obtains the coordinates of the Validation runtime library of the given version.
     *
     * The version is the one of the runtime library, not of the Validation compiler.
     * It must be `2.0.0-M2-SNAPSHOT.001` or newer because [runtimeModule] has no
     * earlier versions.
     */
    fun runtime(version: String) = "$runtimeModule:$version"

    /**
     * The Validation runtime library of the [runtimeVersion].
     */
    val runtime = runtime(runtimeVersion)

    @Deprecated("Use `runtime` instead.", ReplaceWith("runtime"))
    const val oldRuntime = "io.spine.validation:spine-validation-java-runtime:2.0.0-SNAPSHOT.354"

    const val javaModule = "$group:$prefix-java"
    const val java = "$javaModule:$compilerVersion"
    const val javaBundleModule = "$group:$prefix-java-bundle"

    /** Obtains the artifact for the `java-bundle` artifact of the given version. */
    fun javaBundle(version: String) = "$javaBundleModule:$version"

    val javaBundle = javaBundle(compilerVersion)

    const val context = "$group:$prefix-context:$compilerVersion"
}
