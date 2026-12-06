# The module planned and applied against mocked providers: no account, no cost.

mock_provider "aws" {
  mock_data "aws_region" {
    defaults = {
      region = "eu-west-1"
    }
  }

  mock_data "aws_availability_zones" {
    defaults = {
      names = ["eu-west-1a", "eu-west-1b", "eu-west-1c"]
    }
  }

  # The provider checks that an ARN it is given has an ARN's shape, even while mocked, so every ARN another resource
  # takes is mocked in its real shape.
  mock_resource "aws_iam_role" {
    defaults = {
      arn = "arn:aws:iam::000000000000:role/lembos"
    }
  }

  mock_resource "aws_iam_openid_connect_provider" {
    defaults = {
      arn = "arn:aws:iam::000000000000:oidc-provider/oidc.eks.eu-west-1.amazonaws.com/id/0000"
    }
  }

  mock_resource "aws_eks_cluster" {
    defaults = {
      arn      = "arn:aws:eks:eu-west-1:000000000000:cluster/lembos"
      endpoint = "https://0000.gr7.eu-west-1.eks.amazonaws.com"
      # Every attribute, since OpenTofu refuses a partial object.
      certificate_authority = [{ data = "Y2E=" }]
      identity              = [{ oidc = [{ issuer = "https://oidc.eks.eu-west-1.amazonaws.com/id/0000" }] }]
    }
  }

  mock_resource "aws_s3_bucket" {
    defaults = {
      arn = "arn:aws:s3:::lembos-bucket"
    }
  }

  mock_resource "aws_db_instance" {
    defaults = {
      address = "lembos.abcdefghijkl.eu-west-1.rds.amazonaws.com"
      port    = 5432
    }
  }

  mock_resource "aws_elasticache_replication_group" {
    defaults = {
      primary_endpoint_address = "master.lembos.abcdef.euw1.cache.amazonaws.com"
    }
  }
}

mock_provider "random" {
  # ElastiCache checks an AUTH token's length even while mocked.
  mock_resource "random_password" {
    defaults = {
      result = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
    }
  }
}

# ── Zones ──

run "three_zones_put_a_standby_in_another_zone" {
  command = plan

  assert {
    condition     = length(aws_subnet.private) == 3 && length(aws_subnet.public) == 3
    error_message = "Each of the three zones has a public and a private subnet."
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 3
    error_message = "Each zone has its own NAT gateway, so losing one zone does not cut the others off."
  }

  assert {
    condition     = aws_db_instance.this.multi_az
    error_message = "PostgreSQL is Multi-AZ with three zones."
  }

  assert {
    condition     = aws_elasticache_replication_group.this.num_cache_clusters == 2 && aws_elasticache_replication_group.this.automatic_failover_enabled
    error_message = "Redis keeps a replica it fails over to with three zones."
  }
}

run "two_zones_keep_no_standby" {
  command = plan

  variables {
    zones = 2
  }

  assert {
    condition     = length(aws_nat_gateway.this) == 1
    error_message = "Two zones share one NAT gateway."
  }

  assert {
    condition     = !aws_db_instance.this.multi_az
    error_message = "PostgreSQL keeps no standby with two zones."
  }

  assert {
    condition     = aws_elasticache_replication_group.this.num_cache_clusters == 1 && !aws_elasticache_replication_group.this.automatic_failover_enabled
    error_message = "Redis keeps no replica with two zones."
  }
}

run "a_standby_can_be_asked_for_in_two_zones" {
  command = plan

  variables {
    zones      = 2
    postgresql = { multi_az = true }
    redis      = { high_availability = true }
  }

  assert {
    condition     = aws_db_instance.this.multi_az && aws_elasticache_replication_group.this.num_cache_clusters == 2
    error_message = "An asked-for standby is kept whatever the zones say."
  }
}

# Why: EKS refuses a cluster whose subnets are in one zone only when it is created, long into the apply.
run "one_zone_is_refused" {
  command = plan

  variables {
    zones = 1
  }

  expect_failures = [var.zones]
}

run "auto_mode_turns_on_all_three_capabilities" {
  command = plan

  assert {
    condition = (
      aws_eks_cluster.this.compute_config[0].enabled
      && aws_eks_cluster.this.kubernetes_network_config[0].elastic_load_balancing[0].enabled
      && aws_eks_cluster.this.storage_config[0].block_storage[0].enabled
      && !aws_eks_cluster.this.bootstrap_self_managed_addons
    )
    error_message = "EKS Auto Mode takes compute, load balancing and block storage on together, with no self-managed add-ons."
  }
}

# Why: a database or cache a public address reaches is one leaked password from anyone's.
run "the_data_services_are_private_and_encrypted" {
  command = plan

  assert {
    condition     = !aws_db_instance.this.publicly_accessible && aws_db_instance.this.storage_encrypted
    error_message = "PostgreSQL has no public address and its storage is encrypted."
  }

  assert {
    condition     = one([for parameter in aws_db_parameter_group.this.parameter : parameter.value if parameter.name == "rds.force_ssl"]) == "1"
    error_message = "PostgreSQL refuses connections without TLS."
  }

  assert {
    condition     = aws_elasticache_replication_group.this.transit_encryption_enabled && aws_elasticache_replication_group.this.at_rest_encryption_enabled
    error_message = "Redis is encrypted in transit, so its AUTH token never crosses the network in clear, and at rest."
  }

  assert {
    condition     = alltrue([for block in aws_s3_bucket_public_access_block.this : block.block_public_acls && block.restrict_public_buckets])
    error_message = "No bucket can be made public."
  }
}

