#!/usr/bin/env bash
#
# Self-check for run.sh's argument building. Runs it against a stub `npx` that prints what it was
# called with, so the assertions cover the real script rather than a copy of its logic.
#
# Usage: ./test.sh

set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
stub_dir="$(mktemp -d)"
trap 'rm -rf "${stub_dir}"' EXIT

# The stub records its arguments in a file, since plan's stdout is the JSON run.sh reads. For plan
# it prints STUB_JSON (an empty plan by default) and exits with STUB_EXIT (0 by default).
cat > "${stub_dir}/npx" <<'STUB'
#!/usr/bin/env bash
echo "$*" > "${STUB_ARGS}"
case "$*" in
  *' --format json')
    empty='{"hasChanges":false,"counts":{"create":0,"update":0,"delete":0},"changes":[]}'
    printf '%s\n' "${STUB_JSON-${empty}}"
    exit "${STUB_EXIT:-0}"
    ;;
esac
STUB
chmod +x "${stub_dir}/npx"
export STUB_ARGS="${stub_dir}/args"

failures=0

# run <expected> <name> <command> <version> <config> <auto-approve> [environment] [allow-destroy]
run() {
  local expected="$1" name="$2"
  shift 2

  local actual status=0
  rm -f "${STUB_ARGS}"
  actual="$(
    PATH="${stub_dir}:${PATH}" \
      INPUT_COMMAND="$1" INPUT_VERSION="$2" INPUT_CONFIG="$3" INPUT_AUTO_APPROVE="$4" \
      INPUT_ENVIRONMENT="${5:-}" INPUT_ALLOW_DESTROY="${6:-false}" \
      bash "${here}/run.sh" 2>&1
  )" || status=$?
  # What npx was called with, or what run.sh said when it refused to call it.
  if [ -f "${STUB_ARGS}" ]; then actual="$(cat "${STUB_ARGS}")"; fi

  if [ "${actual}" = "${expected}" ]; then
    echo "ok   ${name}"
  else
    echo "FAIL ${name}"
    echo "       expected: ${expected}"
    echo "       actual:   ${actual}"
    failures=$((failures + 1))
  fi
}

run '--yes @stackmade/gtm-as-code@0.1.0 plan --format json' \
  'plan, no config' \
  plan 0.1.0 '' false

run '--yes @stackmade/gtm-as-code@0.1.0 plan --config analytics/analytics.yaml --format json' \
  'config is passed through' \
  plan 0.1.0 analytics/analytics.yaml false

run '--yes @stackmade/gtm-as-code@9.9.9 validate' \
  'version is not hardcoded' \
  validate 9.9.9 '' false

run '--yes @stackmade/gtm-as-code@0.1.0 apply --auto-approve' \
  'apply forwards auto-approve' \
  apply 0.1.0 '' true

run '--yes @stackmade/gtm-as-code@0.1.0 apply' \
  'apply without auto-approve still prompts' \
  apply 0.1.0 '' false

# The flag exists only on apply; forwarding it to plan would be a lie about what plan does.
run '--yes @stackmade/gtm-as-code@0.1.0 plan --format json' \
  'auto-approve is ignored by plan' \
  plan 0.1.0 '' true

run '--yes @stackmade/gtm-as-code@0.2.0-rc.1 plan --format json' \
  'a prerelease version is accepted' \
  plan 0.2.0-rc.1 '' false

run "::error::Unsupported command 'plan; rm -rf /'. Use validate, plan, or apply." \
  'an unknown command is rejected, not run' \
  'plan; rm -rf /' 0.1.0 '' false

# A dist-tag or a range would silently defeat the pin this action advertises.
run "::error::version must be an exact version like 0.1.0, not 'latest'." \
  'a dist-tag version is rejected' \
  plan latest '' false

run "::error::version must be an exact version like 0.1.0, not '^0.1.0'." \
  'a range version is rejected' \
  plan '^0.1.0' '' false

run '--yes @stackmade/gtm-as-code@0.9.0 plan --env production --format json' \
  'environment is passed through as --env' \
  plan 0.9.0 '' false production

run '--yes @stackmade/gtm-as-code@0.9.0 plan --config analytics/analytics.yaml --env staging --format json' \
  'config and environment are both passed through' \
  plan 0.9.0 analytics/analytics.yaml false staging

