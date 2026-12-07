# Lembos deploy — guide for Claude

Installs Lembos, whose source lives in [lembosproj/platform](https://github.com/lembosproj/platform). This
repository never builds an image: the chart pulls `ghcr.io/lembosproj/platform/<component>:<appVersion>`, which the
platform publishes. Read [README.md](./README.md) for the layout and the versioning.

## Commands

```shell
helm repo add dandydeveloper https://dandydeveloper.github.io/charts
helm repo add temporal https://go.temporal.io/helm-charts
helm dependency build charts/lembos                                   # what Chart.lock pins; needed to render
helm lint charts/lembos -f charts/lembos/ci/default-values.yaml
dotnet build Lembos.Deploy.slnx                                       # the getting-started app host
aspire start / aspire stop                                            # Floci + terraform/aws + this chart; Docker must be up
scripts/lab-reset.sh                                                  # the lab from nothing on the next start
```

The app host's `lembos-install` applies `terraform/aws/examples/install` to Floci, an AWS emulator, with **this
directory's** chart, `aspire/Lembos.Deploy.AppHost/lembos-install/terraform.tfvars` and `values.aspire.yaml`, at
`appVersion`, under `*.dev.localhost:4433` with the AppHost's developer certificate. Floci answers AWS's own names
from its own CA; nothing in the module, the example or the chart is set for it, and the lab keeps it that way: a gap
is closed in the app host or upstream in Floci. `source scripts/lab-env.sh` points kubectl at the lab's cluster and
adds `k` (kubectl in `lembos`); the administrator's password is the `admin-password` parameter in the dashboard. The
example's `observability` stack runs in the `observability` namespace: Grafana at `grafana.dev.localhost:4433` (`admin`,
`lembos-grafana-password`), and `scripts/test-alerts.sh` reads its Prometheus through the API server.

`.github/workflows/chart.yml` also renders every values file through `kubeconform -strict`; copy its loop to
reproduce a failure.

## Rules

- **The chart follows the platform, never leads it.** The `platform` section of `values.yaml` mirrors the
  platform's `PlatformConfig`, and the setup job's Secrets mirror its `LocalSetupSpec`. CI compares the
  `platform` section of `values.schema.json` with the contract the platform publishes; nothing compares the
  Secrets. A change to either starts in the platform repository and is carried here by hand.
- **`appVersion` names a published platform release.** Bump it to adopt one; the chart's own `version` is
  decided by semantic-release from the commit prefixes (`release.config.mjs`) and is never edited.
- **A dependency moves in `Chart.yaml` and `Chart.lock` together** (`helm dependency update`), in one change.
- **Comments say why**, as in the platform's `docs/code-conventions.md`; the chart's templates and values are
  the reference for density.
- **Docs travel with the chart.** A value added or changed is described in `values.yaml` and, when it changes
  how an install is shaped, in `charts/lembos/README.md`. Markdown must pass `markdownlint` with
  `.markdownlint.json`.

## Commits

Conventional prefixes — `feat:`, `fix:`, `perf:`, `refactor:`, `docs:`, `chore:` — with a body explaining why.
A breaking change also says `BREAKING CHANGE:` in the footer, because that is where the release reads it. PRs
follow `.github/pull_request_template.md`.
