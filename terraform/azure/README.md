# Lembos on Azure

A Terraform module that prepares an Azure subscription for the [Lembos chart](../../charts/lembos). It makes the
network, the AKS cluster, PostgreSQL, Redis and a storage account, and outputs the chart's values for them. Apply it,
then install the chart. It works with Terraform 1.7 or later and OpenTofu 1.8 or later.

```hcl
module "lembos" {
  source = "git::https://github.com/lembosproj/deploy.git//terraform/azure?ref=v1.0.0"

  location = "swedencentral"
  zones    = ["1", "2", "3"]
}
```

The module and the chart are released together: use the same tag for both.

## What it makes

| Resource                               | Settings                                                                                                                                                                                                                      |
|----------------------------------------|-------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| Virtual network                        | A `nodes` subnet and a `private-endpoints` subnet. The network security group on `private-endpoints` admits only the cluster, on 5432, 10000 and 443.                                                                         |
| AKS                                    | Azure CNI overlay powered by Cilium, which enforces the chart's NetworkPolicies. Workload identity on. One autoscaled node pool across the zones. Automatic patch upgrades.                                                   |
| Azure Database for PostgreSQL Flexible | PostgreSQL 17 behind a private endpoint, with the `identity` and `orchestrator` databases. `azure.extensions = BTREE_GIN` and `max_connections` for Temporal. Zone-redundant high availability with more than one zone.       |
| Azure Managed Redis                    | Behind a private endpoint. `EnterpriseCluster` (one endpoint), `NoEviction` and TLS. A replica with more than one zone.                                                                                                       |
| Storage account                        | Behind a private endpoint. Entra sign-in only, with no account keys. Containers `orchestrator`, `backups` and `tfstate`. Zone-redundant with more than one zone.                                                              |
| Two public IP addresses                | The ingress address for the domain's DNS records, and the outbound address for other parties' allow-lists. Both stay when the cluster is recreated.                                                                           |
| Three managed identities               | The cluster's own (Network Contributor on the resource group), the Orchestrator's (writes the `orchestrator` container), and the Worker's (for `AzureAmbient` credentials, which the Orchestrator may sign in as too).        |

PostgreSQL, Redis and the storage account have public access turned off. The services connect to the usual public
names. Private DNS zones in the network answer those names with the private endpoints' addresses, so the services can
still verify the certificates (`sslMode: VerifyFull`).

## Zones

`zones` sets how many availability zones the module spreads across. It is the main decision that affects cost.

| `zones`           | Nodes                               | PostgreSQL                                   | Redis                                       | Storage |
|-------------------|-------------------------------------|----------------------------------------------|---------------------------------------------|---------|
| `["1", "2", "3"]` | Spread over three zones             | A standby in a second zone (`ZoneRedundant`) | A replica, which Azure puts in another zone | ZRS     |
| `["1"]`           | One zone                            | No standby                                   | No replica                                  | LRS     |
| `[]`              | No zone, for a region without zones | No standby                                   | No replica                                  | LRS     |

A standby doubles the cost of PostgreSQL. A replica doubles the cost of Redis. To decide without following the zones,
set `postgresql.high_availability` or `redis.high_availability`. A standby needs the General Purpose or Memory
Optimized tier (`GP_…`, `MO_…`). Burstable (`B_…`) has no standby, and the plan refuses that combination.

The nodes spread only as far as their count allows. With three zones, set `aks.min_count` to at least 3, so that each
zone has a node.

## Before you apply

- **Permissions.** The module creates role assignments, so the identity that applies it needs Owner, or Contributor
  together with Role Based Access Control Administrator, on the subscription.
- **Resource providers.** azurerm 5 registers none. Register these once per subscription:

  ```shell
  for namespace in Microsoft.ContainerService Microsoft.DBforPostgreSQL Microsoft.Cache Microsoft.Storage \
    Microsoft.Network Microsoft.ManagedIdentity; do
    az provider register --namespace "$namespace"
  done
  ```

