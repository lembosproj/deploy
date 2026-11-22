# Lembos on Azure, from one configuration

This example makes a working Lembos install in an Azure subscription. It uses the [module](../../README.md) for the
infrastructure. In the cluster it installs cert-manager with a Let's Encrypt issuer, Traefik, KEDA and the Lembos chart.
It can also make the DNS record in Cloudflare. At the end, the Portal is at `https://portal.<domain>`.

The defaults are the smallest shape: one `Standard_D4s_v5` node, Burstable PostgreSQL and the smallest Redis. That shape
fits a subscription with 4 vCPUs in the region, such as a trial. It costs about €5 to €6 a day while it runs.

## What it makes

| File              | What it makes                                                                                     |
|-------------------|---------------------------------------------------------------------------------------------------|
| `main.tf`         | The module: the network, AKS, PostgreSQL with the services' databases, Redis, storage, identities |
| `kubeconfig.tf`   | Reads the cluster's credentials for the providers, and writes `./kubeconfig` for kubectl and helm |
| `access.tf`       | The roles in `worker_roles` for the Worker's identity, which `AzureAmbient` credentials run as    |
| `secrets.tf`      | The `lembos` namespace, and Secrets for PostgreSQL, Redis and the mail relay                      |
| `certificates.tf` | cert-manager, and a Let's Encrypt `ClusterIssuer` that answers through Traefik                    |
| `addons.tf`       | Traefik on the module's fixed ingress address, and KEDA for the Worker's scaler                   |
| `dns.tf`          | `*.<domain>` pointed at the ingress address, when `cloudflare` names a zone                       |
| `lembos.tf`       | The Lembos chart                                                                                  |

The chart gets three sets of values. A later set wins where two set the same thing:

1. The module's `chart_values`: PostgreSQL, Redis, transcripts, the identities.
2. This example's: the domain, the issuer, the mail relay, the network policy for Traefik and KEDA.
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

Copy this folder out of the repository, or work in it. Its `kubeconfig`, `values.yaml` and `*.tfvars` files, and the
state, are git-ignored. Then:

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

3. Make the infrastructure first. The cluster's credentials are read when Terraform plans, so the cluster must exist
   before the rest is planned. This takes about 10 minutes:

   ```shell
   export ARM_SUBSCRIPTION_ID="$(az account show --query id -o tsv)"
   terraform init
   terraform apply -target=module.lembos
   ```

4. Make everything else. This takes about 5 to 10 minutes, most of it waiting for the platform's pods:

   ```shell
   terraform apply
   ```

5. Without Cloudflare, point `*.<domain>` at the `ingress_ip` output now. Traefik gets its certificates a few minutes
   after the record resolves.

## Sign in

```shell
terraform output portal_url
eval "$(terraform output -raw admin_password)"
```

Sign in with the `bootstrapAdmin.email` from `values.yaml` and that password. The first sign-in asks you to set up an
authenticator app, because an installation outside Development requires one for administrators.

For kubectl and helm, use `export KUBECONFIG="$(terraform output -raw kubeconfig)"`.

## The Azure sample

`values.example.yaml` describes how to seed the Northwind sample in your own subscription. It needs three things:

- `worker_roles` gives the Worker's identity Contributor and User Access Administrator on the subscription.
- `sampleData.azure` names a region with room for the sandbox's two nodes, and a Kubernetes version that AKS offers
  there.
- `clientId` is the Worker's client id: `terraform output worker_identity`. You can set it only after step 3, so turn
  the sample on before step 4.

The platform publishes the sandbox as it seeds it, and builds it at once on two small nodes. Production is seeded as a
draft that nothing is placed in: it needs 12 vCPUs, more than a trial subscription has in a region. What is built is
billed.

## Change and remove

Change `terraform.tfvars` or `values.yaml`, then `terraform apply` again. To change the chart's version, set
`chart = { version = "…" }`.

To remove everything:

1. Tear down in Lembos what it built in Azure, such as the sample's environments. Terraform does not know about those
   resources, so `terraform destroy` leaves them.
2. Run `terraform destroy`.
3. Delete the state, `secrets.auto.tfvars` and `kubeconfig`. The state holds the database's and Redis's passwords and
   the relay's key.

## Testing

`terraform test` runs the tests in `tests/` against mocked providers, with the module replaced by its outputs. It needs
no Azure account. The tests check how the example passes the module's outputs to the cluster and the chart. The
module's own tests are in [`../../tests`](../../tests).
