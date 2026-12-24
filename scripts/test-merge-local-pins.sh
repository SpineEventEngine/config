#!/usr/bin/env bash

# Copyright 2026 CodeMatters, Lda.
#
# Licensed under the Apache License, Version 2.0 (the "License"); you may not use this file
# except in compliance with the License. You may obtain a copy of the License at
#
# https://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software distributed under
# the License is distributed on an "AS IS" BASIS, WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND,
# either express or implied. See the License for the specific language governing permissions
# and limitations under the License.

set -eo pipefail

# Regression checks for `scripts/merge-local-pins.sh`, which keeps a consumer's newer pins
# in `buildSrc/src/main/kotlin/io/spine/dependency/local/` when `migrate` copies `config`'s
# `buildSrc` over the consumer's.
#
# The script runs on pairs of fixture files: the consumer's file as it was before
# `migrate` copied `buildSrc`, and `config`'s file as that copy left it. The checks cover
# a newer pin in the consumer and in `config`; snapshot numbers that compare as numbers;
# milestones, release candidates, and releases; a milestone against a snapshot of its
# release, both ways; values that read as no version; a pin only `config` has; nested
# objects; modifiers; comments and raw strings; CRLF line endings; build metadata;
# strings that are not versions; `config`'s structural changes; a second run; every pin of `config`'s own
# `local/` files; and the arguments. Then the real `migrate` runs against a fake `config`
# and must keep the consumer's pins and stage `config`'s other changes. That run follows
# `scripts/test-migrate-ide-files.sh`: read its header for why `adopt-shared-agents` is
# stubbed and why `cp: No such file or directory` noise in the captured log is expected.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_dir="$(cd "$script_dir/.." && pwd)"
merge="$config_dir/scripts/merge-local-pins.sh"

fail=0
pass() { echo "PASS: $1"; }
f-ail() { echo "FAIL: $1" >&2; fail=1; }

for required in migrate scripts/merge-local-pins.sh scripts/remove-retired-buildsrc.sh \
                scripts/update-gitignore.sh scripts/migrate-publish-api-docs.sh .gitignore; do
  [ -f "$config_dir/$required" ] \
    || { echo "FAIL: cannot find '$required' under $config_dir" >&2; exit 1; }
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

consumer="$work/consumer"
target="$work/target"
mkdir -p "$consumer" "$target"

# Writes standard input to the file `$2` of the directory `$1`.
put() {
  mkdir -p "$1"
  cat > "$1/$2"
}

# Writes an object `$2` with the `val` lines that follow to the file `$2.kt` of `$1`.
object_file() {
  local dir="$1" name="$2"
  shift 2
  { printf 'package io.spine.dependency.local\n\nobject %s {\n' "$name"
    printf '    %s\n' "$@"
    printf '}\n'
  } | put "$dir" "$name.kt"
}

# Each case is one object: the consumer's pin, then `config`'s.
pair() {
  object_file "$consumer" "$1" "const val version = \"$2\""
  object_file "$target" "$1" "const val version = \"$3\""
}

