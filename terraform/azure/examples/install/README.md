# Lembos on Azure, from one configuration

This example makes a working Lembos install in an Azure subscription. It uses the [module](../../README.md) for the
infrastructure. In the cluster it installs cert-manager with a Let's Encrypt issuer, Traefik, KEDA and the Lembos chart.
It can also make the DNS record in Cloudflare. At the end, the Portal is at `https://portal.<domain>`.

The defaults are the smallest shape: one `Standard_D4s_v5` node, Burstable PostgreSQL and the smallest Redis. That shape
fits a subscription with 4 vCPUs in the region, such as a trial. It costs about €5 to €6 a day while it runs.

## What it makes

| File              | What it makes                                                                                                                           |
|-------------------|-----------------------------------------------------------------------------------------------------------------------------------------|
| `main.tf`         | The module: the network, AKS, PostgreSQL with the services' databases, Redis, storage, identities                                       |
| `kubernetes.tf`   | The Kubernetes and Helm providers, connected with the credentials the module outputs                                                    |
| `access.tf`       | The roles in `worker_roles` for the Worker's identity, which `AzureAmbient` credentials run as                                          |
| `secrets.tf`      | The `lembos` namespace, and Secrets for PostgreSQL, Redis and the mail relay                                                            |
| `certificates.tf` | cert-manager, and a Let's Encrypt `ClusterIssuer` that answers through Traefik                                                          |
| `addons.tf`       | Traefik on the module's fixed ingress address, KEDA for the Worker's scaler, and with `observability` the stack the platform reports to |
| `dns.tf`          | `*.<domain>` pointed at the ingress address, when `cloudflare` names a zone                                                             |
| `lembos.tf`       | The Lembos chart                                                                                                                        |

The chart gets three sets of values. A later set wins where two set the same thing:

1. The module's `chart_values`: PostgreSQL, Redis, transcripts, the identities.
2. This example's: the domain, the issuer, the mail relay, the network policy for Traefik and KEDA, and with
   `observability` where the services send their telemetry, the dashboards and the alerts.
3. Yours, in `values.yaml`: user management, the first administrator, sample data, anything else.

## Before you start

You need:

- An Azure subscription, signed in with `az login`, where you are Owner. The module and `access.tf` give roles,
  which needs Owner or Role Based Access Control Administrator.
- The resource providers registered once:

  ```shell
  for namespace in Microsoft.ContainerService Microsoft.DBforPostgreSQL Microsoft.Cache Microsoft.Storage \
    Microsoft.Network Microsoft.ManagedIdentity; do
    az provider register --namespace "$namespace"
  done
  ```

- 4 vCPUs of the `Standard DSv5 Family` free in the region:
  `az vm list-usage --location swedencentral -o table`.
- Terraform 1.7 or later, or OpenTofu 1.8 or later. kubectl and helm are useful afterwards, but Terraform does not need
  them.
- A domain you can point at an address. With Cloudflare, the example makes the record. You need an API token with
  Zone / DNS / Edit on that zone.
- An SMTP relay. Lembos mails invitations and password resets, so it does not start without one outside Development.
  Brevo's free plan works for a trial. Authenticate your domain there, so mail is not marked as spam.

## Install

Copy this folder out of the repository, or work in it. Its `values.yaml` and `*.tfvars` files, and the state, are
git-ignored. Then:

1. Fill in your settings:

   ```shell
   cp terraform.tfvars.example terraform.tfvars
   cp values.example.yaml values.yaml
   ```

   Edit both. In `values.yaml`, at least set `platform.userManagement.bootstrapAdmin.email`.

2. Put the two secrets in a file of their own, which only you read. Copy the relay's key, then run:

   ```shell
   umask 077 && printf 'mail_password = "%s"\n' "$(pbpaste)" > secrets.auto.tfvars
   ```

   With Cloudflare, copy the token, then run:

   ```shell
   printf 'cloudflare_api_token = "%s"\n' "$(pbpaste)" >> secrets.auto.tfvars
   ```

   On Linux, use `xclip -o` or `wl-paste` instead of `pbpaste`.

