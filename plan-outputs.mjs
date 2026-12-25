// Reads `gtm-code plan --format json` on stdin, prints the plan as markdown to the log, and writes
// the action's outputs to $GITHUB_OUTPUT when it is set.
//
// Node rather than jq: the action sets Node up anyway, and jq is not on every runner.

import { appendFileSync, readFileSync } from 'node:fs';
import { randomUUID } from 'node:crypto';

// shortcut: copies the CLI's KIND_LABEL, buildPlanMarkdown, planMarkdownWithBuiltIns and
// describeGa4SettingsChanges (src/cli/commands/plan.ts in StackMade/gtm-as-code) so that plan runs
// once instead of twice. Update this when the CLI's markdown changes, or drop it if the CLI learns
// to print both formats from one run.
const KIND_LABEL = {
  'gtm.folder': 'folder',
  'gtm.environment': 'environment',
  'gtm.variable': 'variable',
  'gtm.trigger': 'trigger',
  'gtm.tag': 'tag',
  'gtm.template': 'template',
  'ga4.dimension': 'custom dimension',
  'ga4.metric': 'custom metric',
  'ga4.keyEvent': 'key event',
  'ga4.audience': 'audience',
  'ga4.eventCreateRule': 'event create rule',
  'ga4.eventEditRule': 'event edit rule',
  'ga4.calculatedMetric': 'calculated metric',
  'ga4.channelGroup': 'channel group',
  'ga4.measurementProtocolSecret': 'measurement protocol secret',
  'gtm.userPermission': 'user permission',
  'ga4.accessBinding': 'access binding',
};
const SYMBOL = { create: '+', update: '~', delete: '-' };

function ga4SettingsLines(diff) {
  const lines = [];
  if (diff.dataRetention) lines.push(`dataRetention → ${diff.dataRetention.patch.eventDataRetention}`);
  if (diff.googleSignals) lines.push(`googleSignals → ${diff.googleSignals.patch.state}`);
  if (diff.attributionSettings) lines.push(`attributionSettings.{${diff.attributionSettings.updateMask.join(', ')}}`);
  if (diff.enhancedMeasurement) lines.push(`enhancedMeasurement.{${diff.enhancedMeasurement.updateMask.join(', ')}}`);
  return lines;
}

function renderMarkdown(plan) {
  const { changes, counts } = plan;
  const lines = [];
  if (changes.length === 0) {
    lines.push(plan.hasChanges ? '**GTM as Code plan**' : '**GTM as Code**: no changes.');
  } else {
    lines.push(
      '**GTM as Code plan**',
      '',
      `${counts.create} to create, ${counts.update} to update, ${counts.delete} to delete`,
      '',
      '| Action | Kind | Id |',
      '| --- | --- | --- |',
    );
    for (const change of changes) {
      const moved = change.movedFrom !== undefined ? ` (renamed from \`${change.movedFrom}\`)` : '';
      lines.push(`| ${SYMBOL[change.operation]} ${change.operation} | ${KIND_LABEL[change.type] ?? change.type} | \`${change.id}\`${moved} |`);
    }
  }
  if (plan.builtInVariablesToEnable?.length > 0) {
    lines.push('', `Built-in variables to enable: ${plan.builtInVariablesToEnable.join(', ')}`);
  }
  if (plan.ga4Settings) {
    lines.push('', `GA4 settings to update: ${ga4SettingsLines(plan.ga4Settings).join(', ')}`);
  }
  return lines.join('\n');
}

// Before and after of each updated field, for the log only: the values can be long, and the `plan`
// output is made to be posted as a comment. JSON.stringify keeps every value on one line, so none can
// start a line with a `::` workflow command. CLIs that do not report `fields` print nothing here.
function fieldLines(changes) {
  return changes
    .filter((change) => change.fields?.length > 0)
    .flatMap((change) => [
      `~ ${KIND_LABEL[change.type] ?? change.type} ${change.id}`,
      ...change.fields.map(({ field, before, after }) => `    ${field}: ${JSON.stringify(before)} → ${JSON.stringify(after)}`),
    ]);
}

const input = readFileSync(0, 'utf8');
let plan;
try {
  plan = JSON.parse(input);
} catch {
  console.error(`::error::gtm-code plan --format json did not print JSON:\n${input}`);
  process.exit(1);
}

// CLIs before 0.10.0 leave built-ins and GA4 settings out of hasChanges, though they exit 2 for them.
plan.hasChanges ||= plan.builtInVariablesToEnable?.length > 0 || plan.ga4Settings !== undefined;

const markdown = renderMarkdown(plan);
console.log(markdown);
const fields = fieldLines(plan.changes);
if (fields.length > 0) console.log(['', 'Changed fields:', '', ...fields].join('\n'));

if (process.env.GITHUB_OUTPUT) {
  // A random delimiter, so no line of the plan can end the heredoc early.
  const delimiter = `gtm_code_plan_${randomUUID()}`;
  appendFileSync(
    process.env.GITHUB_OUTPUT,
    [
      `has-changes=${plan.hasChanges ? 'true' : 'false'}`,
      `create-count=${plan.counts.create}`,
      `update-count=${plan.counts.update}`,
      `delete-count=${plan.counts.delete}`,
      `plan<<${delimiter}`,
      markdown,
      delimiter,
      '',
    ].join('\n'),
  );
}