pair ConsumerNewer   "2.0.0-SNAPSHOT.479"  "2.0.0-SNAPSHOT.477"
pair ConfigNewer     "2.0.0-SNAPSHOT.470"  "2.0.0-SNAPSHOT.480"
pair Same            "2.0.0-SNAPSHOT.480"  "2.0.0-SNAPSHOT.480"
pair ConsumerNumeric "2.0.0-SNAPSHOT.1000" "2.0.0-SNAPSHOT.999"
pair ConfigNumeric   "2.0.0-SNAPSHOT.999"  "2.0.0-SNAPSHOT.1000"
pair Milestone       "2.0.0-M1"            "2.0.0-SNAPSHOT.477"
pair MilestoneInConfig "2.0.0-SNAPSHOT.479" "2.0.0-M1"
pair CandidateOverSnapshot "2.0.0-RC1"     "2.0.0-SNAPSHOT.900"
pair ProtoTap        "2.0.0-M1"            "0.17.5"
pair OlderRelease    "1.9.0"               "2.0.0-SNAPSHOT.10"
pair CandidateInConfig "2.0.0-M1"          "2.0.0-RC1"
pair CandidateInConsumer "2.0.0-RC1"       "2.0.0-M2"
pair MilestoneNumber "2.0.0-M10"           "2.0.0-M9"
pair ReleaseInConfig "2.0.0-RC1"           "2.0.0"
pair ReleaseInConsumer "2.0.0"             "2.0.0-SNAPSHOT.500"
pair NextSnapshotInConfig "2.0.0-M1"       "2.0.0-M2-SNAPSHOT.001"
pair NextSnapshotInConsumer "2.0.0-M2-SNAPSHOT.001" "2.0.0-M1"
pair NextOverPlainSnapshot "2.0.0-SNAPSHOT.479" "2.0.0-M1-SNAPSHOT.001"
pair NextConfigNewer "2.0.0-M2-SNAPSHOT.009" "2.0.0-M2-SNAPSHOT.010"
pair NextConsumerNewer "2.0.0-M2-SNAPSHOT.010" "2.0.0-M2-SNAPSHOT.009"
pair OwnMilestoneInConfig "2.0.0-M2-SNAPSHOT.002" "2.0.0-M2"
pair OwnMilestoneInConsumer "2.0.0-M2"     "2.0.0-M2-SNAPSHOT.002"
pair CandidateSnapshot "2.0.0-RC1-SNAPSHOT.001" "2.0.0-M9"
pair Unreadable      "2.0.0-local"         "2.0.0-SNAPSHOT.480"
pair Template        "\$customVersion"     "2.0.0-SNAPSHOT.480"
pair BuildMetadata   "2.0.0-SNAPSHOT.5"    "2.0.0+build.1"

# `config` adds a pin, an artifact, KDoc, and an import; renames one constant; drops
# another. The consumer's newer pin must come through the rest unchanged.
put "$consumer" Base.kt <<'EOF'
package io.spine.dependency.local

@Suppress("ConstPropertyName")
object Base {
    const val group = Spine.group
    const val version = "2.0.0-SNAPSHOT.470"
    const val versionForBuildScript = "2.0.0-SNAPSHOT.479"
    const val lib = "$group:spine-base:$version"
    const val oldName = "$group:spine-old:$version"
    const val retired = "$group:spine-retired:$version"
}
EOF
put "$target" Base.kt <<'EOF'
package io.spine.dependency.local

import io.spine.dependency.Dependency

/**
 * Spine Base library.
 */
@Suppress("ConstPropertyName")
object Base {
    const val group = Spine.group
    const val version = "2.0.0-SNAPSHOT.480"
    const val versionForBuildScript = "2.0.0-SNAPSHOT.477"
    const val newPin = "2.0.0-SNAPSHOT.300"
    const val lib = "$group:spine-base:$version"
    const val newName = "$group:spine-old:$version"
    const val annotations = "$group:spine-annotations:$version"
}
EOF
put "$work" Base-expected.kt <<'EOF'
package io.spine.dependency.local

import io.spine.dependency.Dependency

/**
 * Spine Base library.
 */
@Suppress("ConstPropertyName")
object Base {
    const val group = Spine.group
    const val version = "2.0.0-SNAPSHOT.480"
    const val versionForBuildScript = "2.0.0-SNAPSHOT.479"
    const val newPin = "2.0.0-SNAPSHOT.300"
    const val lib = "$group:spine-base:$version"
    const val newName = "$group:spine-old:$version"
    const val annotations = "$group:spine-annotations:$version"
}
EOF

