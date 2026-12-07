# Lembos on AWS, from one configuration

This example makes a working Lembos install in an AWS account. It uses the [module](../../README.md) for the
infrastructure. In the cluster it makes the services' databases, then installs cert-manager with a Let's Encrypt
issuer, Traefik, KEDA and the Lembos chart. It can also make the DNS record in Route 53. At the end, the Portal is at
`https://portal.<domain>`.

The defaults are the smallest shape: two zones, one NAT gateway, `db.t4g.micro` PostgreSQL and `cache.t4g.micro`
Valkey, and nodes that EKS Auto Mode sizes to the pods.

## What it makes

| File              | What it makes                                                                                                                                       |
|-------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------|
| `main.tf`         | The module: the network, EKS in Auto Mode, PostgreSQL, Valkey, the buckets, the IAM roles                                                           |
| `kubernetes.tf`   | The Kubernetes and Helm providers, connected with what the module outputs and a token from the AWS CLI                                              |
| `secrets.tf`      | The `lembos` namespace, and Secrets for PostgreSQL, Redis, the database CA and the mail relay                                                       |
| `databases.tf`    | The services' two databases, made by a Job in the cluster, inside the VPC                                                                           |
| `certificates.tf` | cert-manager and a Let's Encrypt `ClusterIssuer`, or the certificate you give Traefik instead                                                       |
| `addons.tf`       | Traefik behind the load balancer Auto Mode makes for it, KEDA, the default StorageClass, and with `observability` the stack the platform reports to |
| `dns.tf`          | `*.<domain>` pointed at Traefik's load balancer in Route 53, when a zone is given                                                                   |
| `lembos.tf`       | The Lembos chart                                                                                                                                    |

The chart gets three sets of values. A later set wins where two set the same thing:

1. The module's `chart_values`: PostgreSQL, Redis, transcripts, the IRSA roles.
2. This example's: the domain and its port, the issuer, the mail relay, the network policy for Traefik and KEDA, and
   with `observability` where the services send their telemetry, the dashboards and the alerts.
3. Yours, in `values.yaml`: user management, the first administrator, sample data, anything else.

## Before you start

You need:

- An AWS account, with the AWS CLI signed in (`aws sts get-caller-identity`) as an identity that may make IAM roles,
  and a region set (`AWS_REGION`). The providers that reach the cluster call `aws eks get-token`, so the CLI must be
  on the path.
- Terraform 1.7 or later, or OpenTofu 1.8 or later. kubectl and helm are useful afterwards, but Terraform does not need
  them.
- A domain you can point at a load balancer's name. With its public zone in Route 53 in this account, the example makes
  the record.
- An SMTP relay. Lembos mails invitations and password resets, so it does not start without one outside Development.
  Amazon SES works, once its sandbox has been lifted for your domain.

## Install

Copy this folder out of the repository, or work in it. Its `values.yaml` and `*.tfvars` files, and the state, are
git-ignored. Then:

1. Fill in your settings:

   ```shell
   cp terraform.tfvars.example terraform.tfvars
   cp values.example.yaml values.yaml
   ```

   Edit both. In `values.yaml`, at least set `platform.userManagement.bootstrapAdmin.email`.

2. Put the relay's password in a file of its own, which only you read. Copy it, then run:

   ```shell
   umask 077 && printf 'mail_password = "%s"\n' "$(pbpaste)" > secrets.auto.tfvars
   ```

   On Linux, use `xclip -o` or `wl-paste` instead of `pbpaste`.

3. Make everything: the infrastructure, then what runs in the cluster:

   ```shell
   terraform init
   terraform apply
   ```

4. Without a Route 53 zone, point `*.<domain>` at the `ingress_address` output now, as a CNAME. Traefik gets its
   certificates a few minutes after the record resolves.

## Sign in

The password is read with kubectl, so add the cluster to your kubeconfig first:

```shell
eval "$(terraform output -raw get_credentials)"
terraform output portal_url
eval "$(terraform output -raw admin_password)"
```

Sign in with the `bootstrapAdmin.email` from `values.yaml` and that password. The first sign-in asks you to set up an
authenticator app, because an installation outside Development requires one for administrators.

## A domain with no public DNS, and your own certificate

For a domain that only the VPC knows, set `private_dns = true`: the module makes a private zone for it, and the example
points its wildcard at Traefik's load balancer, so the services reach the platform's names inside the VPC. Let's
Encrypt cannot reach such a domain, so give Traefik a certificate for it instead, which installs no cert-manager:

```hcl
certificate = {
  certificate = file("tls.crt")
  private_key = file("tls.key")
}
```

On another port than 443, set `https_port`: Traefik answers on it, and the chart puts it in every origin it derives.
Plain HTTP answers on `http_port`, 80, only to redirect to HTTPS and to let Let's Encrypt's challenge through. With a
certificate of your own, `http_port = null` opens no plain HTTP port.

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

## Change and remove

Change `terraform.tfvars` or `values.yaml`, then `terraform apply` again. To change the chart's version, set
`chart = { version = "…" }`.

To remove everything:

1. Tear down in Lembos what it built in AWS, such as the sample's environments. Terraform does not know about those
   resources, so `terraform destroy` leaves them.
2. Turn off PostgreSQL's deletion protection: set `postgresql = { deletion_protection = false, … }` and apply.
3. Run `terraform destroy`. It removes Traefik first, so EKS deletes its load balancer while the cluster still runs.
   RDS keeps a final snapshot, `<name>-final`, which you delete yourself when you no longer need it.
4. Delete the state and `secrets.auto.tfvars`. The state holds the database's and Redis's passwords and the relay's.
