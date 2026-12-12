#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
fixture=$(mktemp -d "${TMPDIR:-/tmp}/develop-tools-action-tests.XXXXXXXX")
cleanup() {
  rm -f "$fixture/action/resolve" "$fixture/install.sh" "$fixture/github-path" "$fixture/failure.log"
  rm -f "$fixture/plan.sh" "$fixture/manifest.json" "$fixture/plan-output" "$fixture/plan.log"
  rm -f "$fixture/platform-cases" "$fixture/bun-cases"
  rm -f "$fixture/repo-check.sh" "$fixture/platform-check-argv" "$fixture/repo-check-argv"
  rm -f "$fixture/workspaces.sh" "$fixture/step-output" "$fixture/step-env" "$fixture/each-workspace"
  rm -f "$fixture/old-python/python3"
  rmdir "$fixture/old-python" 2>/dev/null || true
  rm -f "$fixture/bin/cargo" "$fixture/checks.sh" "$fixture/platform-cargo-checks" \
    "$fixture/checks.log" "$fixture/cargo-calls" "$fixture/previous-target" "$fixture/pin-runs"
  rmdir "$fixture/bin" 2>/dev/null || true
  rm -f "$fixture/external-build/keep"
  rmdir "$fixture/external-build" 2>/dev/null || true
  rm -f "$fixture/visited" "$fixture/bun.sh" "$fixture/bun-output" "$fixture/bun.log"
  rm -f "$fixture/workspace/.config/develop-tools.json" "$fixture/workspace/.develop-tools.json"
  rmdir "$fixture/workspace/.config" 2>/dev/null || true
  rmdir "$fixture/workspace/packages/cli" "$fixture/workspace/packages" "$fixture/workspace/tools" 2>/dev/null || true
  rmdir -- "$fixture/workspace/-n" "$fixture/workspace/-" 2>/dev/null || true
  rmdir "$fixture/action" "$fixture/workspace" "$fixture/cache" "$fixture"
}
trap cleanup EXIT
mkdir -p "$fixture/action" "$fixture/workspace" "$fixture/cache"
# The composite step must expose the automatic read-scoped token to its resolver.
grep -Fqx '        GITHUB_TOKEN: ${{ github.token }}' "$root/action.yml" || {
  echo 'FAIL: resolver token wiring is missing' >&2
  exit 1
}
if grep -Eq '^inputs:|^[[:space:]]+token:' "$root/action.yml"; then
  echo 'FAIL: action must not require a token input' >&2
  exit 1
fi
RESOLVER_UNDER_TEST="$root/resolve" TEST_SHELL=/bin/sh sh "$root/tests/resolve.sh"
awk '
  /^      run: \|$/ { reading = 1; next }
  reading && /^        / { sub(/^        /, ""); print; next }
  reading { exit }
' "$root/action.yml" > "$fixture/install.sh"
[[ -s "$fixture/install.sh" ]]
bash -n "$fixture/install.sh"
cat > "$fixture/action/resolve" <<'MOCK'
#!/bin/sh
[ "$#" -eq 2 ] && [ "$1" = bin-dir ] && [ "$2" = ci ] || exit 2
printf '%s\n' "$TEST_BIN_DIR"
MOCK
chmod +x "$fixture/action/resolve"
export GITHUB_WORKSPACE="$fixture/workspace" GITHUB_PATH="$fixture/github-path"
export DEVELOP_TOOLS_ACTION_PATH="$fixture/action" XDG_CACHE_HOME="$fixture/cache"
export TEST_BIN_DIR="$fixture/custom bin"
bash "$fixture/install.sh"
[[ $(cat "$GITHUB_PATH") == "$TEST_BIN_DIR" ]]
echo 'PASS: resolver bin-dir output is added to PATH'
: > "$GITHUB_PATH"
if DEVELOP_TOOLS_ACTION_PATH="$fixture/missing" bash "$fixture/install.sh" > "$fixture/failure.log" 2>&1; then
  echo 'FAIL: missing resolver succeeded' >&2
  exit 1
fi
[[ ! -s "$GITHUB_PATH" ]]
echo 'PASS: missing resolver fails before PATH update'