# A nested object holds a pin of the same name as the outer one.
put "$consumer" ToolBase.kt <<'EOF'
object ToolBase {
    const val version = "2.0.0-SNAPSHOT.450"
    const val archive = "$group:archive:$version"
    object JavadocFilter {
        const val version = "2.0.0-SNAPSHOT.80"
    }
}
EOF
put "$target" ToolBase.kt <<'EOF'
object ToolBase {
    const val version = "2.0.0-SNAPSHOT.461"
    const val archive = "$group:archive:$version"
    object JavadocFilter {
        const val version = "2.0.0-SNAPSHOT.75"
    }
}
EOF

# Pins declared with modifiers or a type, and a coordinate that merely ends with a version.
put "$consumer" Compiler.kt <<'EOF'
object Compiler : Dependency() {
    override val version: String
    private const val fallbackVersion = "2.0.0-M1"
    internal val dogfoodingVersion: String = "2.0.0-SNAPSHOT.120"
    override val docsVersion = "2.0.0-SNAPSHOT.120" // The docs.
    const val oldRuntime = "io.spine:spine-runtime:2.0.0-SNAPSHOT.400"
}
EOF
put "$target" Compiler.kt <<'EOF'
object Compiler : Dependency() {
    override val version: String
    private const val fallbackVersion = "2.0.0-SNAPSHOT.111"
    internal val dogfoodingVersion: String = "2.0.0-SNAPSHOT.111"
    override val docsVersion = "2.0.0-SNAPSHOT.111" // The docs.
    const val oldRuntime = "io.spine:spine-runtime:2.0.0-SNAPSHOT.354"
}
EOF

# Block comments after a pin on either side, and one that closes before a pin.
put "$consumer" BlockComment.kt <<'EOF'
object BlockComment {
    const val version = "2.0.0-M1" /* Keep the milestone. */
    const val other = "2.0.0-SNAPSHOT.479"
    /* A note
       that ends here. */ const val after = "1.0.1"
}
EOF
put "$target" BlockComment.kt <<'EOF'
object BlockComment {
    const val version = "2.0.0-SNAPSHOT.477"
    const val other = "2.0.0-SNAPSHOT.477" /* The pin. */
    const val after = "1.0.0"
}
EOF

# A comment before a pin that quotes config's value; only the pin's literal is replaced.
put "$consumer" QuotedComment.kt <<'EOF'
object QuotedComment {
    const val version = "2.0.0-M2"
}
EOF
put "$target" QuotedComment.kt <<'EOF'
object QuotedComment {
    /* Previously "2.0.0-M1". */ const val version = "2.0.0-M1"
}
EOF

# A trailing comment that names another `val`, and a name that ends with `val`.
put "$consumer" Trailing.kt <<'EOF'
object Trailing {
    const val version = "2.0.0-SNAPSHOT.479"
    const val interval = "2.0.0-SNAPSHOT.479"
}
EOF
put "$target" Trailing.kt <<'EOF'
object Trailing {
    const val version = "2.0.0-SNAPSHOT.477" // Keep in sync with val versionForBuildScript.
    const val interval = "2.0.0-SNAPSHOT.477"
}
EOF

# A commented-out pin, and braces in strings and comments, must not count; neither
# must a pin or a comment opener inside a raw string.
put "$consumer" Commented.kt <<'EOF'
object Commented {
    /*
    const val version = "9.9.9"
    */
    const val version = "1.0.0"
    const val pattern = "{" // }
    object Inner { const val ignored = "1" }
    const val after = "1.0.1"
    val banner = """
        /* Not a comment.
        const val version = "9.9.9"
    """
    const val last = "1.0.1"
}
EOF
put "$target" Commented.kt <<'EOF'
object Commented {
    const val version = "1.0.0"
    const val pattern = "{" // }
    object Inner { const val ignored = "1" }
    const val after = "1.0.0"
    val banner = """
        /* Not a comment.
    """
    const val last = "1.0.0"
}
EOF

# A checkout with CRLF line endings, as on Windows.
printf 'object Crlf {\r\n    const val version = "2.0.0-SNAPSHOT.479"\r\n}\r\n' \
  | put "$consumer" Crlf.kt
