#!/usr/bin/env bash
# Exercises the forbidden-license matching in both validators.
#
# The block under test is extracted from the shipped action.yml rather than
# restated here: a copy would keep passing after the action it claims to cover
# had changed. Extraction means this test fails loudly if the block is renamed
# or reshaped, which is the correct outcome — it can no longer prove anything.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

pass=0
fail=0

# extract_block pulls the matching loop out of an action.yml and de-indents it
# to column 0 so it can be sourced as a standalone script.
extract_block() {
  local action="$1" out="$2"
  python3 - "$action" "$out" <<'PY'
import sys

action, out = sys.argv[1], sys.argv[2]
s = open(action).read()
start = s.index('        if [[ "$LICENSES_FOUND" != "[]"')
end = s.index('        echo "forbidden_found=', start)
block = s[start:end]
block = "\n".join(l[8:] if l.startswith("        ") else l for l in block.split("\n"))
open(out, "w").write(block)
PY
}

# extract_step pulls the whole run block of one step out of an action.yml, so it
# can run the way the runner runs it.
extract_step() {
  local action="$1" id="$2" out="$3"
  python3 - "$action" "$id" "$out" <<'PY'
import sys

action, step, out = sys.argv[1:4]
lines = open(action).read().split("\n")
i = lines.index(f"      id: {step}")
i = lines.index("      run: |", i) + 1
block = []
while i < len(lines) and (not lines[i].strip() or lines[i].startswith(" " * 8)):
    block.append(lines[i][8:])
    i += 1
open(out, "w").write("\n".join(block) + "\n")
PY
}

# run_step runs an extracted step with the shell options of a composite action.
run_step() {
  bash --noprofile --norc -eo pipefail "$1"
}

expect() { # desc got want
  if [[ "$2" == "$3" ]]; then
    pass=$((pass + 1))
    echo "  PASS  $1"
  else
    fail=$((fail + 1))
    echo "  FAIL  $1 -> got '$2', want '$3'"
  fi
}

# run_case evaluates the extracted block for one (found, forbidden) pair and
# echoes the two outputs the action derives from it.
#
# The variables below look unused here because the block that reads and writes
# them is sourced at runtime, so shellcheck cannot see the use.
# shellcheck disable=SC2034
run_case() {
  local block="$1"
  LICENSES_FOUND="$2"
  FORBIDDEN_LICENSES="$3"
  local FORBIDDEN_ARRAY FORBIDDEN_FOUND FORBIDDEN_DETAILS FORBIDDEN_LIST
  IFS=';' read -ra FORBIDDEN_ARRAY <<< "$FORBIDDEN_LICENSES"
  FORBIDDEN_FOUND=false
  FORBIDDEN_DETAILS=""
  FORBIDDEN_LIST=""
  # shellcheck source=/dev/null
  source "$block"
  echo "$FORBIDDEN_FOUND|$FORBIDDEN_DETAILS"
}

check() { # block desc found forbidden want_found want_details
  local block="$1" desc="$2" got
  got="$(run_case "$block" "$3" "$4")"
  if [[ "$got" == "$5|$6" ]]; then
    pass=$((pass + 1))
    echo "  PASS  $desc"
  else
    fail=$((fail + 1))
    echo "  FAIL  $desc -> got '$got', want '$5|$6'"
  fi
}

