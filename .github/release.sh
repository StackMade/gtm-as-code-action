#!/usr/bin/env bash
#
# Tags a release of this action and moves its major tag. Tags locally only and prints the release
# tag; the calling workflow pushes. Kept out of the workflows so that test.sh can run it against a
# throwaway repository, since nothing in a workflow can be tried before it is pushed.
#
# Usage: .github/release.sh cli|patch|minor
#
#   cli    after bump-cli.yml has committed a new CLI pin: a minor release if the CLI's major or
#          minor changed since the last release, a patch release if only its patch did, and no new
#          release if the last release already pins this CLI version.
#   patch  an action-only change, released by hand through release-action.yml.
#   minor  the same, for a change callers should notice.
#
# The action's tags are its own versions, not the CLI's. Up to v0.12.0 they mirrored the CLI
# version; the action's own line starts at v0.13.0 so that it never reuses or undercuts those.
#
# Safe to run twice: if HEAD already carries a release tag, that tag is reused. The major tag is moved
# onto the newest release either way. That is how a re-dispatch repairs a major tag a failed run left
# behind, and why a run on an old commit cannot move it back.

set -euo pipefail

FIRST_OWN_VERSION='0.13.0'

mode="${1:-}"
case "${mode}" in
  cli | patch | minor) ;;
  *)
    echo "usage: $0 cli|patch|minor" >&2
    exit 1
    ;;
esac

# The CLI version pinned in action.yml at a given revision: the only exact x.y.z default in it.
pin_at() {
  git show "$1:action.yml" | sed -nE "s/^ *default: '([0-9]+\.[0-9]+\.[0-9]+[^']*)'$/\1/p"
}

latest="$(git tag --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | head -n 1)"
pin="$(pin_at HEAD)"
tag="$(git tag --points-at HEAD --list 'v[0-9]*.[0-9]*.[0-9]*' --sort=-v:refname | head -n 1)"

if [ -z "${tag}" ] && [ "${mode}" = "cli" ] && [ -n "${latest}" ] && [ "$(pin_at "${latest}")" = "${pin}" ]; then
  # The last release already runs this CLI: nothing new to release, only the major tag to check.
  tag="${latest}"
fi

if [ -z "${tag}" ]; then
  bump="${mode}"
  if [ "${mode}" = "cli" ]; then
    previous="$(pin_at "${latest}")"
    if [ "${previous%.*}" = "${pin%.*}" ]; then bump=patch; else bump=minor; fi
  fi

  IFS=. read -r major minor patch <<< "${latest#v}"
  if [ "${bump}" = "minor" ]; then
    next="${major}.$((minor + 1)).0"
  else
    next="${major}.${minor}.$((patch + 1))"
  fi
  if [ "$(printf '%s\n%s\n' "${next}" "${FIRST_OWN_VERSION}" | sort -V | head -n 1)" != "${FIRST_OWN_VERSION}" ]; then
    next="${FIRST_OWN_VERSION}"
  fi

  tag="v${next}"
  git tag --annotate "${tag}" --message "Release ${tag}

Runs @stackmade/gtm-as-code ${pin} unless the version input says otherwise."
fi

# Point the major tag at the commit, not at the release tag object, so it is never a nested tag.
major_tag="${tag%%.*}"
newest="$(git tag --list "${major_tag}.[0-9]*.[0-9]*" --sort=-v:refname | head -n 1)"
git tag --force --annotate "${major_tag}" --message "Release ${newest}" "${newest}^{commit}" > /dev/null

echo "${tag}"