printf 'object Crlf {\r\n    const val version = "2.0.0-SNAPSHOT.477"\r\n}\r\n' \
  | put "$target" Crlf.kt

# A file only one side has.
object_file "$consumer" OnlyInConsumer 'const val version = "9.0.0"'
object_file "$target" OnlyInConfig 'const val version = "1.0.0"'

# --- (1) The merge. -------------------------------------------------------------------
out="$work/out"
err="$work/err"
if bash "$merge" "$consumer" "$target" > "$out" 2> "$err"; then
  pass "the merge exits 0"
else
  f-ail "the merge exited non-zero"; cat "$out" "$err" >&2
fi

# Asserts that `config`'s copy of the object `$1` now holds the line `$2`.
holds() {
  if grep -Fxq -- "$2" "$target/$1.kt"; then
    pass "$1: $3"
  else
    f-ail "$1: $3 — expected the line '$2'"; cat "$target/$1.kt" >&2
  fi
}

# Asserts that the stream `$1` has exactly `$3` lines that contain `$2`.
said() {
  local count
  count="$(grep -cF -- "$2" "$1" || true)"
  if [ "$count" -eq "$3" ]; then
    pass "$(basename "$1") has $3 line(s) with '$2'"
  else
    f-ail "$(basename "$1") has $count line(s) with '$2', expected $3"; cat "$out" "$err" >&2
  fi
}

v() { printf '    const val version = "%s"' "$1"; }

holds ConsumerNewer   "$(v 2.0.0-SNAPSHOT.479)"  "the consumer's newer snapshot is kept"
said "$out" \
  "Kept the consumer's ConsumerNewer.version = 2.0.0-SNAPSHOT.479 (config has 2.0.0-SNAPSHOT.477)" 1
holds ConfigNewer     "$(v 2.0.0-SNAPSHOT.480)"  "config's newer snapshot is taken"
said "$out" "ConfigNewer" 0
holds Same            "$(v 2.0.0-SNAPSHOT.480)"  "an equal pin stays"
holds ConsumerNumeric "$(v 2.0.0-SNAPSHOT.1000)" "SNAPSHOT.1000 is newer than SNAPSHOT.999"
holds ConfigNumeric   "$(v 2.0.0-SNAPSHOT.1000)" "SNAPSHOT.999 is older than SNAPSHOT.1000"

holds Milestone       "$(v 2.0.0-M1)"            "a milestone is newer than a snapshot"
said "$out" "Kept the consumer's Milestone.version = 2.0.0-M1 (config has 2.0.0-SNAPSHOT.477)" 1
holds MilestoneInConfig "$(v 2.0.0-M1)"          "config's milestone is newer than any snapshot"
said "$out" "MilestoneInConfig" 0
holds CandidateOverSnapshot "$(v 2.0.0-RC1)"     "a release candidate is newer than a snapshot"
holds ProtoTap        "$(v 2.0.0-M1)"            "a milestone of a later release is newer"
said "$out" "Kept the consumer's ProtoTap.version = 2.0.0-M1 (config has 0.17.5)" 1
holds OlderRelease    "$(v 2.0.0-SNAPSHOT.10)"   "a snapshot of a later release is newer"
holds CandidateInConfig "$(v 2.0.0-RC1)"         "a release candidate is newer than a milestone"
holds CandidateInConsumer "$(v 2.0.0-RC1)"       "a release candidate in the consumer is kept"
holds MilestoneNumber "$(v 2.0.0-M10)"           "M10 is newer than M9"
holds ReleaseInConfig "$(v 2.0.0)"               "a release is newer than its release candidate"
holds ReleaseInConsumer "$(v 2.0.0)"             "a release is newer than its snapshots"
holds NextSnapshotInConfig "$(v 2.0.0-M2-SNAPSHOT.001)" "M2-SNAPSHOT.001 is newer than M1"
holds NextSnapshotInConsumer "$(v 2.0.0-M2-SNAPSHOT.001)" "M2-SNAPSHOT.001 is kept over M1"
holds NextOverPlainSnapshot "$(v 2.0.0-M1-SNAPSHOT.001)" \
                              "a milestone's snapshot is newer than a plain one"