# The plan tests do not use the resolver cache; tool shims must not write into the fixture.
unset XDG_CACHE_HOME
workflow="$root/.github/workflows/platform-check.yml"
cases="$root/tests/fixtures/platform-declarations.json"
# plan step の run block を取り出す。reusable workflow は呼び元を checkout するので script は workflow に直接書く。
awk '
  /^      - name: Plan platforms$/ { step = 1; next }
  step && /^        run: \|$/ { reading = 1; next }
  reading && (/^          / || /^$/) { sub(/^          /, ""); print; next }
  reading { exit }
' "$workflow" > "$fixture/plan.sh"
[[ -s "$fixture/plan.sh" ]]
bash -n "$fixture/plan.sh"
# Read the fixture once. Repeated jq startup (especially through a tool shim) used to
# dominate this suite. NUL delimiters preserve empty fields and multiline contents.
jq -j '.cases[] | .name, "\u0000", (.manifest | tojson), "\u0000",
  (.expect.error // false | tostring), "\u0000", (.expect.platforms | tojson), "\u0000",
  (.expect | has("check") | tostring), "\u0000", (.expect.check | tojson), "\u0000"' \
  "$cases" > "$fixture/platform-cases"
count=0
while IFS= read -r -d '' name && IFS= read -r -d '' manifest &&
  IFS= read -r -d '' error && IFS= read -r -d '' expected_platforms &&
  IFS= read -r -d '' has_check && IFS= read -r -d '' expected_check; do
  count=$((count + 1))
  printf '%s\n' "$manifest" > "$fixture/manifest.json"
  : > "$fixture/plan-output"
  if MANIFEST="$fixture/manifest.json" GITHUB_OUTPUT="$fixture/plan-output" bash "$fixture/plan.sh" > "$fixture/plan.log" 2>&1; then
    if [[ $error == true ]]; then
      echo "FAIL: $name was accepted" >&2
      exit 1
    fi
    include=$(sed -n 's/^include=//p' "$fixture/plan-output")
    [[ $(jq -c '[.[].os]' <<< "$include") == "$expected_platforms" ]] || { echo "FAIL: $name matrix $include" >&2; exit 1; }
    jq -e 'all(.[]; .runner == {linux: "ubuntu-latest", macos: "macos-latest", windows: "windows-latest"}[.os])' <<< "$include" > /dev/null \
      || { echo "FAIL: $name runner $include" >&2; exit 1; }
    check=$(sed -n 's/^check=//p' "$fixture/plan-output")
    jq -e 'type == "object"' <<< "$check" > /dev/null
    if [[ $has_check == true ]]; then
      jq -e --argjson expected "$expected_check" '. == $expected' <<< "$check" > /dev/null \
        || { echo "FAIL: $name check $check" >&2; exit 1; }
    fi
  elif [[ $error != true ]]; then
    cat "$fixture/plan.log" >&2
    echo "FAIL: $name was refused" >&2
    exit 1
  fi
done < "$fixture/platform-cases"
[[ $count -gt 0 ]]
echo "PASS: plan matches $count platform declarations"

# Default manifest discovery: new-only, legacy-only, and both.
valid_manifest='{"platforms":["linux"],"release":{"preflightWorkflow":"release-platform-preflight.yml"}}'
mkdir -p "$fixture/workspace/.config"

# 1. New location only (.config/develop-tools.json)
printf '%s\n' "$valid_manifest" > "$fixture/workspace/.config/develop-tools.json"
rm -f "$fixture/workspace/.develop-tools.json"
: > "$fixture/plan-output"
if (cd "$fixture/workspace" && GITHUB_OUTPUT="$fixture/plan-output" bash "$fixture/plan.sh" > "$fixture/plan.log" 2>&1); then
  include=$(sed -n 's/^include=//p' "$fixture/plan-output")
  [[ $(jq -c '[.[].os]' <<< "$include") == '["linux"]' ]] || { echo "FAIL: default lookup new-only matrix $include" >&2; exit 1; }
else
  cat "$fixture/plan.log" >&2
  echo "FAIL: default lookup new-only failed" >&2
  exit 1
fi
echo 'PASS: default lookup accepts .config/develop-tools.json only'

# 2. Legacy location only (.develop-tools.json) is the old place and must fail.
rm -f "$fixture/workspace/.config/develop-tools.json"
printf '%s\n' "$valid_manifest" > "$fixture/workspace/.develop-tools.json"
: > "$fixture/plan-output"
if (cd "$fixture/workspace" && GITHUB_OUTPUT="$fixture/plan-output" bash "$fixture/plan.sh" > "$fixture/plan.log" 2>&1); then
  echo "FAIL: default lookup legacy-only unexpectedly passed" >&2
  exit 1
fi
grep -Fq '旧い置き場です' "$fixture/plan.log" || { echo "FAIL: legacy-only error missing 旧い置き場です: $(cat "$fixture/plan.log")" >&2; exit 1; }
grep -Fq '.config/develop-tools.json' "$fixture/plan.log" || { echo "FAIL: legacy-only error missing new path: $(cat "$fixture/plan.log")" >&2; exit 1; }
echo 'PASS: default lookup rejects .develop-tools.json only'

# 3. Both locations exist
printf '%s\n' "$valid_manifest" > "$fixture/workspace/.config/develop-tools.json"
printf '%s\n' "$valid_manifest" > "$fixture/workspace/.develop-tools.json"
: > "$fixture/plan-output"
if (cd "$fixture/workspace" && GITHUB_OUTPUT="$fixture/plan-output" bash "$fixture/plan.sh" > "$fixture/plan.log" 2>&1); then
  echo "FAIL: default lookup with both manifests unexpectedly passed" >&2
  exit 1
fi
grep -Fq '.config/develop-tools.json' "$fixture/plan.log" || { echo "FAIL: missing .config path in error: $(cat "$fixture/plan.log")" >&2; exit 1; }
grep -Fq '.develop-tools.json' "$fixture/plan.log" || { echo "FAIL: missing .develop-tools path in error: $(cat "$fixture/plan.log")" >&2; exit 1; }
echo 'PASS: default lookup rejects both manifests naming both paths'

rm -f "$fixture/workspace/.config/develop-tools.json" "$fixture/workspace/.develop-tools.json"
rmdir "$fixture/workspace/.config" 2>/dev/null || true
# shellcheck disable=SC2016 # the workflow expression is matched literally
grep -Fqx '    name: platform (${{ matrix.os }})' "$workflow"
grep -Fqx "    if: needs.plan.outputs.include != '[]'" "$workflow"
grep -Fqx '      fail-fast: false' "$workflow"
grep -Fqx '        shell: bash' "$workflow"
grep -Eq '^  group: platform-check-' "$workflow"
if grep -Fq 'github.workflow' "$workflow"; then
  echo 'FAIL: concurrency must not use github.workflow' >&2
  exit 1
fi
echo 'PASS: job name, fail-fast, shell and concurrency contract'
# No Cargo step may select only one of the declared workspaces.
if grep -Eq 'working-directory: \$\{\{ env\.CARGO_WORKSPACE \}\}' "$workflow"; then
  echo 'FAIL: a Cargo step runs in one workspace only' >&2
  exit 1
fi
echo 'PASS: Cargo steps do not select a single workspace'

# Run the Cargo workspaces step itself: the list must survive the multiline file format and the
# helper must run a command in every workspace in order, stopping at the first failure.
awk '
  /^      - name: Cargo workspaces$/ { step = 1; next }
  step && /^        run: \|$/ { reading = 1; next }
  reading && (/^          / || /^$/) { sub(/^          /, ""); print; next }
  reading { exit }
' "$workflow" > "$fixture/workspaces.sh"
[[ -s "$fixture/workspaces.sh" ]]
mkdir -p "$fixture/workspace/tools" "$fixture/workspace/packages/cli"
: > "$fixture/step-output"
: > "$fixture/step-env"
(cd "$fixture/workspace" && RUNNER_OS=Linux CHECK='{"cargoWorkspaces":["tools","packages/cli"]}' RUNNER_TEMP="$fixture" \
  GITHUB_OUTPUT="$fixture/step-output" GITHUB_ENV="$fixture/step-env" bash -e "$fixture/workspaces.sh")
# Read a multiline value the way the runner does: from "<name><<<delimiter>" to the delimiter line.
multiline() {
  awk -v name="$1" '
    !reading && index($0, name "<<") == 1 { delimiter = substr($0, length(name) + 3); reading = 1; next }
    reading && $0 == delimiter { found = 1; exit }
    reading { print }
    END { if (!found) exit 1 }
  ' "$2"
}
[[ $(multiline list "$fixture/step-output") == $'tools\npackages/cli' ]] || { echo 'FAIL: workspace list output' >&2; exit 1; }
[[ $(multiline CARGO_WORKSPACES "$fixture/step-env") == $'tools\npackages/cli' ]] || { echo 'FAIL: workspace list env' >&2; exit 1; }
[[ $(sed -n 's/^EACH_WORKSPACE=//p' "$fixture/step-env") == "$fixture/each-workspace" ]]
# shellcheck disable=SC2016 # the helper expands the variable
(cd "$fixture/workspace" && CARGO_WORKSPACES=$'tools\npackages/cli' "$fixture/each-workspace" \
  bash -c 'basename "$PWD" >> "$0"' "$fixture/visited")
[[ $(cat "$fixture/visited") == $'tools\ncli' ]] || { echo 'FAIL: helper did not visit every workspace' >&2; exit 1; }
: > "$fixture/visited"
# shellcheck disable=SC2016 # the helper expands the variable
if (cd "$fixture/workspace" && CARGO_WORKSPACES=$'tools\npackages/cli' "$fixture/each-workspace" \
  bash -c 'basename "$PWD" >> "$0"; false' "$fixture/visited"); then
  echo 'FAIL: helper hid a failing workspace' >&2
  exit 1
fi
[[ $(cat "$fixture/visited") == tools ]] || { echo 'FAIL: helper went on after a failure' >&2; exit 1; }
# A workspace the plan accepts may start with '-': cd must not read it as an option or OLDPWD.
mkdir -p -- "$fixture/workspace/-n" "$fixture/workspace/-"
: > "$fixture/visited"
# shellcheck disable=SC2016 # the helper expands the variable
(cd "$fixture/workspace" && CARGO_WORKSPACES=$'-n\n-' "$fixture/each-workspace" \
  bash -c 'basename -- "$PWD" >> "$0"' "$fixture/visited") || true
[[ $(cat "$fixture/visited") == $'-n\n-' ]] || { echo 'FAIL: helper did not enter a workspace starting with -' >&2; exit 1; }
echo 'PASS: workspace list step and each-workspace helper'

# Run the reusable workflow's Cargo checks with two workspaces. The Cargo shim models
# a runner that can hold only one workspace's build output at a time.
awk '
  /^      - name: Cargo checks$/ { step = 1; next }
  step && /^        run: \|$/ { reading = 1; next }
  reading && (/^          / || /^$/) { sub(/^          /, ""); print; next }
  reading { exit }
' "$workflow" > "$fixture/checks.sh"
mkdir "$fixture/bin"
cat > "$fixture/bin/cargo" <<'MOCK'
#!/usr/bin/env bash
set -euo pipefail
printf '%s %s\n' "${PWD##*/}" "$*" >> "$TEST_FIXTURE/cargo-calls"
if [[ ${CARGO_TARGET_DIR:-} == caller-target ]]; then
  [[ ${CARGO_BUILD_BUILD_DIR:-} == caller-build && $1 != clean ]]
  [[ $* != *--run-ignored* ]]
  exit 0
fi
if [[ -n ${CARGO_TARGET_DIR+x} || -n ${CARGO_BUILD_BUILD_DIR+x} ]]; then
  echo 'FAIL: nested Cargo commands inherit the workspace target or build directory' >&2
  exit 44
fi
target_dir="$(pwd -P)/target"
case "$1" in
  metadata)
    jq -nc --arg target "$target_dir" --arg build "${MOCK_BUILD_DIR:-$target_dir}" \
      '{target_directory: $target, build_directory: $build}'
    ;;
  clippy)
    if [[ -f "$TEST_FIXTURE/previous-target" ]]; then
      [[ ! -e $(cat "$TEST_FIXTURE/previous-target") ]] || exit 24
    fi
    [[ ! -e "$target_dir" && ! -L "$target_dir" ]]
    printf '%s\n' "$target_dir" > "$TEST_FIXTURE/previous-target"
    mkdir -p "$target_dir/debug"
    cat > "$target_dir/debug/pin-fixture" <<'PIN'
