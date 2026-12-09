#!/usr/bin/env node
// Prints what the chart's Grafana dashboards and Prometheus alerts read: the metrics, the labels their queries select
// and group on, the log fields and the span attributes. lembos.dev's observability page shows it as "What the
// dashboards and alerts read", so an operator who filters their own telemetry knows what not to drop.
//
// Run it after changing a dashboard or an alert, and paste its output into that page:
//
//   node scripts/dashboard-telemetry.mjs
//
// Read from the files rather than kept by hand: a hand-kept list was wrong within weeks of being written, as the
// dashboards it described were fixed.

import { readFileSync, readdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

const chart = join(dirname(fileURLToPath(import.meta.url)), "..", "charts", "lembos");

// ── The queries ──

const promql = [];
const logql = [];
const traceql = [];

for (const file of readdirSync(join(chart, "dashboards")).filter(name => name.endsWith(".json")).sort()) {
  const board = file.replace(/^lembos-/, "").replace(/\.json$/, "");
  const visit = (node, source) => {
    if (Array.isArray(node)) return node.forEach(item => visit(item, source));
    if (!node || typeof node !== "object") return;
    // A dashboard's own variables that are not queries: data sources, fixed choices, free text.
    if (["datasource", "custom", "textbox", "interval", "constant"].includes(node.type) && "name" in node) return;
    const type = node.datasource?.type ?? source;
    for (const [key, value] of Object.entries(node)) {
      if ((key === "expr" || key === "query") && typeof value === "string") {
        const list = type === "loki" ? logql : type === "tempo" ? traceql : promql;
        list.push({ board, text: value });
      } else if (key === "query" && value && typeof value === "object" && typeof value.query === "string") {
        promql.push({ board, text: value.query });
      } else {
        visit(value, type);
      }
    }
  };
  visit(JSON.parse(readFileSync(join(chart, "dashboards", file), "utf8")), "prometheus");
}

// The alerts' expressions, with Helm's placeholders taken out: a threshold or a release selector is not a name.
const rules = readFileSync(join(chart, "templates", "prometheus-rules.yaml"), "utf8");
for (const match of rules.matchAll(/expr: >-\n((?:\s{12,}.*\n)+)/g)) {
  promql.push({ board: "alerts", text: match[1].replace(/\{\{.*?\}\}/g, " ") });
}

// ── PromQL ──

const keywords = new Set([
  "by", "without", "on", "ignoring", "group_left", "group_right", "bool", "and", "or", "unless", "offset",
  // Aggregations, written `sum by (x) (…)` as often as `sum(…)`.
  "sum", "min", "max", "avg", "count", "group", "stddev", "stdvar", "topk", "bottomk", "quantile", "count_values"
]);
const grouping = new Set(["by", "without", "on", "ignoring", "group_left", "group_right"]);
const metrics = new Map();   // name -> { boards, histogram, temporal }
const labels = new Set();

const note = (name, board, extra = {}) => {
  const entry = metrics.get(name) ?? { boards: new Set(), histogram: false, temporal: false };
  entry.boards.add(board);
  Object.assign(entry, Object.fromEntries(Object.entries(extra).filter(([, value]) => value)));
  metrics.set(name, entry);
};

for (const { board, text } of promql) {
  const source = text
    .replace(/label_values\(\s*([a-zA-Z_:][\w:]*)?(\{[^}]*\})?\s*,\s*(\w+)\s*\)/g, (_, metric, selector, label) => {
      labels.add(label);
      return `${metric ?? ""}${selector ?? ""}`;
    })
    .replace(/"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'/g, '""')
    .replace(/\$\{?\w+(?::\w+)?\}?/g, "1")
    .replace(/\[[^\]]*\]/g, " ");

  const tokens = source.match(/[a-zA-Z_:][\w:]*|\{|\}|\(|\)|[^\s]/g) ?? [];
  let braces = 0;
  let groupDepth = -1;
  let depth = 0;
  for (let index = 0; index < tokens.length; index++) {
    const token = tokens[index];
    const next = tokens[index + 1];
    if (token === "{") { braces++; continue; }
    if (token === "}") { braces--; continue; }
    if (token === "(") { depth++; continue; }
    if (token === ")") { if (depth === groupDepth) groupDepth = -1; depth--; continue; }
    if (!/^[a-zA-Z_:]/.test(token)) continue;

    if (braces > 0 || groupDepth === depth) {
      labels.add(token);
      continue;
    }
    if (grouping.has(token)) { if (next === "(") groupDepth = depth + 1; continue; }
    if (keywords.has(token) || next === "(") continue;

    // Prometheus's own record of its alerts, which no pipeline sends and none can drop.
    if (token === "ALERTS") continue;
    const histogram = /_bucket$/.test(token);
    note(token.replace(/_bucket$/, ""), board, { histogram, temporal: text.includes('job="temporal"') });
  }
}

