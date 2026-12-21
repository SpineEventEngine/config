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

# Re-judges open pull requests when the base branch advances.
#
# Runs from `revalidate-versions.yml` on a push to a release base branch (i.e. when a
# pull request merges). For every OTHER open PR targeting that base whose
# `version.gradle.kts` version is now less than or equal to the new base version, it
# posts a failing `Version bump` commit status on the PR's head commit, so the PR
# cannot merge until the author re-bumps. The status self-clears: the re-bump push runs
# `increment-guard.yml`, which posts a fresh `success` on the new head.
#
# This narrows, but does not close, the race against auto-merge: a PR that is already
# mergeable can still merge in the seconds before this fan-out posts its failure. Such a
# late merge produces a publish collision, which the immutable Maven registry rejects
# (a loud, recoverable red Publish) — it never overwrites an artifact.
#
# Inputs (env): REPO (owner/name), BASE_REF (the advanced branch), GH_TOKEN.
#
# The version-parsing helpers mirror `version-bumped.sh` in the shared `agents` module.
# Version ordering matches the PR-side `VersionComparator`: `sort -V` for the numeric
# release/snapshot cases, lower-cased so textual qualifiers compare case-insensitively,
# with the separator between a qualifier and its number dropped (`M.9` is `M9`),
# and the snapshots of a pre-release put before it (`M2-SNAPSHOT.1` < `M2`),
# plus a special-case for "release versus its own pre-release" (see `version_gt`), and
# the move off the snapshot line that `IncrementGuard.isIncrement` accepts (see `is_stale`).

: "${REPO:?REPO is required}"
: "${BASE_REF:?BASE_REF is required}"
: "${GH_TOKEN:?GH_TOKEN is required}"

version_file="version.gradle.kts"

if [ ! -f "$version_file" ]; then
  echo "revalidate-versions: no $version_file at the base tip; nothing to do."
  exit 0
fi

# Discovers the publishing-version key from `build.gradle.kts` (`version = extra["KEY"]`),
# falling back to `versionToPublish`. A simplified form of `version-bumped.sh`'s discovery:
# on an ambiguous match it falls back rather than refusing, since a wrong key here only yields
# a missed stale flag (a false negative), never a wrong block — the registry stays the guard.
discover_key() {
  local files="" keys
  [ -f build.gradle.kts ] && files="build.gradle.kts"
  [ -f build.gradle ] && files="$files build.gradle"
  if [ -z "$files" ]; then
    echo "versionToPublish"
    return
  fi
  # `|| true`: a no-match `grep` exits 1 and, with `pipefail`, fails the whole
  # pipeline; without this the `set -e` script would abort instead of falling
  # back to `versionToPublish` below.
  # shellcheck disable=SC2086
  keys=$(grep -hE '^[[:space:]]*version[[:space:]]*=[[:space:]]*extra[[:space:]]*\[[[:space:]]*["'"'"'][^"'"'"']+["'"'"']' $files 2>/dev/null \
      | sed -nE 's/.*extra[[:space:]]*\[[[:space:]]*["'"'"']([^"'"'"']+)["'"'"'].*/\1/p' \
      | sort -u || true)
  if [ "$(printf '%s' "$keys" | grep -c .)" = "1" ]; then
    printf '%s' "$keys"
  else
    echo "versionToPublish"
  fi
}