holds NextConfigNewer "$(v 2.0.0-M2-SNAPSHOT.010)" "M2-SNAPSHOT.009 is older than M2-SNAPSHOT.010"
holds NextConsumerNewer "$(v 2.0.0-M2-SNAPSHOT.010)" \
                              "M2-SNAPSHOT.010 is kept over M2-SNAPSHOT.009"
holds OwnMilestoneInConfig "$(v 2.0.0-M2)"       "a milestone is newer than its own snapshots"
holds OwnMilestoneInConsumer "$(v 2.0.0-M2)"     "a milestone is kept over its own snapshots"
holds CandidateSnapshot "$(v 2.0.0-RC1-SNAPSHOT.001)" \
                              "a release candidate's snapshot is newer than a milestone"
said "$err" "Next" 0
said "$err" "OwnMilestone" 0
said "$err" "CandidateSnapshot" 0

holds Unreadable      "$(v 2.0.0-local)"         "a value that reads as no version is kept"
said "$err" "WARNING: cannot read the consumer's Unreadable.version = '2.0.0-local'" 1
holds Template        "$(v "\$customVersion")"   "a template value is kept"
said "$err" "Template.version" 1
holds BuildMetadata   "$(v 2.0.0-SNAPSHOT.5)"    "a value with build metadata in config is not taken"
said "$err" "WARNING: cannot read the consumer's BuildMetadata.version = '2.0.0-SNAPSHOT.5'" 1

holds BlockComment '    const val version = "2.0.0-M1"' "a block comment after the consumer's pin"
holds BlockComment '    const val other = "2.0.0-SNAPSHOT.479" /* The pin. */' \
                   "a block comment after config's pin"
holds BlockComment '    const val after = "1.0.1"' "a pin after a block comment closes"
said "$out" "Kept the consumer's BlockComment." 3
holds QuotedComment '    /* Previously "2.0.0-M1". */ const val version = "2.0.0-M2"' \
                    "the pin is replaced, not a comment that quotes its value"
said "$err" "could not find" 0

if cmp -s "$work/Base-expected.kt" "$target/Base.kt"; then
  pass "Base: config's structure comes through with the consumer's newer pin"
else
  f-ail "Base: the merged file differs from the expected one"
  diff "$work/Base-expected.kt" "$target/Base.kt" >&2 || true
fi
said "$out" "Base.newPin" 0

holds ToolBase '    const val version = "2.0.0-SNAPSHOT.461"' \
               "the outer pin takes config's newer value"
holds ToolBase '        const val version = "2.0.0-SNAPSHOT.80"' \
               "the nested pin keeps the consumer's"
said "$out" "Kept the consumer's ToolBase.JavadocFilter.version = 2.0.0-SNAPSHOT.80" 1

holds Compiler '    private const val fallbackVersion = "2.0.0-M1"' "a private pin is merged"
holds Compiler '    internal val dogfoodingVersion: String = "2.0.0-SNAPSHOT.120"' \
               "a typed pin is merged"
holds Compiler '    override val docsVersion = "2.0.0-SNAPSHOT.120" // The docs.' \
               "an overriding pin with a comment is merged"
holds Compiler '    const val oldRuntime = "io.spine:spine-runtime:2.0.0-SNAPSHOT.354"' \
               "a coordinate is not a pin"

holds Trailing \
  '    const val version = "2.0.0-SNAPSHOT.479" // Keep in sync with val versionForBuildScript.' \
  "a pin is named by its declaration, not by its trailing comment"
holds Trailing '    const val interval = "2.0.0-SNAPSHOT.479"' "a name may end with val"
said "$out" "Kept the consumer's Trailing.version = 2.0.0-SNAPSHOT.479" 1
said "$out" "Kept the consumer's Trailing.interval = 2.0.0-SNAPSHOT.479" 1