#!/usr/bin/env bash
printf '%s\n' "${PWD##*/}" >> "$TEST_FIXTURE/pin-runs"
PIN
    chmod +x "$target_dir/debug/pin-fixture"
    ;;
  clean)
    [[ $2 == --target-dir && $3 == "$target_dir" ]]
    rm "$target_dir/debug/pin-fixture"
    rmdir "$target_dir/debug" "$target_dir"
    ;;
  *)
    [[ -x "$target_dir/debug/pin-fixture" ]]
    if [[ ${FAIL_CHECK:-} == "$1" ]]; then exit 42; fi
    if [[ $1 == nextest && $* != *--run-ignored* ]]; then
      # The migration pins resolve their binary from the workspace's default target.
      if [[ ! -x ./target/debug/pin-fixture ]]; then
        echo 'FAIL: pin binary missing from the workspace target' >&2
        exit 43
      fi
      ./target/debug/pin-fixture
    fi
    ;;
esac
MOCK
chmod +x "$fixture/bin/cargo"
run_cargo_checks() (
  local runner_os=$1 workspaces=$2 run_ignored=${3:-}
  cd "$fixture/workspace"
  : > "$fixture/step-env"
  : > "$fixture/step-output"
  CHECK=$(jq -nc --arg workspaces "$workspaces" '{cargoWorkspaces: ($workspaces | split("\n"))}')
  RUNNER_OS="$runner_os" RUNNER_TEMP="$fixture" CHECK="$CHECK" GITHUB_OUTPUT="$fixture/step-output" \
    GITHUB_ENV="$fixture/step-env" bash -e "$fixture/workspaces.sh"
  CARGO_WORKSPACES=$(multiline CARGO_WORKSPACES "$fixture/step-env")
  EACH_WORKSPACE=$(sed -n 's/^EACH_WORKSPACE=//p' "$fixture/step-env")
  RECLAIM_TARGETS=$(sed -n 's/^reclaim-targets=//p' "$fixture/step-output")
  RUNNER_TEMP="$fixture" GITHUB_WORKSPACE="$fixture/workspace" \
    CARGO_WORKSPACES="$CARGO_WORKSPACES" EACH_WORKSPACE="$EACH_WORKSPACE" \
    RECLAIM_TARGETS="$RECLAIM_TARGETS" RUN_IGNORED="$run_ignored" TEST_FIXTURE="$fixture" \
    PATH="$fixture/bin:$PATH" bash -e "$fixture/checks.sh"
)
if [[ ! -s "$fixture/checks.sh" ]] || ! run_cargo_checks Linux $'tools\npackages/cli' 'kind(lib) | kind(bin)' > "$fixture/checks.log" 2>&1; then
  if [[ -f "$fixture/checks.log" ]]; then cat "$fixture/checks.log" >&2; fi
  echo 'FAIL: Linux platform check did not reclaim build output between workspaces' >&2
  exit 1