for action in go-license-validator npm-license-validator; do
  echo "== $action"
  block="$work/$action.sh"
  mkdir -p "$(dirname "$block")"
  extract_block "$repo_root/$action/action.yml" "$block"
  export GITHUB_ACTION_PATH="$repo_root/$action"

  # SPDX identifiers carry a version suffix, so a family entry has to match the
  # whole family. This is the case the exact-match implementation missed: with
  # FORBIDDEN_LICENSES="GPL;AGPL" it blocked only a license literally named
  # "GPL", which no real dependency is.
  check "$block" "GPL-3.0-only is caught by GPL" '["GPL-3.0-only"]' 'GPL;AGPL' true 'GPL'
  check "$block" "AGPL-3.0 is caught by AGPL" '["AGPL-3.0"]' 'GPL;AGPL' true 'AGPL'

  # Different licenses that merely contain the same letters must not be caught
  # by a family entry — a project blocking GPL has not thereby blocked LGPL.
  check "$block" "AGPL-3.0 is not caught by GPL" '["AGPL-3.0"]' 'GPL' false ''
  check "$block" "LGPL is not caught by GPL" '["LGPL-3.0-or-later"]' 'GPL;AGPL' false ''
  check "$block" "LGPL is caught when listed" '["LGPL-3.0-or-later"]' 'LGPL' true 'LGPL'

  # A found value is an SPDX expression; a forbidden identifier inside a
  # composite is still present in the dependency tree.
  check "$block" "composite AND is split" '["Apache-2.0 AND GPL-2.0"]' 'GPL' true 'GPL'
  check "$block" "composite OR is split" '["BSD-3-Clause OR GPL-2.0-or-later"]' 'GPL' true 'GPL'
  check "$block" "WITH exception matches the base" '["GPL-2.0-or-later WITH GCC-exception-3.1"]' 'GPL' true 'GPL'

  # The identifiers the README documents must keep working, including against
  # the modern -only / -or-later spellings they predate.
  check "$block" "exact documented id works" '["GPL-3.0"]' 'GPL-3.0' true 'GPL-3.0'
  check "$block" "documented id matches -only form" '["GPL-3.0-only"]' 'GPL-3.0' true 'GPL-3.0'

  # cyclonedx-gomod reports golangci-lint, for example, with this spelling.
  check "$block" "deprecated_ spelling is caught" '["deprecated_GPL-3.0+"]' 'GPL' true 'GPL'
  check "$block" "deprecated_ LGPL is not caught by GPL" '["deprecated_LGPL-3.0+"]' 'GPL;AGPL' false ''

  check "$block" "permissive set passes" '["MIT","Apache-2.0","BSD-3-Clause"]' 'GPL;AGPL' false ''
  check "$block" "empty found list passes" '[]' 'GPL;AGPL' false ''
  check "$block" "matching is case-insensitive" '["gpl-3.0-only"]' 'GPL' true 'GPL'
  check "$block" "every matched family is reported" '["GPL-2.0","AGPL-3.0"]' 'GPL;AGPL' true 'GPL, AGPL'

  export GITHUB_OUTPUT="$work/$action.output" GITHUB_STEP_SUMMARY="$work/$action.summary"
  export SBOM_FILE="$work/$action.sbom.json" OUTPUT_FILE="$work/$action.sbom.json"
  extract_step "$repo_root/$action/action.yml" extract-licenses "$work/$action.extract.sh"
  extract_step "$repo_root/$action/action.yml" check-forbidden "$work/$action.check.sh"
  extract_step "$repo_root/$action/action.yml" generate-report "$work/$action.report.sh"

  # A failing check must fail the step. Reporting "nothing forbidden" would let
  # the build pass without a check. The first input makes jq stop with an error
  # (a number is no license), the second cannot be parsed.
  for broken in '[5]' '["MIT"'; do
    : > "$GITHUB_OUTPUT"
    status=0
    LICENSES_FOUND="$broken" FORBIDDEN_LICENSES='GPL' run_step "$work/$action.check.sh" > /dev/null 2>&1 || status=$?
    expect "check stops on unusable input $broken" "$status|$(grep -c forbidden_found "$GITHUB_OUTPUT" || true)" '1|0'
  done

  echo '{"components":["a"]}' > "$SBOM_FILE"
  : > "$GITHUB_OUTPUT"
  status=0
  run_step "$work/$action.extract.sh" > /dev/null 2>&1 || status=$?
  expect "extraction stops on an SBOM it cannot read" "$status|$(grep -c licenses_found "$GITHUB_OUTPUT" || true)" '1|0'

  # The table names the components behind a family match, one row each.
  python3 - "$action" "$SBOM_FILE" <<'PY'
import json, sys

action, out = sys.argv[1:3]
found = {
    "lib-only": ["GPL-3.0-only"],
    "lib-exact": ["GPL"],
    "lib-two": ["AGPL-3.0", "MIT", "GPL-2.0-or-later"],
    "lib-lesser": ["LGPL-3.0"],
    "lib-mit": ["MIT"],
}
components = []
for name, ids in found.items():
    licenses = [{"license": {"id": i}} for i in ids]
    key = {"licenses": licenses} if action.startswith("npm") else {"evidence": {"licenses": licenses}}
    components.append({"name": name, **key})
json.dump({"bomFormat": "CycloneDX", "components": components}, open(out, "w"))
PY
  : > "$GITHUB_STEP_SUMMARY"
  FORBIDDEN_FOUND=true FORBIDDEN_DETAILS='GPL, AGPL' FORBIDDEN_LIST='GPL;AGPL' LICENSES_FOUND='[]' \
    COMPONENTS_WITH_LICENSES=5 TOTAL_COMPONENTS=5 WORKING_DIRECTORY=. \
    run_step "$work/$action.report.sh" > /dev/null
  expect "report lists the components behind a family match" \
    "$(sed -n '/| Component | Forbidden License |/,/^$/p' "$GITHUB_STEP_SUMMARY" | grep '^| lib' | tr '\n' ' ')" \
    '| lib-only | GPL-3.0-only | | lib-exact | GPL | | lib-two | AGPL-3.0, GPL-2.0-or-later | '
done

echo
echo "passed=$pass failed=$fail"
[[ "$fail" -eq 0 ]]