holds Commented '    const val version = "1.0.0"' "a commented-out pin is not read"
holds Commented '    const val after = "1.0.1"' \
                "braces in strings and comments do not move the nesting"
said "$out" "Kept the consumer's Commented.after = 1.0.1" 1
holds Commented '    const val last = "1.0.1"' "a raw string hides what it holds"
said "$err" "Commented" 0

if grep -Fxq -- "$(printf '    const val version = "2.0.0-SNAPSHOT.479"\r')" "$target/Crlf.kt" \
   && [ "$(grep -c $'\r$' "$target/Crlf.kt")" -eq 3 ]; then
  pass "Crlf: a pin in a file with CRLF line endings is merged, and the endings stay"
else
  f-ail "Crlf: the pin was not merged, or the line endings changed"; od -c "$target/Crlf.kt" >&2
fi

if [ ! -e "$target/OnlyInConsumer.kt" ] \
   && grep -Fq '"1.0.0"' "$target/OnlyInConfig.kt"; then
  pass "a file only one side has is left alone"
else
  f-ail "a file only one side has was touched"
fi

# --- (2) A second run, as on the next pull, changes nothing. -----------------------------
cp -R "$target" "$work/first"
cp -R "$target/." "$consumer/"
bash "$merge" "$consumer" "$target" > /dev/null 2>&1 || true
if diff -r "$work/first" "$target" > /dev/null; then
  pass "a second run changes nothing"
else
  f-ail "a second run changed the files"; diff -r "$work/first" "$target" >&2 || true
fi

