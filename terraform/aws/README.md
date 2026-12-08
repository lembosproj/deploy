# Lembos on AWS

A Terraform module that prepares an AWS account for the [Lembos chart](../../charts/lembos). It makes the network, an
EKS cluster in Auto Mode, PostgreSQL, Redis (Valkey), S3 buckets and the services' IAM roles, and outputs the chart's
values for them. Apply it, then install the chart. It works with Terraform 1.7 or later and OpenTofu 1.8 or later.

> [!WARNING]
> A preview. Its tests pass and the lab installs it into Floci's emulated AWS account, but it has not yet been applied
> to a real AWS account. If something differs in yours, please open an issue.

```hcl
provider "aws" {
  region = "eu-west-1"
}

module "lembos" {
  source = "git::https://github.com/lembosproj/deploy.git//terraform/aws?ref=v1.0.0"

  zones = 3
}
```

The module and the chart are released together: use the same tag for both. The region is the provider's.

## What it makes

| Resource               | Settings                                                                                                                                                                                                                                                                          |
|------------------------|-----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| VPC                    | A public and a private subnet in each zone. The public ones hold the NAT gateways and the internet-facing load balancer; the private ones the nodes, PostgreSQL and Redis. A NAT gateway per zone with three zones, one with two                                                  |
| EKS                    | Auto Mode: EKS runs the nodes (`general-purpose` and `system` pools), the load balancers the cluster's Services ask for, and the EBS volumes its claims ask for. Access entries only, with an administrator's for the identity that applies the module. An OIDC provider for IRSA |
| RDS for PostgreSQL     | PostgreSQL 17 in the private subnets, reached only from the cluster's security group, with storage encrypted and `rds.force_ssl` on. Multi-AZ by zones. Deletion protection on, and a final snapshot on destroy                                                                   |
| ElastiCache for Valkey | In the private subnets, reached only from the cluster's security group, with TLS and an AUTH token, encrypted at rest. A replica in another zone by zones, which it fails over to on its own                                                                                      |
| S3                     | Buckets `orchestrator` and `backups`, and `tfstate` where `storage.buckets` asks for it: private, encrypted and versioned, with ACLs off                                                                                                                                          |
| Two IAM roles for IRSA | The Orchestrator's (its bucket) and the Worker's (the `tfstate` bucket where there is one, and `worker_policy_arns`), each assumed by its own ServiceAccount alone                                                                                                                |
| Route 53 private zone  | Only with `dns.private_zone`: the domain answered inside the VPC, for a domain with no public DNS                                                                                                                                                                                 |

The services reach PostgreSQL and Redis over TLS. PostgreSQL is verified against a CA bundle (`sslMode: VerifyFull`):
AWS's RDS bundle, which the install puts in a Secret. ElastiCache's certificate chains to Amazon's public roots, which
the services already trust.

## Zones

`zones` sets how many availability zones the module spreads across, out of the region's. It is the main decision
that affects cost. EKS needs subnets in at least two.

| `zones` | Nodes                                | NAT gateways | PostgreSQL          | Redis                     |
|---------|--------------------------------------|--------------|---------------------|---------------------------|
| `3`     | Spread over three zones by Auto Mode | One per zone | Multi-AZ, a standby | A replica, failed over to |
| `2`     | Spread over two zones by Auto Mode   | One, shared  | No standby          | No replica                |

A standby doubles the cost of PostgreSQL, and a replica that of Redis. To decide without following the zones, set
`postgresql.multi_az` or `redis.high_availability`.

## Before you apply

- **Permissions.** The module makes IAM roles and an OIDC provider, so the identity that applies it needs to create
  them, besides EC2, EKS, RDS, ElastiCache, S3 and Route 53. That identity is also given an administrator's access
  entry on the cluster, which is how the install connects.
- **EKS Auto Mode** is billed per instance on top of EC2's price. It is what lets the module install no node group,
  no load balancer controller and no storage driver.
