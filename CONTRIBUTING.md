# Contributing to Lembos deploy

Thank you for your interest in contributing to Lembos! Contributions are made under our
[Contributor License Agreement (CLA)](./CLA.md). CLA assistant comments on your first pull request with a link to sign
it, once for every Lembos repository, and the `license/cla` check passes when you have.

## How to contribute

1. Fork the repository and create your branch.
2. Run the same checks as CI (below).
3. Open a pull request with a conventional title prefix (`feat:`, `fix:`, `docs:`, `chore:` and so on), because the
   prefix decides whether the chart is released. Fill in the template.

Small fixes, such as a typo, need no issue first.

Changes to the platform itself, its services, images and configuration contract, belong in
[lembosproj/platform](https://github.com/lembosproj/platform). This repository installs what that one publishes.

## Before you open a pull request

Run these first:

```shell
helm repo add dandydeveloper https://dandydeveloper.github.io/charts
helm repo add temporal https://go.temporal.io/helm-charts
helm dependency build charts/lembos
helm lint charts/lembos -f charts/lembos/ci/default-values.yaml
scripts/test-refusals.sh
```

The `Chart` workflow also renders every values file through `kubeconform -strict`, checks and tests the alert rules
with `promtool`, compares the `platform` schema with the platform's published contract, and builds the app host;
`.github/workflows/chart.yml` has each command. The `Markdownlint` workflow lints every Markdown file with
`.markdownlint.json`.

What we look for:

- Comments say why, never what.
- A new refusal comes with a case in `scripts/test-refusals.sh`, and a changed alert with a case in
  `ci/alerts/rules.test.yaml`.
- A chart dependency moves in `Chart.yaml` and `Chart.lock` together (`helm dependency update`), for a clear reason.

The `platform` section of `values.yaml` follows the platform's `PlatformConfig`: CI compares it with the contract the
platform publishes, and `scripts/sync-platform-schema.sh` copies it. A secret added to the setup job needs the matching
change to the platform's `LocalSetupSpec`, which nothing checks; the reviewer does.

## Releases

The commits decide when the chart is released (the chart README's [Releases](./charts/lembos/README.md#releases)).

## Suggest a change

Open an issue with:

- A clear title and description of the suggestion
- The cluster, controller or cloud it concerns, when it is specific to one
- Whether you're interested in implementing it yourself

## Code of Conduct

Please follow our [Code of Conduct](https://github.com/lembosproj/.github/blob/main/CODE_OF_CONDUCT.md).
