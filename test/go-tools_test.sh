#!/usr/bin/env bash
# Exercises the step of the Go validator that leaves developer tools out.
#
# It runs the shipped step on small modules and then asks `go mod why`, because
# cyclonedx-gomod uses that command to decide which modules go into the SBOM.
# All modules are local, so nothing is downloaded.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

export GITHUB_OUTPUT="$work/output" RUNNER_TEMP="$work" GOPROXY=off GOWORK="" GOFLAGS=""

pass=0
fail=0

expect() { # desc got want
  if [[ "$2" == "$3" ]]; then
    pass=$((pass + 1))
    echo "  PASS  $1"
  else
    fail=$((fail + 1))
    echo "  FAIL  $1 -> got '$2', want '$3'"
  fi
}

python3 - "$repo_root/go-license-validator/action.yml" "$work/scope.sh" <<'PY'
import sys

action, out = sys.argv[1:3]
lines = open(action).read().split("\n")
i = lines.index("      run: |", lines.index("      id: scope")) + 1
block = []
while i < len(lines) and (not lines[i].strip() or lines[i].startswith(" " * 8)):
    block.append(lines[i][8:])
    i += 1
open(out, "w").write("\n".join(block) + "\n")
PY

# write_module creates a module that ships lib and, with a second argument, uses
# tool as a developer tool. tool needs toolonly, and both need shared.
write_module() {
  local dir="$1" with_tool="${2:-}" name
  for name in lib tool toolonly shared; do
    mkdir -p "$dir/$name"
    printf 'module example.com/%s\n\ngo 1.24\n' "$name" > "$dir/$name/go.mod"
  done
  printf 'package shared\n' > "$dir/shared/shared.go"
  printf 'package toolonly\n' > "$dir/toolonly/toolonly.go"
  printf 'package lib\n\nimport _ "example.com/shared"\n' > "$dir/lib/lib.go"
  printf 'package main\n\nimport (\n\t_ "example.com/shared"\n\t_ "example.com/toolonly"\n)\n\nfunc main() {}\n' > "$dir/tool/main.go"
  printf 'package main\n\nimport _ "example.com/lib"\n\nfunc main() {}\n' > "$dir/main.go"
  {
    printf 'module example.com/app\n\ngo 1.24\n\n'
    [[ -z "$with_tool" ]] || printf 'tool example.com/tool\n\n'
    for name in lib tool toolonly shared; do
      printf 'require example.com/%s v0.0.0\n' "$name"
      printf 'replace example.com/%s => ./%s\n' "$name" "$name"
    done
  } > "$dir/go.mod"
}

# needed runs the step for a module and lists what go then sees as needed.
needed() { # dir include_dev_dependencies
  : > "$GITHUB_OUTPUT"
  WORKING_DIRECTORY="$1" INCLUDE_DEV_DEPENDENCIES="$2" \
    bash --noprofile --norc -eo pipefail "$work/scope.sh" > "$work/log"
  local flags name result=""
  flags="$(sed -n 's/^go_flags=//p' "$GITHUB_OUTPUT")"
  for name in lib shared tool toolonly; do
    (cd "$1" && GOFLAGS="$flags" go mod why -m -vendor "example.com/$name") > "$work/why"
    grep -q '(main module does not need' "$work/why" || result+="$name "
  done
  echo "$result"
}

write_module "$work/app" with-tool
command cp "$work/app/go.mod" "$work/before"
expect "tools and what only they need are left out" "$(needed "$work/app" false)" 'lib shared '
expect "the step names the tool" "$(cat "$work/log")" 'Not checked, developer tool: example.com/tool'
expect "go.mod itself is unchanged" "$(cmp "$work/before" "$work/app/go.mod" && echo same)" 'same'
expect "tools are checked on request" "$(needed "$work/app" true)" 'lib shared tool toolonly '

GOFLAGS=-trimpath needed "$work/app" false > /dev/null
expect "flags that are already set stay" "$(sed -n "s/^go_flags=\(-trimpath '-modfile=\).*/\1/p" "$GITHUB_OUTPUT")" "-trimpath '-modfile="

write_module "$work/plain"
expect "without tools the needed modules are the same" "$(needed "$work/plain" false)" 'lib shared '
expect "without tools no flags are set" "$(cat "$GITHUB_OUTPUT")" 'go_flags='

write_module "$work/space" with-tool
printf 'go 1.24\n\nuse .\n' > "$work/space/go.work"
: > "$GITHUB_OUTPUT"
WORKING_DIRECTORY="$work/space" INCLUDE_DEV_DEPENDENCIES=false \
  bash --noprofile --norc -eo pipefail "$work/scope.sh" > "$work/log"
expect "a workspace keeps the tools and says so" \
  "$(grep -c '^::warning::' "$work/log")|$(sed -n 's/^go_flags=//p' "$GITHUB_OUTPUT")" '1|'

echo
echo "passed=$pass failed=$fail"
[[ "$fail" -eq 0 ]]
