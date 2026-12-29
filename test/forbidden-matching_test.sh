#!/usr/bin/env bash
# Exercises the forbidden-license matching in both validators.
#
# The steps under test are extracted from the shipped action.yml rather than
# restated here: a copy would keep passing after the action it claims to cover
# had changed. Extraction means this test fails loudly if a step is renamed,
# which is the correct outcome — it can no longer prove anything.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

pass=0
fail=0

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

# check runs the deciding step for one (found, forbidden) pair and compares the
# two outputs a caller sees.
check() { # desc found forbidden want_found want_details
  : > "$GITHUB_OUTPUT"
  LICENSES_FOUND="$2" FORBIDDEN_LICENSES="$3" run_step "$work/$action.check.sh" > /dev/null
  expect "$1" "$(sed -n 's/^forbidden_found=//p; s/^forbidden_details=/|/p' "$GITHUB_OUTPUT" | tr -d '\n')" "$4|$5"
}

for action in go-license-validator npm-license-validator; do
  echo "== $action"
  export GITHUB_ACTION_PATH="$repo_root/$action"
  export GITHUB_OUTPUT="$work/$action.output" GITHUB_STEP_SUMMARY="$work/$action.summary"
  export SBOM_FILE="$work/$action.sbom.json" OUTPUT_FILE="$work/$action.sbom.json"
  extract_step "$repo_root/$action/action.yml" extract-licenses "$work/$action.extract.sh"
  extract_step "$repo_root/$action/action.yml" check-forbidden "$work/$action.check.sh"
  extract_step "$repo_root/$action/action.yml" generate-report "$work/$action.report.sh"

  # SPDX identifiers carry a version suffix, so a family entry has to match the
  # whole family. This is the case the exact-match implementation missed: with
  # FORBIDDEN_LICENSES="GPL;AGPL" it blocked only a license literally named
  # "GPL", which no real dependency is.
  check "GPL-3.0-only is caught by GPL" '["GPL-3.0-only"]' 'GPL;AGPL' true 'GPL'
  check "AGPL-3.0 is caught by AGPL" '["AGPL-3.0"]' 'GPL;AGPL' true 'AGPL'

  # Different licenses that merely contain the same letters must not be caught
  # by a family entry — a project blocking GPL has not thereby blocked LGPL.
  check "AGPL-3.0 is not caught by GPL" '["AGPL-3.0"]' 'GPL' false ''
  check "LGPL is not caught by GPL" '["LGPL-3.0-or-later"]' 'GPL;AGPL' false ''
  check "LGPL is caught when listed" '["LGPL-3.0-or-later"]' 'LGPL' true 'LGPL'

  # A combined license is forbidden if no choice is left without a forbidden
  # part. All entries count together: two forbidden choices are no way out.
  check "AND needs every part" '["Apache-2.0 AND GPL-2.0"]' 'GPL' true 'GPL'
  check "OR is a free choice" '["(MIT OR GPL-3.0-or-later)"]' 'GPL;AGPL' false ''
  check "OR with only forbidden choices is caught" '["GPL-2.0 OR AGPL-3.0"]' 'GPL;AGPL' true 'GPL, AGPL'
  check "AND binds stronger than OR" '["MIT OR Apache-2.0 AND GPL-2.0"]' 'GPL' false ''
  check "parentheses come first" '["(MIT OR Apache-2.0) AND GPL-2.0"]' 'GPL' true 'GPL'
  check "only the forbidding entry is reported" '["GPL-2.0 AND (MIT OR AGPL-3.0)"]' 'GPL;AGPL' true 'GPL'
  check "WITH exception matches the base" '["GPL-2.0-or-later WITH GCC-exception-3.1"]' 'GPL' true 'GPL'
  check "an exception can be one of two choices" '["GPL-2.0 WITH GCC-exception-3.1 OR MIT"]' 'GPL' false ''
  check "lower case operators work" '["mit or gpl-2.0"]' 'GPL' false ''
  # Text that is no expression offers no choice that could be relied on.
  check "every word of a free text counts" '["GPL-3.0 (see COPYING)"]' 'GPL' true 'GPL'
  check "a broken expression counts as text" '["(MIT OR GPL-3.0"]' 'GPL' true 'GPL'
  check "a free text without a match passes" '["SEE LICENSE IN LICENSE.md"]' 'GPL' false ''

  # The identifiers the README documents must keep working, including against
  # the modern -only / -or-later spellings they predate.
  check "exact documented id works" '["GPL-3.0"]' 'GPL-3.0' true 'GPL-3.0'
  check "documented id matches -only form" '["GPL-3.0-only"]' 'GPL-3.0' true 'GPL-3.0'

  # cyclonedx-gomod reports golangci-lint, for example, with this spelling.
  check "deprecated_ spelling is caught" '["deprecated_GPL-3.0+"]' 'GPL' true 'GPL'
  check "deprecated_ LGPL is not caught by GPL" '["deprecated_LGPL-3.0+"]' 'GPL;AGPL' false ''

  check "permissive set passes" '["MIT","Apache-2.0","BSD-3-Clause"]' 'GPL;AGPL' false ''
  check "empty found list passes" '[]' 'GPL;AGPL' false ''
  check "matching is case-insensitive" '["gpl-3.0-only"]' 'GPL' true 'GPL'
  check "every matched family is reported" '["GPL-2.0","AGPL-3.0"]' 'GPL;AGPL' true 'GPL, AGPL'

  # A failing check must fail the step. Reporting "nothing forbidden" would let
  # the build pass without a check. The first input makes jq stop with an error
  # (a number is no license), the second cannot be parsed, the third is missing.
  for broken in '[5]' '["MIT"' ''; do
    : > "$GITHUB_OUTPUT"
    status=0
    LICENSES_FOUND="$broken" FORBIDDEN_LICENSES='GPL' run_step "$work/$action.check.sh" > /dev/null 2>&1 || status=$?
    expect "check stops on unusable input '$broken'" "$status|$(grep -c forbidden_found "$GITHUB_OUTPUT" || true)" '1|0'
  done

  echo '{"components":["a"]}' > "$SBOM_FILE"
  : > "$GITHUB_OUTPUT"
  status=0
  run_step "$work/$action.extract.sh" > /dev/null 2>&1 || status=$?
  expect "extraction stops on an SBOM it cannot read" "$status|$(grep -c licenses_found "$GITHUB_OUTPUT" || true)" '1|0'

  # cyclonedx-npm states a combined license as "expression", not as a license.
  echo '{"components":[{"name":"a","licenses":[{"expression":"(MIT OR GPL-3.0)"}]},{"name":"b","evidence":{"licenses":[{"license":{"name":"Custom"}}]}},{"name":"c"}]}' > "$SBOM_FILE"
  : > "$GITHUB_OUTPUT"
  run_step "$work/$action.extract.sh" > /dev/null
  expect "expressions and names are read" "$(sed -n 's/^licenses_found=//p' "$GITHUB_OUTPUT")" '["(MIT OR GPL-3.0)","Custom"]'

  # The table names the components behind a match, one row each.
  python3 - "$action" "$SBOM_FILE" <<'PY'
