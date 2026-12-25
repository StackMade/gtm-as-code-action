# gtm-as-code-action

GitHub Action for [`@stackmade/gtm-as-code`](https://github.com/StackMade/gtm-as-code). It runs
`validate`, `plan`, or `apply` against your Google Tag Manager container and GA4 property from a
workflow.

## Status

Usable, and as young as the CLI it runs. Each release of this action pins one version of
`@stackmade/gtm-as-code`; see [Versions](#versions) for how to find it. The
major tag is `v0` on purpose: the CLI is pre-1.0, so its output and flags may still change, and the
action's version line should say so rather than imply a stability the tool underneath has not
earned.

`apply` is safe to run in CI. The two limits that once made it local-only are gone: GA4 ownership
now lives in a committed `.analytics/state.json`, so a fresh runner knows what it already manages
rather than re-creating it, and `apply` refuses to proceed when the GTM workspace carries changes it
cannot safely merge. Both landed in the CLI's 0.2. Commit `.analytics/state.json`, or GA4 ownership
is lost between runs.

## Usage

```yaml
jobs:
  plan:
    runs-on: ubuntu-latest
    permissions:
      contents: read
      id-token: write        # for Workload Identity Federation
    steps:
      - uses: actions/checkout@v7

      - uses: google-github-actions/auth@v3
        with:
          workload_identity_provider: ${{ secrets.WIF_PROVIDER }}
          service_account: ${{ secrets.WIF_SERVICE_ACCOUNT }}

      - uses: StackMade/gtm-as-code-action@v0
        with:
          command: plan
        env:
          GTM_ACCOUNT_ID: ${{ secrets.GTM_ACCOUNT_ID }}
          GTM_CONTAINER_ID: ${{ secrets.GTM_CONTAINER_ID }}
          GA4_PROPERTY_ID: ${{ secrets.GA4_PROPERTY_ID }}
```

Applying on merge is the same step with `command: apply` and `auto-approve: true`. Add
`allow-destroy: true` if the plan may contain deletions, and `environment: production` if the config
declares an `environments:` block.

## Reusable workflow

For a whole job instead of a step, call `.github/workflows/gtm-code.yml`. It checks out the
repository, authenticates to Google through Workload Identity Federation, runs the action, and
exposes the same outputs.

```yaml
jobs:
  plan:
    permissions:
      contents: read
      id-token: write
    uses: StackMade/gtm-as-code-action/.github/workflows/gtm-code.yml@v0
    with:
      command: plan
      workload-identity-provider: ${{ vars.WIF_PROVIDER }}
      service-account: ${{ vars.WIF_SERVICE_ACCOUNT }}
    secrets:
      GTM_ACCOUNT_ID: ${{ secrets.GTM_ACCOUNT_ID }}
      GTM_CONTAINER_ID: ${{ secrets.GTM_CONTAINER_ID }}
      GA4_PROPERTY_ID: ${{ secrets.GA4_PROPERTY_ID }}
```

The calling job must grant `id-token: write` and `contents: read`. A reusable workflow cannot get
more permissions than its caller gives it, and without `id-token: write` the Google auth step
fails.

It runs `validate` and `plan`, not `apply`. `apply` writes `.analytics/state.json`, which has to be
committed, and a caller cannot add that step to this job. To apply, use the action in your own job
and commit the file after it, also when the step fails: a partial apply records what it created.

It takes the action's inputs (`command`, `version`, `config`, `environment`, `working-directory`,
`node-version`) plus `workload-identity-provider` and `service-account`. Pass those two as
repository variables or literal values: the `secrets` context is not available in a caller's
`with:`. There is no input for a service-account key. Read the outputs as
`needs.<job>.outputs.has-changes` and so on.

A reusable workflow does not see the caller's environment. Only `GTM_ACCOUNT_ID`,
`GTM_CONTAINER_ID` and `GA4_PROPERTY_ID` are passed through, as secrets. If your config reads other
variables, use the action in your own job instead.

The workflow runs the action at `v0` whatever ref you call it at, because `uses:` cannot take the
workflow's own ref. With `version` left empty it runs the CLI that `v0` pins. Pass `version` to fix
the CLI, or use the action directly at a full tag to freeze everything.

## Authentication is the caller's job

This action does not authenticate. It reads Google credentials from the environment, exactly as the
CLI does, through the standard Application Default Credentials chain. Run
[`google-github-actions/auth`](https://github.com/google-github-actions/auth), or set
`GOOGLE_APPLICATION_CREDENTIALS` yourself, in a step before this one.

There is deliberately no input for a service-account key. Passing a credential as an action input
writes it into the workflow's input record, and from there into logs and forks. Use Workload
Identity Federation, or a secret consumed by an auth action that knows how to mask it.

## Inputs

| Input | Default | Description |
|---|---|---|
| `command` | `plan` | `validate`, `plan`, or `apply`. Anything else fails the step. |
| `version` | the pinned CLI | Exact version of the `@stackmade/gtm-as-code` npm package to run. A range or a dist-tag such as `latest` is rejected. See below. |
| `config` | *(empty)* | Path to the config file, relative to `working-directory`. Empty lets the CLI discover `analytics.yaml` or `analytics/analytics.yaml`. |
| `environment` | *(empty)* | Passed as `--env`. Required by the CLI from 0.9.0 whenever the config declares an `environments:` block, and rejected when it does not. |
| `working-directory` | `.` | Directory to run in. For monorepos. |
| `node-version` | `22` | Node.js to set up first. The CLI needs 22 or newer. Empty skips setup and uses the job's existing Node. |
| `auto-approve` | `false` | Skips `apply`'s confirmation prompt. Ignored by `validate` and `plan`. |
| `allow-destroy` | `false` | Authorizes `apply` to carry out deletions. Ignored by `validate` and `plan`. |

`auto-approve` and `allow-destroy` are separate gates and both default to `false` on purpose. The
first skips the prompt, the second authorizes the kind of change; an `apply` whose plan contains a
delete needs both. An apply step that assumed either unless told otherwise is a footgun in precisely
the environment it runs in.

## Outputs

Set by `command: plan` only. They are empty for `validate` and `apply`.

| Output | Description |
|---|---|
| `has-changes` | `true` if the plan found anything to change, `false` if not. |
| `create-count` | Resources the plan would create. |
| `update-count` | Resources the plan would update. |
| `delete-count` | Resources the plan would delete. |
| `plan` | The plan as Markdown, ready to post as a pull request comment. |

`has-changes` can be `true` while all three counts are `0`. Built-in variables to enable and GA4
property settings to update are changes, but they are not resources, so the counts leave them out.
The `plan` output lists them.

A plan with pending changes does not fail the step. The CLI exits 2 in that case, and the action
reports it through `has-changes` instead. Read `has-changes` if a job should stop on pending changes.
A real error (exit 1) still fails the step and sets no outputs.

The action runs `plan` once, with `--format json`, and renders the `plan` output from that JSON.
A second run for `--format markdown` would double the calls against the GTM API's quota of 30
queries per minute per user. The rendering copies the CLI's own Markdown, so the two read the same.

The log also lists the changed fields of each update, before and after, when the CLI reports them
(`fields` in its JSON; CLI 0.12.0 and older do not). They are not in the `plan` output, so they do
not end up in a pull request comment.

Posting the plan on a pull request:

```yaml
    permissions:
      contents: read
      id-token: write
      pull-requests: write
    steps:
      # checkout and google-github-actions/auth as in Usage above

      - id: gtm
        uses: StackMade/gtm-as-code-action@v0
        with:
          command: plan

      - if: steps.gtm.outputs.has-changes == 'true'
        env:
          GH_TOKEN: ${{ github.token }}
          PLAN: ${{ steps.gtm.outputs.plan }}
        run: gh pr comment "${{ github.event.pull_request.number }}" --body "$PLAN"
```

## Why the version is pinned

`uses: StackMade/gtm-as-code-action@v0` checks *this* repository out at that tag. There is no build
step and no `node_modules` in that checkout, so the action installs the CLI from npm instead of
running any source it ships with. Two independent version lines therefore exist: this action's tags,
and the CLI's npm releases.

If the action ran `@latest`, `@v0` would pin nothing, and one breaking CLI release would break every
consumer who had correctly pinned a major version. So the `version` input carries a hard-pinned
default, bumped deliberately when a new tag of this action is cut, and it accepts only an exact
version. A range or a dist-tag is rejected before anything is installed. Overriding the default with
a different exact version is supported and occasionally useful.

This is also why the action lives in its own repository instead of alongside the CLI. One git
repository has one tag namespace, and `npm version` in the CLI repo would write into it.

## Versions

The action's tags are the action's own versions. They are not the CLI's version.

Up to `v0.12.0` the two matched: each tag was named after the CLI it pinned. From `v0.13.0` on, the
action has its own semver line. A new CLI pin is a minor release of the action if the CLI's major
or minor changed, and a patch release if only the CLI's patch did. A change to the action alone,
such as a new input or output, is released the same way, with no change to the CLI.

`v0` always points at the latest release. Pin a full tag such as `v0.13.0` if you want nothing to
change under you.

To find the CLI a release runs, read the `version` input's default in `action.yml` at that tag, or
the tag's message, which names it. In a clone of this repository:

```sh
git fetch --tags
git tag -n3 v0.13.0
```

## Development

The argument building lives in `run.sh` rather than inline in `action.yml` so it can be exercised
directly. `./test.sh` runs it against a stub `npx` and asserts what would have been invoked,
including that an unrecognised `command` is rejected instead of reaching a shell. It also feeds
`plan` JSON through `plan-outputs.mjs` and checks the outputs written to `$GITHUB_OUTPUT`. CI runs
the same script.

There is no end-to-end test yet. One is possible now that the CLI is on npm: a job that uses this
action against a fixture config and asserts on `validate`. That is the obvious next addition.

## Releasing

Releases happen in two ways, and both end in `.github/release.sh`. It picks the next version,
tags it with a message that names the pinned CLI, and moves `v0` onto it.

- **A new CLI.** Publishing the CLI to npm fires a `repository_dispatch` at this repository.
  `.github/workflows/bump-cli.yml` rewrites the pinned `version` default in `action.yml`, commits
  it, and releases it as a minor or patch release, as described under [Versions](#versions).
- **A change to the action only.** Run `.github/workflows/release-action.yml` by hand from the
  Actions tab, on `main`, with `bump` set to `patch` or `minor`.

Both workflows move `v0` themselves rather than leaving it to `.github/workflows/release.yml`, which
also knows how. GitHub does not run workflows for events created with the default `GITHUB_TOKEN`,
so a tag pushed by a workflow never triggered `release.yml`, and `v0` stayed on `v0.1.1` through
eight releases before anyone checked. `release.yml` is kept for a tag pushed by a human, which does
trigger it.

Running either workflow again is safe. If the commit already carries a release tag, `release.sh`
reuses it instead of tagging again. If the last release already pins the dispatched CLI version,
nothing new is tagged. Either way `v0` is moved to the newest release, so a re-run is how a `v0` that
has drifted gets repaired. The release workflows run one at a time, on the current `main`.
`./test.sh` checks the scripts against a throwaway repository.

A dispatch for a CLI older than the pinned one fails and changes nothing. To roll the CLI back,
commit the older pin to `main` and run `release-action.yml`.

## About

<a href="https://stackmade.pl">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="./assets/stackmade-logo-on-dark.svg">
    <img src="./assets/stackmade-logo-on-light.svg" alt="StackMade" height="32">
  </picture>
</a>

Built by [StackMade](https://stackmade.pl) — a family of small, focused tools shipped as
code-first products.

Maintained by [Krzysztof Słomka](https://slomka.pro), software architect specializing in fintech,
distributed systems and event-driven architectures.

## License

MIT, see [LICENSE](./LICENSE).
