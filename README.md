# Lembos deploy

[![Chart](https://github.com/lembosproj/deploy/actions/workflows/chart-ci.yml/badge.svg?branch=main)](https://github.com/lembosproj/deploy/actions/workflows/chart-ci.yml)
[![Terraform](https://github.com/lembosproj/deploy/actions/workflows/terraform-ci.yml/badge.svg?branch=main)](https://github.com/lembosproj/deploy/actions/workflows/terraform-ci.yml)
[![Release](https://github.com/lembosproj/deploy/actions/workflows/release.yml/badge.svg?branch=main)](https://github.com/lembosproj/deploy/actions/workflows/release.yml)
[![Walkthrough](https://github.com/lembosproj/deploy/actions/workflows/walkthrough.yml/badge.svg?branch=main)](https://github.com/lembosproj/deploy/actions/workflows/walkthrough.yml)
[![Upgrade](https://github.com/lembosproj/deploy/actions/workflows/upgrade.yml/badge.svg?branch=main)](https://github.com/lembosproj/deploy/actions/workflows/upgrade.yml)

Installs [Lembos](https://github.com/lembosproj/platform), the Internal Developer Platform. The platform repository
builds and publishes the images; this one installs them.

The [chart README](./charts/lembos/README.md) has the install command and the values every install needs. The
[releases](https://github.com/lembosproj/deploy/releases) list each chart release, with the platform release it
installs.

## Getting started

Run the whole platform on your machine, installed the way an AWS install is: [Floci](https://github.com/floci-io/floci) plays an AWS
account in Docker, and the app host applies [`terraform/aws`](./terraform/aws)'s install example to it, this
repository's chart included:

```shell
aspire start
```

You need Docker with about 4 CPUs and 12 GiB to spare, the .NET 10 SDK and the [Aspire CLI](https://aspire.dev)
with a trusted developer certificate. The Portal is then at `https://portal.dev.localhost:4433`. The
[chart README](./charts/lembos/README.md#running-locally-with-aspire) walks through it: signing in, starting again
from nothing, and what to look at when something is wrong.

From there, the [walkthrough on lembos.dev](https://lembos.dev/docs/walkthrough) takes the quickstart from empty to a service
running with its cache, all through the Portal. It is also a test here, and runs on its own:

```shell
aspire/Lembos.Deploy.Walkthrough/run.sh --fresh      # aspire\Lembos.Deploy.Walkthrough\run.cmd --fresh on Windows
```

## What is here

| Path                                                        | What                                                                                                                                                                                            |
|-------------------------------------------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| [`aspire`](./aspire/Lembos.Deploy.AppHost)                  | The getting-started app host: an AWS account in Floci, a mail relay, and the install of this chart into the account with `terraform/aws`                                                        |
| [`aspire/…Upgrade`](./aspire/Lembos.Deploy.Upgrade)         | The upgrade test: the last release installed in the lab with the Northwind sample, this checkout over it, and a check that nothing was lost                                                     |
| [`aspire/…Walkthrough`](./aspire/Lembos.Deploy.Walkthrough) | The lembos.dev walkthrough as a Playwright test against that app host's quickstart, and the source of its screenshots                                                                           |
| [`charts/lembos`](./charts/lembos)                          | The Helm chart: the four services, a setup job that makes every Secret and key, and PostgreSQL, Redis and Temporal — simple, highly available or external                                       |
| [`scripts`](./scripts)                                      | The platform contract's copy (`sync-platform-schema.sh`), the refusal and alert tests, and `lab-env` and `lab-reset` for the app host's lab, each as `.sh` and `.cmd`                           |
| [`terraform/azure`](./terraform/azure)                      | A Terraform module that prepares Azure for the chart: network, AKS, PostgreSQL, Redis and storage across availability zones, with the chart's values as outputs                                 |
| [`terraform/aws`](./terraform/aws)                          | A Terraform module that prepares AWS for the chart: network, EKS in Auto Mode, PostgreSQL, Valkey, S3 and the services' IAM roles across availability zones, with the chart's values as outputs |

## Versions

The chart and the platform are released apart:

| Version                  | Set by                                     | Names                                                            |
|--------------------------|--------------------------------------------|------------------------------------------------------------------|
| The chart's `version`    | Semantic release, from the commits on main | `oci://ghcr.io/lembosproj/charts/lembos`                         |
| The chart's `appVersion` | `Chart.yaml`, changed in a reviewed change | `ghcr.io/lembosproj/platform/<component>`, published by platform |

So a chart fix ships without a platform release; the chart README's [Releases](./charts/lembos/README.md#releases)
says how a release is decided.

## Contributing

Read [the contribution documentation](./CONTRIBUTING.md) and [the Code of Conduct](https://github.com/lembosproj/.github/blob/main/CODE_OF_CONDUCT.md).

## License

[Apache-2.0](./LICENSE).
