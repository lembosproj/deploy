# Lembos deploy

Installs [Lembos](https://github.com/lembosproj/platform), the Internal Developer Platform. The platform repository
builds and publishes the images; this one installs them.

The [chart README](./charts/lembos/README.md) has the install command and the values every install needs. The
[releases](https://github.com/lembosproj/deploy/releases) list each chart release, with the platform release it
installs.

## Getting started

Run the whole platform on your machine: a k3s cluster in Docker with this repository's chart and Temporal installed
into it, PostgreSQL, Redis and MailPit beside it as Aspire resources, and Grafana over its traces, logs and metrics:

```shell
aspire start
```

You need Docker with about 4 CPUs and 8 GiB to spare, the .NET 10 SDK and the [Aspire CLI](https://aspire.dev)
with a trusted developer certificate. The Portal is then at `https://portal.dev.localhost:9433` and Grafana at
`http://localhost:3000`. The [chart README](./charts/lembos/README.md#running-locally-with-aspire) walks
through it: signing in, the dashboards, and what to look at when something is wrong.

From there, the [walkthrough on lembos.dev](https://lembos.dev/docs/walkthrough) takes the quickstart from empty to a service
running with its database and cache, all through the Portal. It is also a test here, and runs on its own:

```shell
aspire/Lembos.Deploy.Walkthrough/run.sh --fresh
```

## What is here

| Path                                                        | What                                                                                                                                                            |
|-------------------------------------------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------|
| [`aspire`](./aspire/Lembos.Deploy.AppHost)                  | The getting-started app host: k3s, this chart, its dependencies and an observability stack as Aspire resources                                                  |
| [`aspire/…Walkthrough`](./aspire/Lembos.Deploy.Walkthrough) | The lembos.dev walkthrough as a Playwright test against that app host's quickstart, and the source of its screenshots                                           |
| [`charts/lembos`](./charts/lembos)                          | The Helm chart: the four services, a setup job that makes every Secret and key, and PostgreSQL, Redis and Temporal — simple, highly available or external       |
| [`scripts`](./scripts)                                      | The platform contract's copy (`sync-platform-schema.sh`), the refusal and alert tests, and `k3s-env.sh` for the app host's cluster                              |
| [`terraform/azure`](./terraform/azure)                      | A Terraform module that prepares Azure for the chart: network, AKS, PostgreSQL, Redis and storage across availability zones, with the chart's values as outputs |

## Versions

The chart and the platform are released apart:

| Version                  | Set by                                     | Names                                                            |
|--------------------------|--------------------------------------------|------------------------------------------------------------------|
| The chart's `version`    | Semantic release, from the commits on main | `oci://ghcr.io/lembosproj/charts/lembos`                         |
| The chart's `appVersion` | `Chart.yaml`, changed in a reviewed change | `ghcr.io/lembosproj/platform/<component>`, published by platform |

So a chart fix ships without a platform release; the chart README's [Releases](./charts/lembos/README.md#releases)
says how a release is decided.

## Contributing

Read [the contribution documentation](./CONTRIBUTING.md) and [the Code of Conduct](./CODE-OF-CONDUCT.md).

## License

[Apache-2.0](./LICENSE).
