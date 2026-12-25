#!/usr/bin/env bash
#
# Pins a CLI version in ./action.yml. Refuses an older version than the one pinned, so that a late or
# repeated dispatch cannot release an old CLI. The same version is accepted and changes nothing: a
# re-dispatch is how a half-finished release gets repaired.
#
# Usage: .github/bump-pin.sh <x.y.z>

set -euo pipefail

new="${1:-}"
if ! [[ "${new}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::The CLI version must be an exact version, not '${new}'."
  exit 1
fi

current="$(sed -nE "s/^ *default: '([0-9]+\.[0-9]+\.[0-9]+)'$/\1/p" action.yml)"
if [ "$(printf '%s\n%s\n' "${current}" "${new}" | sort -V | tail -n 1)" != "${new}" ]; then
  echo "::error::CLI ${new} is older than the pinned ${current}. To roll back, commit the older pin to main and run release-action.yml."
  exit 1
fi

# -i.bak: the one in-place form that both GNU and BSD sed accept.
sed -i.bak "s/default: '${current}'/default: '${new}'/" action.yml
rm action.yml.bak