3. Make everything: the infrastructure, then what runs in the cluster. This takes about 15 to 20 minutes, most of it
   for the cluster and then for the platform's pods:

   ```shell
   export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
   terraform init
   terraform apply
   ```

   To seed the Azure sample, make the infrastructure first with `terraform apply -target=module.lembos`, then set
   the sample's `clientId` (below), then run `terraform apply`.

4. Without Cloudflare, point `*.<domain>` at the `ingress_ip` output now. Traefik gets its certificates a few minutes
   after the record resolves.

## Sign in

The password is read with kubectl, so add the cluster to your kubeconfig first:

```shell
eval "$(terraform output -raw get_credentials)"
terraform output portal_url
eval "$(terraform output -raw admin_password)"
```

Sign in with the `bootstrapAdmin.email` from `values.yaml` and that password. The first sign-in asks you to set up an
authenticator app, because an installation outside Development requires one for administrators.

`get_credentials` adds the cluster to your kubeconfig as a context named after it, which kubectl and helm use from then
on. Terraform does not need it: its providers connect with the credentials the module outputs.

## Observability

`observability = true` installs a small stack in the cluster, which the platform reports to:

| Release        | What it is                                                                                                     |
|----------------|----------------------------------------------------------------------------------------------------------------|
| `otel-gateway` | The OpenTelemetry collector every service exports to; it also reads the cluster's state and Temporal's metrics |
| `otel-node`    | A collector on each node, for the kubelet's CPU and memory figures per pod                                     |
| `prometheus`   | kube-prometheus-stack: Prometheus, which evaluates the chart's alerts, its Operator, and Grafana               |
| `loki`         | Logs, in one process                                                                                           |
| `tempo`        | Traces, in one process, with the service graph written to Prometheus                                           |

Each store keeps a week on a volume of its own. Grafana answers at `grafana.<domain>`, with the chart's dashboards in
its Lembos folder; it is `admin`, with a password its chart generated:

```shell
terraform output grafana_url
eval "$(terraform output -raw grafana_password)"
```

There is no Alertmanager: the alerts show in Grafana and Prometheus, and where they are sent is yours to choose. A
team that already runs a stack leaves `observability` off and points the chart's `global.otel` at its own collector,
with `grafanaDashboards` and `prometheusRules` turned on where its Grafana and Prometheus Operator look (the chart
README's [Grafana dashboards](../../../../charts/lembos/README.md#grafana-dashboards)).

## The Azure sample

`values.example.yaml` describes how to seed the Northwind sample in your own subscription. It needs three things:

- `worker_roles` gives the Worker's identity Contributor and User Access Administrator on the subscription.
- `sampleData.azure` names a region with room for the sandbox's two nodes, and a Kubernetes version that AKS offers
  there.
- `clientId` is the Worker's client id: `terraform output worker_identity`. It exists only once the infrastructure
  does, and the sample is seeded when the chart is first installed, so install in two applies (step 3).

The platform publishes the sandbox as it seeds it, and builds it at once on two small nodes. Production is seeded as a
draft that nothing is placed in: it needs 12 vCPUs, more than a trial subscription has in a region. What is built is
billed.

## Change and remove

Change `terraform.tfvars` or `values.yaml`, then `terraform apply` again. To change the chart's version, set
`chart = { version = "…" }`.

To remove everything:

1. Tear down in Lembos what it built in Azure, such as the sample's environments. Terraform does not know about those
   resources, so `terraform destroy` leaves them.
2. Run `terraform destroy`. If it stops before it finishes, for example because Azure answers that a server is
   busy, run it again.
3. Delete the state and `secrets.auto.tfvars`, and the cluster's context from your kubeconfig
   (`kubectl config delete-context <cluster_name>`). The state holds the database's and Redis's passwords and
   the relay's key.

## Testing

`terraform test` runs the tests in `tests/` against mocked providers, with the module replaced by its outputs. It needs
no Azure account. The tests check how the example passes the module's outputs to the cluster and the chart. The
module's own tests are in [`../../tests`](../../tests).