fi
expected_cargo_calls() {
  local workspace
  for workspace in "$@"; do
    printf '%s %s\n' "$workspace" 'metadata --no-deps --format-version 1 --locked' \
      "$workspace" 'clippy --workspace --all-targets --locked -- -D warnings' \
      "$workspace" 'build --release --workspace --bins --locked' \
      "$workspace" 'nextest run --workspace --locked --no-fail-fast' \
      "$workspace" 'nextest run --workspace --locked --no-fail-fast --run-ignored only --no-tests=pass -E kind(lib) | kind(bin)' \
      "$workspace" 'test --doc --workspace --locked'
    printf '%s clean --target-dir <workspace>/target\n' "$workspace"
  done
}
actual=$(sed -E 's| clean --target-dir .*/target$| clean --target-dir <workspace>/target|' "$fixture/cargo-calls")
[[ $actual == "$(expected_cargo_calls tools cli)" ]]
[[ ! -e $(cat "$fixture/previous-target") ]]
[[ $(cat "$fixture/pin-runs") == $'tools\ncli' ]]
echo 'PASS: both workspaces run their pin binary from the default target'
[[ $(grep -Fc 'Disk space before cleanup:' "$fixture/checks.log") == 2 ]]
[[ $(grep -Fc 'Disk space after workspace:' "$fixture/checks.log") == 2 ]]
echo 'PASS: Linux platform check reclaims build output between workspaces'
: > "$fixture/cargo-calls"
failed_status=0
FAIL_CHECK=nextest run_cargo_checks Linux $'tools\npackages/cli' > "$fixture/checks.log" 2>&1 ||
  failed_status=$?