# ── Buckets and roles ──

run "the_orchestrator_bucket_is_always_made" {
  command = plan

  variables {
    storage = { buckets = [] }
  }

  assert {
    condition     = keys(aws_s3_bucket.this) == ["orchestrator"]
    error_message = "The Orchestrator's bucket is made even where storage.buckets lists no other."
  }
}

run "orchestrator_in_storage_buckets_is_refused" {
  command = plan

  variables {
    storage = { buckets = ["orchestrator"] }
  }

  expect_failures = [var.storage]
}

run "each_role_trusts_its_own_service_account" {
  command = apply

  variables {
    kubernetes = { namespace = "platform", release_name = "idp" }
  }

  assert {
    condition     = jsondecode(aws_iam_role.service["worker"].assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.eu-west-1.amazonaws.com/id/0000:sub"] == "system:serviceaccount:platform:idp-worker"
    error_message = "The Worker's role is assumed by the release's Worker ServiceAccount alone."
  }

  assert {
    condition     = jsondecode(aws_iam_role.service["orchestrator"].assume_role_policy).Statement[0].Condition.StringEquals["oidc.eks.eu-west-1.amazonaws.com/id/0000:sub"] == "system:serviceaccount:platform:idp-orchestrator"
    error_message = "The Orchestrator's role is assumed by the release's Orchestrator ServiceAccount alone."
  }
}

# Why: a Worker that could write the Orchestrator's bucket could rewrite any run's transcript.
run "the_worker_reaches_the_state_bucket_only" {
  command = apply

  variables {
    storage = { buckets = ["backups", "tfstate"] }
  }

  assert {
    condition     = length(aws_iam_role_policy.buckets["worker"].policy) > 0 && !strcontains(aws_iam_role_policy.buckets["worker"].policy, aws_s3_bucket.this["orchestrator"].bucket)
    error_message = "The Worker's policy names the tfstate bucket and not the Orchestrator's."
  }
}

# Why: an empty state bucket nobody pointed a target at was made in every install, and read as something Lembos needed.
run "by_default_there_is_no_state_bucket_and_the_worker_has_no_bucket_policy" {
  command = plan

  assert {
    condition     = !contains(keys(aws_s3_bucket.this), "tfstate")
    error_message = "The tfstate bucket is made only where storage.buckets asks for it."
  }

  assert {
    condition     = !contains(keys(aws_iam_role_policy.buckets), "worker")
    error_message = "With no tfstate bucket, the Worker is given no bucket at all."
  }
}

# ── DNS ──

run "no_private_zone_by_default" {
  command = plan

  assert {
    condition     = length(aws_route53_zone.private) == 0
    error_message = "A public domain resolves everywhere, so no private zone is made unless asked for."
  }
}

run "a_private_zone_without_a_domain_is_refused" {
  command = plan

  variables {
    dns = { private_zone = true }
  }

  expect_failures = [var.dns]
}

# ── Chart values ──
#
# The outputs are the chart's values, so their names must be the chart's.

run "chart_values_name_the_charts_keys" {
  command = apply

  variables {
    kubernetes = { namespace = "platform", release_name = "idp" }
  }

  assert {
    condition     = yamldecode(output.chart_values).postgresql.external.host == "lembos.abcdefghijkl.eu-west-1.rds.amazonaws.com"
    error_message = "The chart reaches PostgreSQL at the instance's address."
  }

  assert {
    condition     = yamldecode(output.chart_values).postgresql.external.sslMode == "VerifyFull"
    error_message = "The chart verifies PostgreSQL's certificate and its name."
  }

  assert {
    condition     = yamldecode(output.chart_values).postgresql.external.ca.secretName == output.secret_names.database_ca.name
    error_message = "The CA the chart verifies PostgreSQL against is the Secret the install makes."
  }

  assert {
    condition     = yamldecode(output.chart_values).postgresql.external.existingSecret == "idp-postgresql-external"
    error_message = "The PostgreSQL Secret is named after the release."
  }

  assert {
    condition     = yamldecode(output.chart_values).redis.external.tls && yamldecode(output.chart_values).redis.external.existingSecret == "idp-redis-external"
    error_message = "The chart reaches Redis over TLS, with the release's Secret."
  }

  assert {
    condition     = yamldecode(output.chart_values).transcripts.external.provider == "s3" && yamldecode(output.chart_values).transcripts.external.region == "eu-west-1"
    error_message = "Transcripts go to the Orchestrator's bucket in S3, in the provider's region."
  }

  assert {
    condition     = yamldecode(output.chart_values).worker.serviceAccount.annotations["eks.amazonaws.com/role-arn"] == aws_iam_role.service["worker"].arn
    error_message = "The Worker's ServiceAccount names its role, for IRSA."
  }

  assert {
    condition     = yamldecode(output.chart_values).global.forwardedHeaders.knownNetworks == ["10.40.0.0/16"]
    error_message = "Forwarded headers are trusted from the VPC, where the ingress controller's pods are."
  }
}

run "traefik_asks_auto_mode_for_a_network_load_balancer" {
  command = apply

  assert {
    condition     = yamldecode(output.traefik_values).service.spec.loadBalancerClass == "eks.amazonaws.com/nlb"
    error_message = "Traefik's Service names Auto Mode's load balancer class."
  }
}
