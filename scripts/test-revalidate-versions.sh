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


set -euo pipefail

# Tests the version ordering of `revalidate-versions.sh`, using the same cases as
# `VersionComparatorSpec` and `IncrementGuardTest`, which cover its Kotlin counterpart.

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
script="$script_dir/revalidate-versions.sh"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The script relies on GNU `sort`. On macOS, use `gsort` from Homebrew's `coreutils`.
if ! sort --version 2>/dev/null | grep -q 'GNU coreutils'; then
  gsort="$(command -v gsort)" || { echo "FAIL: GNU sort is required" >&2; exit 1; }
  ln -s "$gsort" "$work/sort"
  PATH="$work:$PATH"
fi

# Load only the functions under test: the script itself calls GitHub when run.
for name in normalize_version version_gt leaves_snapshot_line is_stale; do
  body="$(sed -n "/^$name() {/,/^}/p" "$script")"
  [ -n "$body" ] || { echo "FAIL: no function '$name' in $script" >&2; exit 1; }
  eval "$body"
done

fail=0

# Every version must be greater than all those before it, and not than the rest.
ascending=(
  2.0.0-M1
  2.0.0-M2-SNAPSHOT.001
  2.0.0-M2-SNAPSHOT.002
  2.0.0-M2-SNAPSHOT-010
  2.0.0-M2
  2.0.0-M2-alpha
  2.0.0-M10-SNAPSHOT.001
  2.0.0-M10
  2.0.0-RC1-SNAPSHOT.001
  2.0.0-RC1
  2.0.0-SNAPSHOT.99
  2.0.0-SNAPSHOT.100
  2.0.0
  2.0.1-SNAPSHOT.1
)
for i in "${!ascending[@]}"; do
  for j in "${!ascending[@]}"; do
    actual=no; expected=no
    version_gt "${ascending[i]}" "${ascending[j]}" && actual=yes
    [ "$i" -gt "$j" ] && expected=yes
    if [ "$actual" != "$expected" ]; then
      echo "FAIL: ${ascending[i]} > ${ascending[j]}: expected $expected, got $actual" >&2
      fail=1
    fi
  done
done

# Checks whether head $2 is stale over base $3: `yes` or `no`, as $1 expects.
expect_stale() {
  local actual=no
  is_stale "$2" "$3" && actual=yes
  [ "$actual" = "$1" ] && return 0
  echo "FAIL: $2 stale over $3: expected $1, got $actual" >&2
  fail=1
}

# Leaving the snapshot line of the release.
expect_stale no  2.0.0-M1               2.0.0-SNAPSHOT.478
expect_stale no  2.0.0-RC1              2.0.0-SNAPSHOT.478
expect_stale no  2.0.0-M1-SNAPSHOT.001  2.0.0-SNAPSHOT.478
expect_stale no  2.0.0-M1-SNAPSHOT-001  2.0.0-SNAPSHOT.478
expect_stale yes 2.0.0-M1-SNAPSHOT      2.0.0-SNAPSHOT.478
expect_stale yes 1.9.0-M1-SNAPSHOT.001  2.0.0-SNAPSHOT.478

# Moving through the snapshots between milestones.
expect_stale no  2.0.0-M2-SNAPSHOT.001  2.0.0-M1
expect_stale no  2.0.0-M2               2.0.0-M2-SNAPSHOT.002
expect_stale yes 2.0.0-M2-SNAPSHOT.003  2.0.0-M2

# Omitting the separator before `SNAPSHOT`.
expect_stale no  2.0.0-M2               2.0.0-M2SNAPSHOT.001
expect_stale yes 2.0.0-M2SNAPSHOT.001   2.0.0-M2
expect_stale yes 2.0.0-M2SNAPSHOT.001   2.0.0-M2-SNAPSHOT.001

# Ties: neither the separator nor leading zeros make a version greater.
expect_stale yes 2.0.0-M2-SNAPSHOT.1    2.0.0-M2-SNAPSHOT-001
expect_stale yes 2.0.0-M2-SNAPSHOT-001  2.0.0-M2-SNAPSHOT.1

[ "$fail" -eq 0 ] || exit 1
echo "PASS: version ordering of revalidate-versions.sh"