[[ $failed_status == 42 ]]
[[ $(cut -d ' ' -f 1 "$fixture/cargo-calls" | sort -u) == tools ]]
grep -Fq 'Disk space after workspace:' "$fixture/checks.log"
failed_target=$(cat "$fixture/previous-target")
rm "$failed_target/debug/pin-fixture"
rmdir "$failed_target/debug" "$failed_target"
echo 'PASS: Linux platform check preserves a failing Cargo exit and reports disk space'
mkdir "$fixture/workspace/tools/target"
touch "$fixture/workspace/tools/target/keep"
: > "$fixture/cargo-calls"
if run_cargo_checks Linux $'tools\npackages/cli' > "$fixture/checks.log" 2>&1; then
  echo 'FAIL: platform check accepted a pre-existing target for cleanup' >&2
  exit 1
fi
grep -Fq 'requires a fresh target directory' "$fixture/checks.log"
[[ -f "$fixture/workspace/tools/target/keep" && ! -s "$fixture/cargo-calls" ]]
rm "$fixture/workspace/tools/target/keep"
rmdir "$fixture/workspace/tools/target"
echo 'PASS: Linux platform check protects pre-existing target contents'
mkdir "$fixture/external-build"
touch "$fixture/external-build/keep"
if MOCK_BUILD_DIR="$fixture/external-build" run_cargo_checks Linux $'tools\npackages/cli' > "$fixture/checks.log" 2>&1; then
  echo 'FAIL: platform check accepted an unrelated Cargo build directory' >&2
  exit 1