# Parses the version literal for the given key out of `version.gradle.kts` content.
# Handles a direct literal and one alias hop (via another `extra` or a plain `val`), in
# both the current `extra.set("key", …)` spelling and the legacy `by extra(…)` delegate
# that Gradle deprecated. Mirrors `version-bumped.sh`.
parse_version() {
  local content="$1" name="$2" v src
  # `|| true` on each pipeline: under `pipefail` a no-match `grep` (or a `grep`
  # that receives SIGPIPE when `head` closes early) exits non-zero and would
  # otherwise abort this `set -e` script before the fallback branches run.
  # Shape 1 — literal. Current `extra.set` spelling first, then legacy `by extra`.
  v=$(printf '%s\n' "$content" \
      | grep -E "extra\.set\([[:space:]]*\"${name}\"[[:space:]]*,[[:space:]]*\"" \
      | head -n1 | sed -nE 's/.*extra\.set\([^,]*,[[:space:]]*"([^"]+)".*/\1/p' || true)
  if [ -z "$v" ]; then
    v=$(printf '%s\n' "$content" \
        | grep -E "val[[:space:]]+${name}([[:space:]]*:[[:space:]]*String)?[[:space:]]+by[[:space:]]+extra\(\"" \
        | head -n1 | sed -nE 's/.*extra\("([^"]+)".*/\1/p' || true)
  fi
  if [ -n "$v" ]; then printf '%s' "$v"; return 0; fi
  # Shapes 2 & 3 — alias. Extract the source identifier, current spelling then legacy.
  src=$(printf '%s\n' "$content" \
      | grep -E "extra\.set\([[:space:]]*\"${name}\"[[:space:]]*,[[:space:]]*[A-Za-z_]" \
      | head -n1 | sed -nE 's/.*extra\.set\([^,]*,[[:space:]]*([A-Za-z_][A-Za-z0-9_]*)[[:space:]]*\).*/\1/p' || true)
  if [ -z "$src" ]; then
    src=$(printf '%s\n' "$content" \
        | grep -E "val[[:space:]]+${name}([[:space:]]*:[[:space:]]*String)?[[:space:]]+by[[:space:]]+extra\(" \
        | head -n1 | sed -nE 's/.*extra\(([A-Za-z_][A-Za-z0-9_]*)\).*/\1/p' || true)
  fi
  if [ -n "$src" ]; then
    # Source literal — `extra.set` spelling, then legacy `by extra`.
    v=$(printf '%s\n' "$content" \
        | grep -E "extra\.set\([[:space:]]*\"${src}\"[[:space:]]*,[[:space:]]*\"" \
        | head -n1 | sed -nE 's/.*extra\.set\([^,]*,[[:space:]]*"([^"]+)".*/\1/p' || true)
    if [ -z "$v" ]; then
      v=$(printf '%s\n' "$content" \
          | grep -E "val[[:space:]]+${src}([[:space:]]*:[[:space:]]*String)?[[:space:]]+by[[:space:]]+extra\(\"" \
          | head -n1 | sed -nE 's/.*extra\("([^"]+)".*/\1/p' || true)
    fi
    if [ -z "$v" ]; then
      # Source plain val — `val SRC[: String]? = "X"`.
      v=$(printf '%s\n' "$content" \
          | grep -E "val[[:space:]]+${src}([[:space:]]*:[[:space:]]*String)?[[:space:]]*=[[:space:]]*\"" \
          | head -n1 | sed -nE 's/.*=[[:space:]]*"([^"]+)".*/\1/p' || true)
    fi
    if [ -n "$v" ]; then printf '%s' "$v"; return 0; fi
  fi
  return 1
}

# Rewrites a version so that `sort -V` orders it as `VersionComparator` does.
# See `version_gt` for the differences this reconciles.
normalize_version() {
  printf '%s' "$1" | tr '[:upper:]' '[:lower:]' \
    | sed -E -e 's/([a-z])[.-]([0-9])/\1\2/g' \
             -e 's/(-.*[0-9])snapshot([^a-z]|$)/\1-snapshot\2/' \
             -e 's/(-.*)[.-]snapshot([^a-z]|$)/\1~snapshot\2/'
}

