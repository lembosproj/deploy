locals {
  # The region is the provider's, so one module never builds across two of them.
  region = data.aws_region.current.region
  zones  = slice(data.aws_availability_zones.available.names, 0, var.zones)

  # Three zones is what makes a standby worth having: in two, losing one leaves no room to fail over into twice.
  multi_zone = var.zones > 2

  postgresql_multi_az     = coalesce(var.postgresql.multi_az, local.multi_zone)
  redis_high_availability = coalesce(var.redis.high_availability, local.multi_zone)

  # The chart's names: <release>-<component> is each service's ServiceAccount, and the two Secrets are the ones the
  # outputs' chart values point existingSecret at.
  service_accounts = {
    orchestrator = "${var.kubernetes.release_name}-orchestrator"
    worker       = "${var.kubernetes.release_name}-worker"
  }
  postgresql_secret = "${var.kubernetes.release_name}-postgresql-external"
  redis_secret      = "${var.kubernetes.release_name}-redis-external"

  # The Orchestrator's own bucket, for transcripts and kept state. Kept apart from storage.buckets: the chart's values
  # name it, so it cannot be left out.
  buckets = toset(concat(["orchestrator"], var.storage.buckets))

  redis_port = 6379
}

data "aws_region" "current" {}

# Only the zones the account can use now: a zone being retired or one that needs opting into is left out.
data "aws_availability_zones" "available" {
  state = "available"

  filter {
    name   = "opt-in-status"
    values = ["opt-in-not-required"]
  }
}

# S3 bucket names are global across AWS.
resource "random_string" "suffix" {
  length  = 6
  special = false
  upper   = false
}