fi
grep -Fq 'requires Cargo to use the workspace target directory' "$fixture/checks.log"
[[ -f "$fixture/external-build/keep" && $(cat "$fixture/cargo-calls") == 'tools metadata --no-deps --format-version 1 --locked' ]]
[[ ! -e "$fixture/workspace/tools/target" ]]
: > "$fixture/cargo-calls"
echo 'PASS: Linux platform check refuses to clean a custom build directory'
ln -s "$fixture/action" "$fixture/workspace/outside"
if run_cargo_checks Linux $'outside\npackages/cli' > "$fixture/checks.log" 2>&1; then
  echo 'FAIL: platform check accepted a workspace outside the checkout' >&2
  exit 1
fi
grep -Fq 'Workspace is outside the checkout' "$fixture/checks.log"
[[ ! -e "$fixture/action/target" && ! -s "$fixture/cargo-calls" ]]
rm "$fixture/workspace/outside"
echo 'PASS: Linux cleanup is limited to workspaces inside the checkout'
: > "$fixture/cargo-calls"
# The parent platform check can export its own filter while this case has none.
RUN_IGNORED='kind(lib) | kind(bin)' CARGO_TARGET_DIR=caller-target CARGO_BUILD_BUILD_DIR=caller-build \
  run_cargo_checks Linux 'tools'
CARGO_TARGET_DIR=caller-target CARGO_BUILD_BUILD_DIR=caller-build run_cargo_checks macOS $'tools\npackages/cli'
CARGO_TARGET_DIR=caller-target CARGO_BUILD_BUILD_DIR=caller-build run_cargo_checks Windows $'tools\npackages/cli'
echo 'PASS: other platform checks retain the caller target and skip undeclared ignored tests'