# Is $1 strictly greater than $2, matching the PR-side `VersionComparator`?
#
# `sort -V` handles the numeric release/snapshot ordering, but diverges from
# `VersionComparator` in five ways, all reconciled here:
#   * a release outranks its own pre-release (`2.0.0` > `2.0.0-SNAPSHOT.100`),
#     which `sort -V` reverses — handled by the special-case below; and
#   * textual qualifiers are compared case-insensitively (`rc` < `SNAPSHOT`),
#     whereas `sort -V` is case-sensitive (ASCII `SNAPSHOT` < `rc`) — handled by
#     lower-casing both operands before `sort -V`; and
#   * `VersionComparator` splits a qualifier at each boundary between a letter and a
#     digit, so `M.9`, `M-9`, and `M9` are the same version, whereas `sort -V`
#     compares the separator as text (ranking `m.9` above `m10`) — handled by
#     dropping a `.` or `-` between a letter and a digit before `sort -V`; and
#   * the snapshots of a pre-release precede it (`M2-SNAPSHOT.1` < `M2`), whereas
#     `sort -V` ranks the longer version higher — handled by joining `snapshot` to
#     a preceding qualifier with `~`, which `sort -V` puts before anything else,
#     even the end of a line. The separator may be absent after a digit
#     (`M2SNAPSHOT.1`), where `VersionComparator` splits the qualifier anyway; and
#   * a number compares by its value, so `M09` is `M9`, whereas `sort -V` breaks
#     such a tie by comparing the whole lines as text (ranking `m9` above `m09`) —
#     handled by `-s`, which keeps a tie in input order, `$la` first, so it never
#     reads as greater. GNU `sort` does this, and the workflow runs on Ubuntu;
#     BSD `sort` breaks the tie anyway.
# For every other shape (different release parts, same `SNAPSHOT.N` qualifier) the
# two already agree. That includes the milestones and release candidates
# `VersionComparator` ranks explicitly: on the lower-cased operands, `sort -V` compares
# the number after `m` or `rc` as a number (`m10` > `m9`), and ranks `rc` above `m` by
# the alphabet.
version_gt() {
  local a="$1" b="$2"
  local a_rel="${a%%-*}" b_rel="${b%%-*}"
  if [ "$a_rel" = "$b_rel" ]; then
    # A release (no `-qualifier`) outranks its pre-release.
    [ "$a" = "$a_rel" ] && [ "$b" != "$b_rel" ] && return 0
    [ "$a" != "$a_rel" ] && [ "$b" = "$b_rel" ] && return 1
  fi
  local la lb
  la=$(normalize_version "$a")
  lb=$(normalize_version "$b")
  [ "$la" = "$lb" ] && return 1
  [ "$(printf '%s\n%s\n' "$la" "$lb" | sort -s -V | tail -n1)" = "$la" ]
}

# Is $1 a milestone or a release candidate of the release whose snapshot line $2
# belongs to (`2.0.0-M1` over `2.0.0-SNAPSHOT.478`), or a snapshot of such
# a pre-release (`2.0.0-M1-SNAPSHOT.001`)? Mirrors
# `IncrementGuard.leavesSnapshotLine`: such a version follows every snapshot of its
# release, though `VersionComparator` and `sort -V` both rank `M` and `RC` below
# `SNAPSHOT`.
leaves_snapshot_line() {
  local release="${2%%-*}"
  case "$2" in "$release-SNAPSHOT."*) ;; *) return 1 ;; esac
  printf '%s\n' "$1" | grep -qE "^${release//./\\.}-(M|RC)[0-9]+(-SNAPSHOT[.-][0-9]+)?\$"
}

# Returns 0 (stale) when head is not an increment over base, as
# `IncrementGuard.isIncrement` decides.
is_stale() {
  local head="$1" base="$2"
  leaves_snapshot_line "$head" "$base" && return 1
  version_gt "$head" "$base" && return 1
  return 0
}

key=$(discover_key)
base_version=$(parse_version "$(cat "$version_file")" "$key" || true)
if [ -z "$base_version" ]; then
  echo "revalidate-versions: could not parse '$key' from base $version_file; nothing to do."
  exit 0
fi
echo "revalidate-versions: base '$BASE_REF' publishes '$key' = $base_version."

# Drafts are included: a draft that goes stale must be marked failed too. The failing
# status is bound to the head SHA and persists across the draft -> ready transition,
# where `increment-guard.yml` re-checks the version on `ready_for_review` as well, so the
# stale draft cannot merge until it is re-bumped.
gh pr list --repo "$REPO" --base "$BASE_REF" --state open --limit 200 \
  --json number,headRefOid \
  --jq '.[] | [.number, .headRefOid] | @tsv' \
| while IFS=$'\t' read -r number sha; do
    [ -z "$number" ] && continue
    content=$(gh api "repos/$REPO/contents/$version_file?ref=$sha" --jq '.content' 2>/dev/null \
        | base64 --decode 2>/dev/null || true)
    if [ -z "$content" ]; then
      echo "  PR #$number: no $version_file at $sha; skipping."
      continue
    fi
    head_version=$(parse_version "$content" "$key" || true)
    if [ -z "$head_version" ]; then
      echo "  PR #$number: could not parse '$key'; skipping."
      continue
    fi
    if is_stale "$head_version" "$base_version"; then
      echo "  PR #$number: version $head_version <= base $base_version -> marking stale."
      gh api -X POST "repos/$REPO/statuses/$sha" \
        -f state=failure \
        -f context="Version bump" \
        -f description="Base advanced to $base_version; re-bump required (head $head_version)." \
        >/dev/null 2>&1 \
        || echo "  PR #$number: could not post status (continuing)."
    else
      echo "  PR #$number: version $head_version > base $base_version -> ok."
    fi
  done