import json, sys

action, out = sys.argv[1:3]
found = {
    "lib-only": ["GPL-3.0-only"],
    "lib-exact": ["GPL"],
    "lib-two": ["AGPL-3.0", "MIT", "GPL-2.0-or-later"],
    "lib-both": ["MIT AND GPL-2.0"],
    "lib-choice": ["MIT OR GPL-2.0"],
    "lib-lesser": ["LGPL-3.0"],
    "lib-mit": ["MIT"],
}
components = []
for name, ids in found.items():
    licenses = [{"expression": i} if " " in i else {"license": {"id": i}} for i in ids]
    key = {"licenses": licenses} if action.startswith("npm") else {"evidence": {"licenses": licenses}}
    components.append({"name": name, **key})
json.dump({"bomFormat": "CycloneDX", "components": components}, open(out, "w"))
PY
  : > "$GITHUB_STEP_SUMMARY"
  FORBIDDEN_FOUND=true FORBIDDEN_DETAILS='GPL, AGPL' FORBIDDEN_LIST='GPL;AGPL' LICENSES_FOUND='[]' \
    COMPONENTS_WITH_LICENSES=7 TOTAL_COMPONENTS=7 WORKING_DIRECTORY=. \
    run_step "$work/$action.report.sh" > /dev/null
  expect "report shows every license of a component" \
    "$(grep -c '^| lib-two | AGPL-3.0, MIT, GPL-2.0-or-later |$' "$GITHUB_STEP_SUMMARY")" '1'
  expect "report lists the components behind a family match" \
    "$(sed -n '/| Component | Forbidden License |/,/^$/p' "$GITHUB_STEP_SUMMARY" | grep '^| lib' | tr '\n' ' ')" \
    '| lib-only | GPL-3.0-only | | lib-exact | GPL | | lib-two | AGPL-3.0, GPL-2.0-or-later | | lib-both | MIT AND GPL-2.0 | '
done

echo
echo "passed=$pass failed=$fail"
[[ "$fail" -eq 0 ]]