# Exercise the workflow's real workspace launcher with a dependency-free crate.
cpu_cargo=$(rustup which cargo)
cpu_rustc=$(rustup which rustc)
cpu_target=$(mktemp -d "$root/target-cpu-test.XXXXXXXX")
cpu_fixture="$fixture/workspace/tools"
mkdir "$fixture/cargo-home"
cat > "$cpu_fixture/Cargo.toml" <<'MANIFEST'
[package]
name = "platform-cpu-fixture"
version = "0.1.0"
edition = "2021"
[lib]
path = "lib.rs"
MANIFEST
printf 'pub fn fixture() {}\n' > "$cpu_fixture/lib.rs"
cat > "$fixture/cargo-home/config.toml" <<'CONFIG'
[build]
rustflags = ["-C", "target-cpu=generic"]
CONFIG
cpu_cleanup() {
  CARGO_TARGET_DIR="$cpu_target" "$cpu_cargo" clean --manifest-path "$cpu_fixture/Cargo.toml" >/dev/null 2>&1
  rmdir "$cpu_target" 2>/dev/null || true
  rm -f "$cpu_fixture/Cargo.toml" "$cpu_fixture/Cargo.lock" "$cpu_fixture/lib.rs"
  rm -f "$fixture/cargo-home/config.toml" "$fixture/cargo-home/.global-cache" \
    "$fixture/cargo-home/.package-cache" "$fixture/cargo-home/.package-cache-mutate" \
    "$fixture/cpu.out" "$fixture/cpu.err"
  rmdir "$fixture/cargo-home"
  cleanup
}
trap cpu_cleanup EXIT
cpu_check() {
  local mode=$1 expected=$2
  shift 2
  (
    cd "$fixture/workspace"
    env -u CARGO_ENCODED_RUSTFLAGS -u RUSTFLAGS "$@" \
      CARGO_WORKSPACES=tools PLATFORM_CHECK_CPU="$mode" \
      CARGO_HOME="$fixture/cargo-home" CARGO_TARGET_DIR="$cpu_target" RUSTC="$cpu_rustc" \
      "$fixture/each-workspace" bash -c '
        if [[ ${PLATFORM_CHECK_CPU:-} == generic ]]; then
          { [ "${CARGO_ENCODED_RUSTFLAGS+set}" = set ] && [ -z "$CARGO_ENCODED_RUSTFLAGS" ] && [ "${RUSTFLAGS+set}" != set ]; } || exit 7
        fi
        "$1" check --offline -vv && printf "fixture stdout\n"
      ' _ "$cpu_cargo"
  ) > "$fixture/cpu.out" 2> "$fixture/cpu.err" || return 1
  [[ $(cat "$fixture/cpu.out") == 'fixture stdout' ]] || return 1
  grep -q 'Running .*rustc' "$fixture/cpu.err" || return 1
  if [[ -n $expected ]]; then
    grep -E "Running .*rustc.*$expected" "$fixture/cpu.err" >/dev/null || return 1
    ! grep -Fxq 'cpu=generic' "$fixture/cpu.err"
  else
    if grep -Eq 'Running .*rustc.*target-cpu=' "$fixture/cpu.err"; then return 1; fi
    [[ $(grep -Fxc 'cpu=generic' "$fixture/cpu.err") == 1 ]]
  fi
}
cpu_check '' 'target-cpu=native' CARGO_ENCODED_RUSTFLAGS=-Ctarget-cpu=native RUSTFLAGS=-Ctarget-cpu=generic
cpu_check '' 'target-cpu=generic' RUSTFLAGS=-Ctarget-cpu=generic
cpu_check '' 'target-cpu=generic'
printf '%s\n' '{"platformCheck":{"cpu":"generic"}}' > "$fixture/manifest.json"
: > "$fixture/plan-output"
MANIFEST="$fixture/manifest.json" GITHUB_OUTPUT="$fixture/plan-output" bash "$fixture/plan.sh"
check=$(sed -n 's/^check=//p' "$fixture/plan-output")
: > "$fixture/step-env"
CHECK="$check" RUNNER_TEMP="$fixture" GITHUB_OUTPUT="$fixture/step-output" GITHUB_ENV="$fixture/step-env" bash -e "$fixture/workspaces.sh"
cpu_mode=$(sed -n 's/^PLATFORM_CHECK_CPU=//p' "$fixture/step-env")
[[ "$cpu_mode" == generic ]]
if ! cpu_check "$cpu_mode" '' CARGO_ENCODED_RUSTFLAGS=-Ctarget-cpu=native RUSTFLAGS=-Ctarget-cpu=generic; then
  echo 'FAIL: generic CPU launcher did not clear Cargo flags' >&2
  exit 1
fi
echo 'PASS: generic CPU removes inherited rustflags and preserves stdout'

# Bun version step: same resolver as generated CI. Prefer mise, fall back only when the file is absent.
awk '
  /^      - name: Resolve Bun version$/ { step = 1; next }
  step && /^        run: \|$/ { reading = 1; next }
  reading && (/^          / || /^$/) { sub(/^          /, ""); print; next }
  reading { exit }
' "$workflow" > "$fixture/bun.sh"
[[ -s "$fixture/bun.sh" ]]
bash -n "$fixture/bun.sh"
grep -Fqx '          open(os.environ["GITHUB_OUTPUT"], "a", encoding="utf-8").write("version=%s\n" % next(iter(declared.values())))' "$workflow"
grep -Fqx '          bun-version: ${{ steps.develop-bun-version.outputs.version }}' "$workflow"
if grep -Fq 'bun-version-file:' "$workflow"; then
  echo 'FAIL: platform-check still pins bun-version-file' >&2
  exit 1