# Unlike auto-approve, --env is not an apply-only flag: every command reads the config.
run '--yes @stackmade/gtm-as-code@0.9.0 validate --env staging' \
  'validate takes an environment too' \
  validate 0.9.0 '' false staging

run '--yes @stackmade/gtm-as-code@0.9.0 apply --auto-approve --allow-destroy' \
  'apply forwards allow-destroy alongside auto-approve' \
  apply 0.9.0 '' true '' true

# The two gates are independent: authorizing deletion does not also skip the prompt.
run '--yes @stackmade/gtm-as-code@0.9.0 apply --allow-destroy' \
  'allow-destroy does not imply auto-approve' \
  apply 0.9.0 '' false '' true

run '--yes @stackmade/gtm-as-code@0.9.0 plan --format json' \
  'allow-destroy is ignored by plan' \
  plan 0.9.0 '' false '' true

# --- plan outputs -------------------------------------------------------------------------------

# output <name> <file>: one output's value, whether written as name=value or as a heredoc.
output() {
  awk -v n="$1" '
    d != "" { if ($0 == d) exit; print; next }
    index($0, n "=") == 1 { print substr($0, length(n) + 2); exit }
    index($0, n "<<") == 1 { d = substr($0, length(n) + 3) }
  ' "$2"
}

# plan_outputs <name> <stub exit> <stub json> <expected exit> <expected outputs, one name=value per line, plan last>
plan_outputs() {
  local name="$1" stub_exit="$2" stub_json="$3" expected_status="$4" expected="$5"
  local out="${stub_dir}/github_output" status=0 actual
  : > "${out}"
  PATH="${stub_dir}:${PATH}" STUB_EXIT="${stub_exit}" STUB_JSON="${stub_json}" GITHUB_OUTPUT="${out}" \
    INPUT_COMMAND=plan INPUT_VERSION=0.11.5 INPUT_CONFIG='' INPUT_AUTO_APPROVE=false \
    INPUT_ENVIRONMENT='' INPUT_ALLOW_DESTROY=false \
    bash "${here}/run.sh" > /dev/null 2>&1 || status=$?

  if [ -s "${out}" ]; then
    actual="$(for key in has-changes create-count update-count delete-count; do
      echo "${key}=$(output "${key}" "${out}")"
    done; echo "plan=$(output plan "${out}")")"
  else
    actual='(no outputs)'
  fi

  if [ "${status}" = "${expected_status}" ] && [ "${actual}" = "${expected}" ]; then
    echo "ok   ${name}"
  else
    echo "FAIL ${name}"
    echo "       expected exit ${expected_status}, outputs:"; echo "${expected}" | sed 's/^/         /'
    echo "       actual exit ${status}, outputs:"; echo "${actual}" | sed 's/^/         /'
    failures=$((failures + 1))
  fi
}

plan_outputs 'no changes: exit 0, has-changes false' 0 \
  '{"hasChanges":false,"counts":{"create":0,"update":0,"delete":0},"changes":[]}' 0 \
  'has-changes=false
create-count=0
update-count=0
delete-count=0
plan=**GTM as Code**: no changes.'

# Exit 2 from the CLI means changes are pending. That is what has-changes is for, not a failed step.
plan_outputs 'changes pending: CLI exit 2 passes the step, multi-line plan survives' 2 \
  '{"hasChanges":true,"counts":{"create":1,"update":1,"delete":1},"changes":[
    {"operation":"create","type":"gtm.tag","id":"ga4_purchase"},
    {"operation":"update","type":"ga4.dimension","id":"plan_tier","movedFrom":"tier"},
    {"operation":"delete","type":"gtm.trigger","id":"old_click"}]}' 0 \
  'has-changes=true
create-count=1
update-count=1
delete-count=1
plan=**GTM as Code plan**

1 to create, 1 to update, 1 to delete

| Action | Kind | Id |
| --- | --- | --- |
| + create | tag | `ga4_purchase` |
| ~ update | custom dimension | `plan_tier` (renamed from `tier`) |
| - delete | trigger | `old_click` |'