// A histogram's _sum and _count are its own series: listed once, under the histogram. A duration is always one,
// whether or not a panel reads its buckets.
for (const name of [...metrics.keys()]) {
  const base = name.replace(/_(sum|count)$/, "");
  if (base !== name && !metrics.has(base) && /_seconds$/.test(base))
    metrics.set(base, { boards: new Set(), histogram: true, temporal: metrics.get(name).temporal });
  if (base !== name && metrics.get(base)?.histogram) {
    for (const board of metrics.get(name).boards) metrics.get(base).boards.add(board);
    metrics.delete(name);
  }
}
labels.delete("le");
labels.delete("job");

// ── Logs and traces ──

const streamLabels = new Set();
const logFields = new Set();
for (const { text } of logql) {
  for (const [, selector] of text.matchAll(/\{([^}]*)\}/g)) {
    for (const [, label] of selector.matchAll(/(\w+)\s*(?:=~|!~|!=|=)/g)) streamLabels.add(label);
  }
  for (const [, field] of text.replace(/\{[^}]*\}/, "").matchAll(/\|\s*(\w+)\s*(?:=~|!~|!=|=|>|<)/g)) logFields.add(field);
}

const spanAttributes = new Set();
for (const { text } of traceql) {
  for (const [, attribute] of text.matchAll(/([\w.]+)\s*(?:=~|!=|=|>|<)/g)) spanAttributes.add(attribute);
}

// ── Output ──

const groups = [
  ["Lembos's services, over OTLP", ([name, entry]) => !entry.temporal && !/^(k8s_|traces_spanmetrics_)/.test(name)],
  ["Kubernetes, from the collector's cluster and kubelet receivers", ([name]) => /^k8s_/.test(name)],
  ['Temporal\'s server, scraped from its own endpoint (`job="temporal"`)', ([, entry]) => entry.temporal],
  ["Span metrics, from Tempo's metrics generator", ([name]) => /^traces_spanmetrics_/.test(name)]
];

// Where each is read, as the dashboards are titled and the alerts named in the chart.
const read = board =>
  board === "alerts" ? "alerts" : board === "platform" ? "All platform" : board[0].toUpperCase() + board.slice(1);
const line = ([name, entry]) =>
  `- \`${name}\`${entry.histogram ? " (histogram)" : ""}: ${[...entry.boards].sort().map(read).join(", ")}`;

const out = [];
for (const [title, belongs] of groups) {
  const members = [...metrics].filter(belongs).sort(([a], [b]) => a.localeCompare(b));
  if (members.length === 0) continue;
  out.push(`**${title}**`, "", ...members.map(line), "");
}
const code = names => [...names].sort().map(name => `\`${name}\``).join(", ");
out.push(`**Labels the queries select and group on**: ${code(labels)}.`, "");
out.push(`**Logs**: the stream labels ${code(streamLabels)}, and the fields ${code(logFields)}.`, "");
out.push(`**Traces**: the span attributes ${code(spanAttributes)}.`);

console.log(out.join("\n"));