fi
# Prefer the system interpreter. A mise shim reads .config/mise.toml before Python starts.
bun_workspace=$(mktemp -d "$fixture/bun.XXXXXXXX")
expect_version() {
  local name=$1 expected=$2
  : > "$fixture/bun-output"
  if ! (cd "$bun_workspace" && PATH="$bun_python_path" GITHUB_OUTPUT="$fixture/bun-output" bash "$fixture/bun.sh") > "$fixture/bun.log" 2>&1; then
    cat "$fixture/bun.log" >&2
    echo "FAIL: $name" >&2
    exit 1
  fi
  [[ $(cat "$fixture/bun-output") == "version=$expected" ]] || {
    echo "FAIL: $name output $(cat "$fixture/bun-output")" >&2
    exit 1
  }
}
expect_fail() {
  local name=$1 needle=$2
  : > "$fixture/bun-output"
  if (cd "$bun_workspace" && PATH="$bun_python_path" GITHUB_OUTPUT="$fixture/bun-output" bash "$fixture/bun.sh") > "$fixture/bun.log" 2>&1; then
    echo "FAIL: $name succeeded" >&2
    exit 1
  fi
  [[ ! -s "$fixture/bun-output" ]] || { echo "FAIL: $name wrote a version" >&2; exit 1; }
  grep -Fq "$needle" "$fixture/bun.log" || { echo "FAIL: $name log $(cat "$fixture/bun.log")" >&2; exit 1; }
}
# Simulate Python before 3.11 even on hosts where tomllib is installed.
mkdir -p "$fixture/old-python"
export TEST_REAL_PYTHON=/usr/bin/python3
cat > "$fixture/old-python/python3" <<'MOCK'
#!/bin/sh
exec "$TEST_REAL_PYTHON" -c 'import sys; sys.modules["tomllib"] = None; exec(compile(sys.stdin.read(), "<stdin>", "exec"))'
MOCK
chmod +x "$fixture/old-python/python3"
mkdir -p "$bun_workspace/.config"
jq -j '.bunCases[] | .name, "\u0000", (has("mise") | tostring), "\u0000",
  .mise, "\u0000", (has("legacy") | tostring), "\u0000", .legacy, "\u0000",
  (has("error") | tostring), "\u0000", .error, "\u0000", .version, "\u0000"' \
  "$cases" > "$fixture/bun-cases"
for interpreter in system without-tomllib; do
  bun_python_path="/usr/bin:/bin:${PATH}"
  if [[ $interpreter == without-tomllib ]]; then
    bun_python_path="$fixture/old-python:$bun_python_path"
  fi
  while IFS= read -r -d '' case_name && IFS= read -r -d '' has_mise &&
    IFS= read -r -d '' mise && IFS= read -r -d '' has_legacy &&
    IFS= read -r -d '' legacy && IFS= read -r -d '' has_error &&
    IFS= read -r -d '' error && IFS= read -r -d '' version; do
    name="$interpreter: $case_name"
    rm -f "$bun_workspace/.config/mise.toml" "$bun_workspace/.tool-versions"
    if [[ $has_mise == true ]]; then
      printf '%s' "$mise" > "$bun_workspace/.config/mise.toml"
    fi
    if [[ $has_legacy == true ]]; then
      printf '%s' "$legacy" > "$bun_workspace/.tool-versions"
    fi
    if [[ $has_error == true ]]; then
      expect_fail "$name" "$error"
    else
      expect_version "$name" "$version"
    fi
  done < "$fixture/bun-cases"
done
rm -f "$bun_workspace/.config/mise.toml" "$bun_workspace/.tool-versions"
rmdir "$bun_workspace/.config" "$bun_workspace"
echo 'PASS: bun version resolver with system Python and without tomllib'

# Run the actual custom step and verify that shell metacharacters are literal argv.
awk '
  /^      - name: Repository check$/ { step = 1; next }
  step && /^        run: \|$/ { reading = 1; next }
  reading && (/^          / || /^$/) { sub(/^          /, ""); print; next }
  reading { exit }
' "$workflow" > "$fixture/repo-check.sh"
[[ -s "$fixture/repo-check.sh" ]]
check=$(jq -cn --arg literal '$(exit 89)' --arg multiline $'first\nsecond' \
  '{command:["/bin/bash","-c","printf \"%s\\0\" \"$@\" > \"$CAPTURE_ARGV\"","test",$literal,"",$multiline]}')
(cd "$fixture/workspace" && CHECK="$check" RUNNER_TEMP="$fixture" \
  CARGO_WORKSPACES=. EACH_WORKSPACE="$fixture/each-workspace" \
  CAPTURE_ARGV="$fixture/repo-check-argv" bash -e "$fixture/repo-check.sh")
cmp "$fixture/repo-check-argv" <(printf '%s\0' '$(exit 89)' '' $'first\nsecond')
echo 'PASS: repository check preserves literal argv and ignores no arguments'