# --- (3) Every pin of `config`'s own `local/` files is read. ------------------------------
# The consumer raises each version a `val` is initialized with, by appending a digit to its
# last number (`SNAPSHOT.477` to `SNAPSHOT.4779`, `M1` to `M19`); the merge must keep every
# one of them, and so produce the consumer's files.
real_local="$config_dir/buildSrc/src/main/kotlin/io/spine/dependency/local"
cp -R "$real_local" "$work/real-consumer"
cp -R "$real_local" "$work/real-target"
sed -E -i.orig \
  's/^([[:space:]]*((private|internal|public|protected|override|const)[[:space:]]+)*val [A-Za-z_][A-Za-z0-9_]*([[:space:]]*:[[:space:]]*String)?[[:space:]]*=[[:space:]]*"[0-9]+(\.[0-9]+)+(-(M|RC)[0-9]+)?(-SNAPSHOT\.[0-9]+)?)"/\19"/' \
  "$work/real-consumer"/*.kt
rm -f "$work/real-consumer"/*.orig
raised="$(diff -r "$real_local" "$work/real-consumer" | grep -c '^>' || true)"
bash "$merge" "$work/real-consumer" "$work/real-target" > "$out" 2> "$err" || true
kept="$(grep -c "^  Kept the consumer's" "$out" || true)"
if [ "$raised" -gt 10 ] && [ "$kept" -eq "$raised" ] && [ ! -s "$err" ] \
   && diff -r "$work/real-consumer" "$work/real-target" > /dev/null; then
  pass "every one of the $raised pins of config's own files is read and kept"
else
  f-ail "of $raised raised pins of config's own files, $kept were kept"
  cat "$err" >&2; diff -r "$work/real-consumer" "$work/real-target" >&2 || true
fi

# --- (4) Wrong arguments. ----------------------------------------------------------------
if bash "$merge" "$consumer" > /dev/null 2>&1; then
  f-ail "the script accepts a single argument"
else
  pass "the script rejects a single argument"
fi

# --- (5) The real `migrate` keeps the consumer's pins and stages `config`'s changes. --
project="$work/project"
local_dir="buildSrc/src/main/kotlin/io/spine/dependency/local"
git init -q "$project"
git -C "$project" config user.email test@example.com
git -C "$project" config user.name test
fake_config="$project/config"
for f in migrate .gitignore scripts/merge-local-pins.sh scripts/remove-retired-buildsrc.sh \
         scripts/update-gitignore.sh scripts/migrate-publish-api-docs.sh; do
  mkdir -p "$(dirname "$fake_config/$f")"
  cp "$config_dir/$f" "$fake_config/$f"
done
printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_config/adopt-shared-agents"
chmod +x "$fake_config/adopt-shared-agents"

# shellcheck disable=SC2016  # `$group` and `$version` are Kotlin, not this shell.
object_file "$fake_config/$local_dir" Validation \
  'const val version = "2.0.0-SNAPSHOT.480"' \
  'const val context = "$group:validation-context:$version"'
object_file "$project/$local_dir" Validation 'const val version = "2.0.0-M1"'
git -C "$project" add -A
git -C "$project" commit -qm "A consumer at the milestone"

( cd "$fake_config" && bash migrate ) > "$work/migrate.log" 2>&1 || true
merged="$project/$local_dir/Validation.kt"
if grep -Fxq '    const val version = "2.0.0-M1"' "$merged" \
   && grep -Fq 'validation-context' "$merged"; then
  pass "migrate keeps the consumer's pin and takes config's new artifact"
else
  f-ail "migrate did not merge the pins"; cat "$merged" "$work/migrate.log" >&2
fi
if grep -Fq "Validation.version = 2.0.0-M1" "$work/migrate.log"; then
  pass "migrate reports the pin it kept"
else
  f-ail "migrate did not report the pin it kept"; cat "$work/migrate.log" >&2
fi
staged="$(git -C "$project" diff --cached -- "$local_dir/Validation.kt")"
# shellcheck disable=SC2016  # As above.
if printf '%s\n' "$staged" | grep -Fxq '+    const val context = "$group:validation-context:$version"' \
   && ! printf '%s\n' "$staged" | grep -q '^[-+].*const val version'; then
  pass "migrate stages config's changes and leaves the pin as it was"
else
  f-ail "migrate staged an unexpected change"; printf '%s\n' "$staged" >&2
fi

# A save that fails, even in part, must be reported and merge nothing: the consumer gets
# `config`'s versions, as before the merge existed. Each case starts from the consumer's
# committed file and runs `migrate` with a stub of `$1` on the `PATH`, whose body `$2`
# fails for the directory of the saved pins alone.
failed_save() {
  local tool="$1" body="$2" bin="$work/stub-$1" log="$work/migrate-$1.log"
  mkdir -p "$bin"
  printf '#!/usr/bin/env bash\n%s\n' "$body" > "$bin/$tool"
  chmod +x "$bin/$tool"
  git -C "$project" checkout -q HEAD -- "$local_dir/Validation.kt"
  ( cd "$fake_config" && PATH="$bin:$PATH" bash migrate ) > "$log" 2>&1 || true
  if grep -Fq "WARNING: could not save the pins in \`dependency/local\`" "$log" \
     && grep -Fxq '    const val version = "2.0.0-SNAPSHOT.480"' "$merged" \
     && ! grep -Fq "Kept the consumer's" "$log"; then
    pass "a failing \`$tool\` is reported, and nothing is merged"
  else
    f-ail "a failing \`$tool\` was not handled"; cat "$merged" "$log" >&2
  fi
}

# The `mktemp` of macOS ignores `TMPDIR` when given `-t`, hence a stub.
failed_save mktemp "case \"\$*\" in *local-pins*) exit 1 ;; esac
exec $(printf %q "$(command -v mktemp)") \"\$@\""
# A copy that fails after it has written files.
failed_save cp "$(printf %q "$(command -v cp)") \"\$@\" || exit
case \"\$*\" in *local-pins*) exit 1 ;; esac"

if [ "$fail" -ne 0 ]; then
  echo "Some checks failed." >&2
  exit 1
fi
echo "All checks passed."