- **Quota.** The defaults need 12 vCPUs of the `Standard_D4s_v5` family for 3 nodes, and up to 24 for 6.
- **Provider settings.** The storage account accepts no account keys, so the `azurerm` provider needs
  `storage_use_azuread = true`. The [small example](./examples/small/main.tf) shows the provider block.

## Installing the chart

[`examples/install`](./examples/install/README.md) does all of this from one configuration: the module, then the
Secrets, cert-manager with a Let's Encrypt issuer, Traefik, KEDA, the DNS record in Cloudflare and the chart. Start
there for a working install. The steps below do the same by hand.

Get credentials for the cluster:

```shell
az aks get-credentials --resource-group "$(terraform output -raw resource_group_name)" \
  --name "$(terraform output -raw cluster_name)"
```

Create the two Secrets that `chart_values` names. The passwords go through standard input, so they do not appear in
the shell history or the process list:

```shell
kubectl create namespace lembos
terraform output -raw postgresql_password | kubectl -n lembos create secret generic lembos-postgresql-external \
  --from-file=postgres-password=/dev/stdin
terraform output -raw redis_password | kubectl -n lembos create secret generic lembos-redis-external \
  --from-file=redis-password=/dev/stdin
```

Install the ingress controller with the fixed address. Point the domain and its subdomains at `ingress_ip`:

```shell
terraform output -raw traefik_values > traefik-values.yaml
helm upgrade --install traefik oci://ghcr.io/traefik/helm/traefik --namespace traefik --create-namespace \
  -f traefik-values.yaml
```

Then install the chart with the module's values and your own values. Your values set the domain, sign-in, mail, and
where the ingress controller runs (`networkPolicy.ingressController`, here the `traefik` namespace):

```shell
terraform output -raw chart_values > azure-values.yaml
helm upgrade --install lembos oci://ghcr.io/lembosproj/charts/lembos --namespace lembos \
  -f azure-values.yaml -f values.yaml
```

`chart_values` points the Orchestrator at the `orchestrator` container. It keeps step transcripts there, under
`transcripts/`, and the Terraform state that Lembos keeps for workflows, under `states/`. It writes both itself, signed
in as its own identity, and encrypts them under its key ring first. That key ring is in the Orchestrator's database, so
a copy of the container is readable only together with a backup of the database. Blob versioning and the 14-day delete
retention apply to that container too, so a transcript or a state that is removed can still be recovered for 14 days.

An `AzureAmbient` credential names the Worker's identity by its client id (`worker_identity`). The Worker runs
Terraform as it, and the Orchestrator signs in as it to exchange it for an AKS cluster's token, so a cluster the
Worker built is reached by the identity it gave access to.

`chart_values` also turns on the chart's rule for a node-local DNS cache, in its Cilium form
(`networkPolicy.dns.nodeLocal`): AKS 1.37 and later answer every pod's DNS on its node (LocalDNS), and under Cilium
only a rule to the host entity reaches it.

## What the module cannot set

- **The nodes' shutdown grace period.** AKS nodes have the kubelet's `shutdownGracePeriod` at `0s`, and AKS does not
  let you change it. So when a node restarts, its pods stop at once instead of within their termination grace. A
  run that was in progress is interrupted, and the Worker that takes it over tries it again. Planned maintenance
  drains the nodes first, so it does not have this problem: `drain_timeout_in_minutes` is longer than the Worker's grace.

## Testing

`terraform test` (or `tofu test`) plans and applies the module against mocked providers, so it needs no Azure
account. The [Terraform workflow](../../.github/workflows/terraform-ci.yml) runs the tests with the oldest and
newest Terraform the module admits, and with OpenTofu. The install example's tests skip the oldest, Terraform 1.7.5:
its test command still plans the module that the tests replace with `override_module`, so they cannot run there. The
example is still validated on 1.7.5.

[`examples/small`](./examples/small/main.tf) is the shape for a real apply on a subscription with little quota: one
node, Burstable PostgreSQL and the smallest Redis. To test the zone-redundant standby and the Redis replica as well,
apply it with `-var 'zones=["1","2","3"]' -var postgresql_sku_name=GP_Standard_D2ds_v5`.