# Built-ins and GA4 settings are not in counts, so has-changes can be true with every count at 0.
plan_outputs 'built-ins and GA4 settings only: has-changes true, counts 0' 2 \
  '{"hasChanges":true,"counts":{"create":0,"update":0,"delete":0},"changes":[],
    "builtInVariablesToEnable":["Scroll Depth Threshold"],
    "ga4Settings":{"googleSignals":{"patch":{"state":"GOOGLE_SIGNALS_ENABLED"}}}}' 0 \
  'has-changes=true
create-count=0
update-count=0
delete-count=0
plan=**GTM as Code plan**

Built-in variables to enable: Scroll Depth Threshold

GA4 settings to update: googleSignals → GOOGLE_SIGNALS_ENABLED'

# CLIs before 0.10.0 say hasChanges false here, and still exit 2.
plan_outputs 'an old CLI that leaves built-ins out of hasChanges: has-changes true' 2 \
  '{"hasChanges":false,"counts":{"create":0,"update":0,"delete":0},"changes":[],
    "builtInVariablesToEnable":["Scroll Depth Threshold"]}' 0 \
  'has-changes=true
create-count=0
update-count=0
delete-count=0
plan=**GTM as Code plan**

Built-in variables to enable: Scroll Depth Threshold'

# The changed fields go to the log, on one line each, and stay out of the plan output.
fields_json='{"hasChanges":true,"counts":{"create":0,"update":1,"delete":0},"changes":[
  {"operation":"update","type":"gtm.tag","id":"pixel","fields":[
    {"field":"html","before":"a","after":"b\n::error::x"},{"field":"paused","after":true}]}]}'
log="$(printf '%s' "${fields_json}" | GITHUB_OUTPUT="${stub_dir}/fields_output" node "${here}/plan-outputs.mjs")"
expected='~ tag pixel
    html: "a" → "b\n::error::x"
    paused: undefined → true'
if [ "$(tail -n 3 <<< "${log}")" = "${expected}" ] && ! grep -q 'paused' "${stub_dir}/fields_output"; then
  echo 'ok   the log lists changed fields, the plan output does not'
else
  echo 'FAIL changed fields in the log:'; echo "${log}"
  failures=$((failures + 1))
fi

plan_outputs 'CLI error: exit 1 fails the step and sets no outputs' 1 '' 1 '(no outputs)'

plan_outputs 'output that is not JSON fails the step' 0 'npm warn something' 1 '(no outputs)'

# --- release.sh -------------------------------------------------------------------------------
#
# Runs against a throwaway repository, because bump-cli.yml and release-action.yml cannot be tried
# before they are pushed.

repo="${stub_dir}/repo"
git init --quiet "${repo}"
export GIT_AUTHOR_NAME=test GIT_AUTHOR_EMAIL=test@example.com
export GIT_COMMITTER_NAME=test GIT_COMMITTER_EMAIL=test@example.com

# commit_pin <cli version>: an action.yml pinning that CLI, committed.
commit_pin() {
  printf "inputs:\n  version:\n    default: '%s'\n  node-version:\n    default: '22'\n" "$1" > "${repo}/action.yml"
  git -C "${repo}" add action.yml
  git -C "${repo}" commit --quiet --allow-empty -m "pin $1"
}

# release <expected tag> <name> <mode>: release.sh prints the tag, and v0 ends up on HEAD's commit.
release() {
  local expected="$1" name="$2" mode="$3" actual v0 head
  actual="$(cd "${repo}" && bash "${here}/.github/release.sh" "${mode}" 2>&1)" || actual="exit $?: ${actual}"
  v0="$(git -C "${repo}" rev-parse --verify --quiet 'v0^{commit}' || true)"
  head="$(git -C "${repo}" rev-parse "${expected}^{commit}" 2>/dev/null || true)"
  if [ "${actual}" = "${expected}" ] && [ -n "${head}" ] && [ "${v0}" = "${head}" ]; then
    echo "ok   ${name}"
  else
    echo "FAIL ${name}"
    echo "       expected: ${expected}, with v0 on it"
    echo "       actual:   ${actual}, v0 on ${v0:-nothing}"
    failures=$((failures + 1))
  fi
}

tags() { git -C "${repo}" tag --list 'v*.*.*' --sort=v:refname | tr '\n' ' '; }

