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
export LC_ALL=C   # One reading of `[A-Za-z]` and of the bytes `awk` scans.

# Keeps a consumer's newer pins of Spine's own artifacts when `migrate` copies `config`'s
# `buildSrc` over the consumer's. Called by `migrate`.
#
# The files under `buildSrc/src/main/kotlin/io/spine/dependency/local/` pin the versions
# of the SDK's own artifacts, and each repository moves them on its own schedule. Without
# this script, `cp -R buildSrc ..` would replace a consumer's pins with whatever versions
# `config` last recorded, rolling back any repository that had moved ahead.
#
# `migrate` saves the consumer's `local/` files before the copy, and passes them here
# along with the directory the copy has just overwritten. For each file present in
# both, `config`'s copy is kept, structure and all: its artifacts, constants, KDoc, and
# imports. Only the values of its pins may change. A pin is a `val` or `const val`, with
# an optional visibility modifier or `override`, whose name and value sit on one line, and
# whose value is a string that reads as a version, such as `version`,
# `versionForBuildScript`, `fallbackVersion`, or `dogfoodingVersion`.
# A pin is matched to the consumer's by its name and the names of the objects or classes
# that enclose it, so `ToolBase.version` and `ToolBase.JavadocFilter.version` are
# distinct pins. Then:
#
#   * a pin the consumer does not have keeps `config`'s value;
#   * a pin whose value in `config` is newer keeps `config`'s value;
#   * a pin whose value in the consumer is newer keeps the consumer's value, and
#     the script prints a line saying so;
#   * a pin whose two values cannot be ordered, because one of them reads as none of
#     the versions below, keeps the consumer's value, and the script prints a warning
#     saying so.
#
# Versions are ordered as `.agents/guidelines/version-policy.md` describes for leaving
# the snapshot line. The release parts compare as numbers. Within one release,
# a snapshot `SNAPSHOT.N` compares by `N`, and a milestone `M<n>` or a release candidate
# `RC<n>` by `n`. A milestone ranks above every `SNAPSHOT.N` of its release, a release
# candidate above every milestone, and the release itself above all of them.
# A snapshot of a milestone or of a release candidate, such as `M2-SNAPSHOT.001`, ranks
# right below it, and above everything that precedes it: `M1` < `M2-SNAPSHOT.001` < `M2`.
#
# The policy also lets the snapshot line resume after a milestone: `2.0.0-SNAPSHOT.479`
# may follow `2.0.0-M1`. Here, such a snapshot still ranks below the milestone, so
# a consumer on it takes the milestone if that is what `config` records.
#
# The script reads text and compiles nothing. A pin it cannot match to the consumer's
# keeps `config`'s value, as every pin did before this script existed: one declared
# twice under the same name, or one whose value does not sit on the line of its name.
#
# Usage: merge-local-pins.sh CONSUMER_DIR TARGET_DIR
#   CONSUMER_DIR  the consumer's `local/` files as they were before the copy
#   TARGET_DIR    the consumer's `local/` directory, holding `config`'s copies

if [ "$#" -ne 2 ]; then
  echo "Usage: $(basename "$0") CONSUMER_DIR TARGET_DIR" >&2
  exit 2
fi
consumer_dir="$1"
target_dir="$2"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Prints `KEY<TAB>LINE<TAB>COLUMN<TAB>VALUE` for every `val` that a line initializes with
# a string literal, outside comments. `KEY` is the dotted names of the enclosing objects
# and classes, then the name of the `val`; a `val` outside them is keyed as `FILE:NAME`.
# `COLUMN` is where the literal opens, so a comment that quotes the same value is never
# taken for it.
#
# One scan of each line yields two readings. A declaration is read from the line with
# its comments removed, so a comment before or after it does not hide it. The nesting
# is followed in the code alone, with the string and character literals removed as
# well, so a brace inside one is not counted. A block comment and a raw string (`"""`)
# may span lines, and a `val` inside either is not read. A declaration's name is held
# until the next `{`, which opens its body.
# shellcheck disable=SC2016  # The program is for `awk`, not this shell.
read_pins='
# Returns the code of `line` without literals and comments, sets `text` to the line
# without comments, and `opens` to the column of its first string literal, or 0.
function code_of(line,    out, i, n, c, pair, quote, start) {
  out = ""; text = ""; opens = 0; n = length(line); i = 1
  while (i <= n) {
    c = substr(line, i, 1); pair = substr(line, i, 2)
    if (raw) {
      if (substr(line, i, 3) == "\"\"\"") { raw = 0; i += 3 } else i++
      continue
    }
    if (comment > 0) {
      if (pair == "*/") { comment--; i += 2 }
      else if (pair == "/*") { comment++; i += 2 }
      else i++
      continue
    }
    if (pair == "//") break
    if (pair == "/*") { comment++; i += 2; continue }
    if (substr(line, i, 3) == "\"\"\"") { raw = 1; i += 3; continue }
    if (c == "\"" || c == "\047") {
      quote = c; start = i; i++
      while (i <= n) {
        c = substr(line, i, 1)
        if (c == "\\") { i += 2; continue }
        i++
        if (c == quote) break
      }
      text = text substr(line, start, i - start)
      if (quote == "\"" && opens == 0) opens = start
      continue
    }
    out = out c; text = text c; i++
  }
  return out
}