- **Deletion protection.** RDS refuses to delete the instance while it is on. Set `postgresql.deletion_protection =
  false` and apply before a destroy.

## Installing the chart

[`examples/install`](./examples/install/README.md) does all of this from one configuration: the module, then the
Secrets, the services' databases, cert-manager with a Let's Encrypt issuer, Traefik, KEDA, a StorageClass, the DNS
record in Route 53 and the chart. Start there for a working install. The steps below do the same by hand.

Get credentials for the cluster:

```shell
aws eks update-kubeconfig --region "$(terraform output -raw region)" --name "$(terraform output -raw cluster_name)"
```

Create the three Secrets that `chart_values` names. The passwords go through standard input, so they do not appear in
the shell history or the process list:

```shell
kubectl create namespace lembos
terraform output -raw postgresql_password | kubectl -n lembos create secret generic lembos-postgresql-external \
  --from-file=postgres-password=/dev/stdin
terraform output -raw redis_password | kubectl -n lembos create secret generic lembos-redis-external \
  --from-file=redis-password=/dev/stdin
curl -fsS https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem | kubectl -n lembos create secret generic \
  lembos-database-ca --from-file=ca.crt=/dev/stdin
```

Make the services' databases, `identity` and `orchestrator`. RDS makes only its own, and PostgreSQL is reached only
from inside the VPC, so the example does it with a Job in the cluster ([`databases.tf`](./examples/install/databases.tf)).

Give Auto Mode's EBS driver a default StorageClass, which the Worker's volume and Temporal's claims use (the example's
[`addons.tf`](./examples/install/addons.tf)). Then install the ingress controller. Its Service asks Auto Mode for an
internet-facing Network Load Balancer, which passes TCP through, so Traefik terminates TLS:

```shell
terraform output -raw traefik_values > traefik-values.yaml
helm upgrade --install traefik oci://ghcr.io/traefik/helm/traefik --namespace traefik --create-namespace \
  -f traefik-values.yaml
```

Point the domain and its subdomains at the load balancer's name, as a CNAME:
`kubectl -n traefik get service traefik -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'`.

Then install the chart with the module's values and your own values. Your values set the domain, sign-in, mail, and
where the ingress controller runs (`networkPolicy.ingressController`, here the `traefik` namespace):

```shell
terraform output -raw chart_values > aws-values.yaml
helm upgrade --install lembos oci://ghcr.io/lembosproj/charts/lembos --namespace lembos \
  -f aws-values.yaml -f values.yaml
```

`chart_values` points the Orchestrator at the `orchestrator` bucket. It keeps step transcripts there, under
`transcripts/`, and the Terraform state that Lembos keeps for workflows, under `states/`. It writes both itself, as its
own role, and encrypts them under its key ring first. That key ring is in the Orchestrator's database, so a copy of the
bucket is readable only together with a backup of the database. The bucket is versioned, so a transcript or a state
that is overwritten or removed can still be recovered.

An `AwsAmbient` credential runs as the Worker's role (`worker_role_arn`). The Worker runs Terraform as it, and the
Orchestrator exchanges its session for an EKS cluster's token, so a cluster the Worker built is reached by the role it
gave access to. Give the role what its targets need through `worker_policy_arns`.

## Testing

`terraform test` (or `tofu test`) plans and applies the module against mocked providers, so it needs no AWS account.
The [Terraform workflow](../../.github/workflows/terraform-ci.yml) runs the tests with the oldest and newest Terraform
the module admits, and with OpenTofu. The install example's tests skip the oldest, Terraform 1.7.5, for the reason the
Azure module's README gives; the example is still validated there.

[`examples/small`](./examples/small/main.tf) is the shape for a real apply on an account with little to spend: two
zones, one NAT gateway, the smallest PostgreSQL and Valkey. To test the standby and the replica as well, apply the
module with `zones = 3`.