commit_pin 0.11.5
git -C "${repo}" tag --annotate v0.11.5 --message 'Release v0.11.5'

release v0.11.5 're-dispatch of the CLI the last release pins creates nothing, moves v0' cli

commit_pin 0.11.6
release v0.13.0 'first own release starts at v0.13.0, even for a CLI patch' cli

release v0.13.0 're-dispatch reuses the tag on HEAD' cli

commit_pin 0.12.0
release v0.14.0 'a CLI minor bump is an action minor release' cli

commit_pin 0.12.1
release v0.14.1 'a CLI patch bump is an action patch release' cli

git -C "${repo}" commit --quiet --allow-empty -m 'action-only change'
release v0.14.2 'an action-only patch release' patch
release v0.14.2 'running it again tags nothing new' patch

# An action-only commit after the last release does not make a re-dispatch tag it as a CLI release.
git -C "${repo}" commit --quiet --allow-empty -m 'another action-only change'
release v0.14.2 'a CLI re-dispatch does not release action-only commits' cli

release v0.15.0 'an action-only minor release' minor

# A re-run of an old release run is on an old commit. It reuses that tag and leaves v0 on the newest.
git -C "${repo}" checkout --quiet v0.14.1
stale="$(cd "${repo}" && bash "${here}/.github/release.sh" patch)"
if [ "${stale}" = v0.14.1 ] && [ "$(git -C "${repo}" rev-parse 'v0^{commit}')" = "$(git -C "${repo}" rev-parse 'v0.15.0^{commit}')" ]; then
  echo 'ok   a run on an old release leaves v0 on the newest'
else
  echo "FAIL a run on an old release printed ${stale} and moved v0"
  failures=$((failures + 1))
fi
git -C "${repo}" checkout --quiet -

if [ "$(tags)" = 'v0.11.5 v0.13.0 v0.14.0 v0.14.1 v0.14.2 v0.15.0 ' ]; then
  echo 'ok   no tag was created twice or skipped'
else
  echo "FAIL tags: $(tags)"
  failures=$((failures + 1))
fi

if git -C "${repo}" tag --list v0.14.1 --format='%(contents)' | grep -q 'gtm-as-code 0.12.1'; then
  echo 'ok   the release tag names the pinned CLI'
else
  echo 'FAIL the release tag does not name the pinned CLI'
  failures=$((failures + 1))
fi

if (cd "${repo}" && bash "${here}/.github/release.sh" major > /dev/null 2>&1); then
  echo 'FAIL an unknown bump was accepted'
  failures=$((failures + 1))
else
  echo 'ok   an unknown bump is rejected'
fi

# --- bump-pin.sh ------------------------------------------------------------------------------

# bump_pin <expected exit> <expected pin afterwards> <name> <version>, starting from a pin of 0.11.10.
bump_pin() {
  local status=0 actual
  printf "    default: '0.11.10'\n    default: '22'\n" > "${repo}/action.yml"
  (cd "${repo}" && bash "${here}/.github/bump-pin.sh" "$4" > /dev/null) || status=$?
  actual="$(cat "${repo}/action.yml")"
  if [ "${status}" = "$1" ] && [ "${actual}" = "$(printf "    default: '%s'\n    default: '22'" "$2")" ]; then
    echo "ok   $3"
  else
    echo "FAIL $3: exit ${status}, action.yml:"; echo "${actual}"
    failures=$((failures + 1))
  fi
}

bump_pin 0 0.12.0 'a newer CLI is pinned' 0.12.0
bump_pin 0 0.11.10 'the same CLI changes nothing' 0.11.10
bump_pin 1 0.11.10 'an older CLI is refused, compared as a version and not as text' 0.11.9
bump_pin 1 0.11.10 'a dispatch without an exact version is refused' latest

# The reusable workflow passes an empty version and relies on run.sh reading action.yml's pin.
pin="$(grep -oE "default: '[0-9]+\.[0-9]+\.[0-9]+'" "${here}/action.yml" | cut -d"'" -f2)"
run "--yes @stackmade/gtm-as-code@${pin} validate" \
  'an empty version runs the CLI action.yml pins' \
  validate '' '' false

if [ "${failures}" -ne 0 ]; then
  echo "${failures} failing"
  exit 1
fi

echo 'all passing'
