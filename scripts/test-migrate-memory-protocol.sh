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

# Checks that `migrate` delivers the team-memory protocol, `.agents/memory/README.md`,
# on every pull, and nothing else under `.agents/memory/`: `MEMORY.md` and the
# memory files belong to the consumer, and config's own copies hold config's
# memories.
#
# Consumers got the README once, from the `cp -R .agents ..` that `migrate` ran
# until June 2026, and kept that copy while the write rules moved on. A README
# that a pull leaves stale is the failure this suite exists to catch.
#
# The REAL `migrate` runs against a minimal fake `config/`, as in
# `scripts/test-migrate-ide-files.sh`: `adopt-shared-agents` is STUBBED, because
# the real one needs the network, and the files the fixture omits make the run
# print `cp: No such file or directory`. That noise is EXPECTED; the run log is
# shown only when a check fails. The fixture carries config's real README, so a
# pass also means consumers get the copy in this checkout, byte for byte.

set -uo pipefail

# Resolve the repo's `config` directory from this script's location
# (scripts/ lives directly under it), so the test works regardless of CWD.
script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
config_dir="$(cd "$script_dir/.." && pwd)"
readme="$config_dir/.agents/memory/README.md"

for required in migrate scripts/update-gitignore.sh .gitignore .agents/memory/README.md; do
  [ -f "$config_dir/$required" ] \
    || { echo "FAIL: cannot find '$required' under $config_dir" >&2; exit 1; }
done

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# Keep the user's Git configuration out of the consumer repositories.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

fail=0
pass() { echo "PASS: $1"; }
flunk() { echo "FAIL: $1" >&2; fail=1; }

# make_consumer <dir>: a consumer Git repository at <dir> with the fake `config`
# it pulls from at <dir>/config.
make_consumer() {
  local fake_config="$1/config"
  mkdir -p "$fake_config/scripts" "$fake_config/.agents/memory/feedback"
  git init -q "$1"
  cp "$config_dir/migrate"                     "$fake_config/migrate"
  cp "$config_dir/scripts/update-gitignore.sh" "$fake_config/scripts/"
  cp "$config_dir/.gitignore"                  "$fake_config/.gitignore"
  printf '#!/usr/bin/env bash\nexit 0\n' > "$fake_config/adopt-shared-agents"
  chmod +x "$fake_config/adopt-shared-agents"
  cp "$readme" "$fake_config/.agents/memory/README.md"
  # Config's own memories: they must never reach a consumer.
  printf 'CONFIG-INDEX\n'  > "$fake_config/.agents/memory/MEMORY.md"
  printf 'CONFIG-MEMORY\n' > "$fake_config/.agents/memory/feedback/config-only.md"
}

# run_migrate <consumer> <log>: runs `migrate` as `pull` does (CWD = `config`),
# printing the log only when the run fails.
run_migrate() {
  if ( cd "$1/config" && bash migrate ) > "$2" 2>&1; then
    pass "migrate ran to completion (exit 0)"
  else
    flunk "migrate exited non-zero — see the log below"
    cat "$2" >&2
  fi
}

# expect_protocol <consumer>: the consumer's README is config's, byte for byte.
expect_protocol() {
  if cmp -s "$readme" "$1/.agents/memory/README.md"; then
    pass "README.md is config's copy"
  else
    flunk "README.md is not config's copy — the pull left the protocol stale"
  fi
}

# expect_no_config_memories <consumer>
expect_no_config_memories() {
  if [ -e "$1/.agents/memory/feedback/config-only.md" ]; then
    flunk "config's own memory 'feedback/config-only.md' was copied into the consumer"
  else
    pass "config's own memory files stayed in config"
  fi
}

# --- (1) A consumer holding the stale README and memories of its own. ---------
echo "--- A consumer with its own memories and a stale README"
legacy="$work/legacy"
make_consumer "$legacy"
mkdir -p "$legacy/.agents/memory/feedback" "$legacy/.agents/memory/project"
printf 'OLD-PROTOCOL: write the file uncommitted\n' > "$legacy/.agents/memory/README.md"
printf 'CONSUMER-INDEX\n'  > "$legacy/.agents/memory/MEMORY.md"
printf 'CONSUMER-RULE\n'   > "$legacy/.agents/memory/feedback/consumer-rule.md"
: > "$legacy/.agents/memory/project/.gitkeep"
git -C "$legacy" add -A
git -C "$legacy" commit -qm "Consumer with a stale memory protocol"

run_migrate "$legacy" "$work/legacy-1.log"
expect_protocol "$legacy"

if [ "$(cat "$legacy/.agents/memory/MEMORY.md")" = "CONSUMER-INDEX" ]; then
  pass "MEMORY.md kept the consumer's index"
else
  flunk "MEMORY.md was overwritten (got '$(cat "$legacy/.agents/memory/MEMORY.md")')"
fi

if [ "$(cat "$legacy/.agents/memory/feedback/consumer-rule.md")" = "CONSUMER-RULE" ]; then
  pass "the consumer's memory file is untouched"
else
  flunk "the consumer's memory file 'feedback/consumer-rule.md' changed"
fi

expect_no_config_memories "$legacy"

# The README is the only change under `.agents/memory/`.
changed="$(git -C "$legacy" status --porcelain --untracked-files=all -- .agents/memory)"
if [ "$changed" = " M .agents/memory/README.md" ]; then
  pass "README.md is the only change under '.agents/memory/'"
else
  flunk "unexpected changes under '.agents/memory/':"
  printf '%s\n' "${changed:-(none)}" >&2
fi

# --- (2) A second pull leaves the memory alone. -------------------------------
echo "--- A second pull"
git -C "$legacy" add -A
git -C "$legacy" commit -qm "Pull: refresh the memory protocol"
run_migrate "$legacy" "$work/legacy-2.log"

changed="$(git -C "$legacy" status --porcelain --untracked-files=all -- .agents)"
if [ -z "$changed" ]; then
  pass "a second pull leaves '.agents/' clean"
else
  flunk "a second pull changed '.agents/':"
  printf '%s\n' "${changed:-(none)}" >&2
fi

# --- (3) A consumer with no `.agents/` at all. --------------------------------
# A repository set up after `migrate` stopped copying `.agents` has no memory
# directory. The stubbed `adopt-shared-agents` does not create `.agents/` either,
# so this also covers the copy creating the whole path.
echo "--- A consumer without '.agents/'"
fresh="$work/fresh"
make_consumer "$fresh"
git -C "$fresh" commit -q --allow-empty -m "Fresh consumer"

run_migrate "$fresh" "$work/fresh.log"
expect_protocol "$fresh"
expect_no_config_memories "$fresh"

created="$(cd "$fresh/.agents/memory" 2>/dev/null && find . -mindepth 1 | sort)"
if [ "$created" = "./README.md" ]; then
  pass "README.md is the only file created under '.agents/memory/'"
else
  flunk "expected only './README.md' under '.agents/memory/', got:"
  printf '%s\n' "${created:-(none)}" >&2
fi

echo
if [ "$fail" -eq 0 ]; then
  echo "OK: all migrate memory-protocol checks passed."
else
  echo "FAILED: one or more migrate memory-protocol checks failed." >&2
  exit 1
fi
