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

plan_outputs 'CLI error: exit 1 fails the step and sets no outputs' 1 '' 1 '(no outputs)'

plan_outputs 'output that is not JSON fails the step' 0 'npm warn something' 1 '(no outputs)'

if [ "${failures}" -ne 0 ]; then
  echo "${failures} failing"
  exit 1
fi

echo 'all passing'