function path(    p, k) {
  p = ""
  for (k = 1; k <= top; k++) p = p names[k] "."
  return p
}

BEGIN { comment = 0; raw = 0; depth = 0; top = 0; pending = "" }

{
  line = $0
  sub(/\r$/, "", line)  # A checkout with CRLF line endings, as on Windows.
  code = code_of(line)

  if (text ~ /^[ \t]*((private|internal|public|protected|override|const)[ \t]+)*val[ \t]+[A-Za-z_][A-Za-z0-9_]*[ \t]*(:[ \t]*String[ \t]*)?=[ \t]*"[^"]*"[ \t]*$/) {
    # The name follows the first `val`: a trailing comment may name another one, and
    # a name may end with `val` itself.
    name = code
    sub(/^[ \t]*((private|internal|public|protected|override|const)[ \t]+)*val[ \t]+/, "", name)
    sub(/[^A-Za-z0-9_].*$/, "", name)
    value = text; sub(/^[^"]*"/, "", value); sub(/".*$/, "", value)
    key = (top > 0) ? path() name : file ":" name
    printf "%s\t%d\t%d\t%s\n", key, NR, opens, value
  }

  if (code ~ /(^|[^A-Za-z0-9_])companion[ \t]+object([ \t]*[:{]|[ \t]*$)/) {
    pending = "Companion"
  } else if (match(code, /(^|[^A-Za-z0-9_])(object|class|interface)[ \t]+[A-Za-z_][A-Za-z0-9_]*/)) {
    pending = substr(code, RSTART, RLENGTH)
    sub(/^.*(object|class|interface)[ \t]+/, "", pending)
  }
  n = length(code)
  for (i = 1; i <= n; i++) {
    c = substr(code, i, 1)
    if (c == "{") {
      depth++
      if (pending != "") { top++; names[top] = pending; depths[top] = depth; pending = "" }
    } else if (c == "}") {
      if (top > 0 && depths[top] == depth) top--
      depth--
    }
  }
}
'

# Tells whether `$1` reads as a version: numbers separated by dots, with an optional
# qualifier and build metadata, as in `2.0.0-M1+build.7`. Only `config`'s values are
# tested, to tell its pins from other strings. A value this passes but `parse_version`
# rejects keeps the consumer's, with a warning.
looks_like_version() {
  local version_re='^[0-9]+(\.[0-9]+)+(-[A-Za-z0-9.-]+)?(\+[A-Za-z0-9.-]+)?$'
  [[ $1 =~ $version_re ]]
}

# Sets `release`, `rank`, `number`, and `snapshot` from the version `$1`, or fails if it is
# none of those this script orders. The rank of a snapshot is 0, of a milestone 1, of
# a release candidate 2, and of a release 3. `snapshot` is the number of the snapshot
# of a milestone or of a release candidate, and is empty for any other version.
parse_version() {
  local version="$1"
  local release_re='^([0-9]+(\.[0-9]+)*)$'
  local snapshot_re='^([0-9]+(\.[0-9]+)*)-SNAPSHOT\.([0-9]+)$'
  local milestone_re='^([0-9]+(\.[0-9]+)*)-M([0-9]+)(-SNAPSHOT\.([0-9]+))?$'
  local candidate_re='^([0-9]+(\.[0-9]+)*)-RC([0-9]+)(-SNAPSHOT\.([0-9]+))?$'
  snapshot=""
  if [[ $version =~ $release_re ]]; then
    rank=3; number=0
  elif [[ $version =~ $snapshot_re ]]; then
    rank=0; number="${BASH_REMATCH[3]}"
  elif [[ $version =~ $milestone_re ]]; then
    rank=1; number="${BASH_REMATCH[3]}"; snapshot="${BASH_REMATCH[5]:-}"
  elif [[ $version =~ $candidate_re ]]; then
    rank=2; number="${BASH_REMATCH[3]}"; snapshot="${BASH_REMATCH[5]:-}"
  else
    return 1
  fi
  release="${BASH_REMATCH[1]}"
}

# Compares two release parts, such as `2.0.0` and `0.17.5`, number by number.
# Prints `-1`, `0`, or `1`. A release that runs out of numbers first is the older:
# `1.0` is older than `1.0.0`.
compare_releases() {
  local left right i a b
  IFS=. read -r -a left <<< "$1"
  IFS=. read -r -a right <<< "$2"
  for ((i = 0; i < ${#left[@]} || i < ${#right[@]}; i++)); do
    a="${left[i]:-}"; b="${right[i]:-}"
    if [ -z "$a" ]; then echo -1; return; fi
    if [ -z "$b" ]; then echo 1; return; fi
    if ((10#$a < 10#$b)); then echo -1; return; fi
    if ((10#$a > 10#$b)); then echo 1; return; fi
  done
  echo 0
}

# Tells which of `config`'s value `$1` and the consumer's value `$2` is newer.
# Prints `config`, `consumer`, `same`, or `unreadable` when either reads as no version
# this script orders.
newer() {
  local release rank number snapshot
  local config_release config_rank config_number config_snapshot by_release
  parse_version "$1" || { echo unreadable; return; }
  config_release="$release"; config_rank="$rank"; config_number="$number"
  config_snapshot="$snapshot"
  parse_version "$2" || { echo unreadable; return; }
  by_release="$(compare_releases "$config_release" "$release")"
  if ((by_release > 0)); then echo config; return; fi
  if ((by_release < 0)); then echo consumer; return; fi
  if ((config_rank > rank)); then echo config; return; fi
  if ((config_rank < rank)); then echo consumer; return; fi
  if ((10#$config_number > 10#$number)); then echo config; return; fi
  if ((10#$config_number < 10#$number)); then echo consumer; return; fi
  # The same milestone or release candidate: it is newer than its own snapshots.
  if [ "$config_snapshot" = "$snapshot" ]; then echo same; return; fi
  if [ -z "$config_snapshot" ]; then echo config; return; fi
  if [ -z "$snapshot" ]; then echo consumer; return; fi
  if ((10#$config_snapshot > 10#$snapshot)); then echo config; return; fi
  if ((10#$config_snapshot < 10#$snapshot)); then echo consumer; return; fi
  echo same
}

# Prints how many lines of the pin list `$2` have the key `$1`.
count_key() {
  awk -F'\t' -v key="$1" '$1 == key { n++ } END { print n + 0 }' "$2"
}

# Replaces, at the places the edit list `$2` names, the string literal holding `config`'s
# value with one holding the consumer's, then overwrites the file `$1` with the result.
# Each edit is `LINE<TAB>COLUMN<TAB>CONFIG_VALUE<TAB>CONSUMER_VALUE`. A literal not found
# where its edit says is left alone, with a warning.
apply_edits() {
  awk -v edits="$2" -v file="$(basename "$1")" '
    BEGIN {
      while ((getline edit < edits) > 0) {
        split(edit, field, "\t")
        at[field[1]] = field[2] + 0
        from[field[1]] = "\"" field[3] "\""
        to[field[1]] = "\"" field[4] "\""
      }
    }
    (FNR in from) {
      if (substr($0, at[FNR], length(from[FNR])) == from[FNR]) {
        $0 = substr($0, 1, at[FNR] - 1) to[FNR] substr($0, at[FNR] + length(from[FNR]))
      } else {
        print "  WARNING: could not find " from[FNR] " on line " FNR " of " file \
              "; kept config'"'"'s value." | "cat 1>&2"
      }
    }
    { print }
  ' "$1" > "$work/merged"
  cat "$work/merged" > "$1"
}

for target in "$target_dir"/*.kt; do
  [ -f "$target" ] || continue
  file="$(basename "$target")"
  consumer="$consumer_dir/$file"
  [ -f "$consumer" ] || continue

  awk -v file="$file" "$read_pins" "$consumer" > "$work/consumer.tsv"
  awk -v file="$file" "$read_pins" "$target" > "$work/config.tsv"
  awk -F'\t' 'count[$1]++ == 1 { print $1 }' "$work/config.tsv" > "$work/config-twice.txt"
  : > "$work/edits.tsv"

  while IFS=$'\t' read -r key line column value; do
    looks_like_version "$value" || continue
    case "$(count_key "$key" "$work/consumer.tsv")" in
      0) continue ;;
      1) ;;
      *) echo "  WARNING: '$key' is declared more than once in the consumer's $file;" \
              "kept config's $value." >&2
         continue ;;
    esac
    if grep -Fxq -- "$key" "$work/config-twice.txt"; then
      echo "  WARNING: '$key' is declared more than once in config's $file;" \
           "kept config's $value." >&2
      continue
    fi
    theirs="$(awk -F'\t' -v key="$key" '$1 == key { print $4; exit }' "$work/consumer.tsv")"
    [ "$theirs" = "$value" ] && continue
    case "$(newer "$value" "$theirs")" in
      config | same)
        continue ;;
      consumer)
        echo "  Kept the consumer's $key = $theirs (config has $value)" ;;
      *)
        echo "  WARNING: cannot read the consumer's $key = '$theirs' or config's '$value'" \
             "as a version; kept the consumer's." >&2 ;;
    esac
    printf '%s\t%s\t%s\t%s\n' "$line" "$column" "$value" "$theirs" >> "$work/edits.tsv"
  done < "$work/config.tsv"

  if [ -s "$work/edits.tsv" ]; then
    apply_edits "$target" "$work/edits.tsv"
  fi
done
