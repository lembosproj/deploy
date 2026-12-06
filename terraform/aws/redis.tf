# The AUTH token, which ElastiCache takes only with TLS on, as it is here. 16 to 128 printable characters; letters and
# digits avoid the few it refuses.
resource "random_password" "redis" {
  length  = 64
  special = false
}

resource "aws_elasticache_subnet_group" "this" {
  name       = var.name
  subnet_ids = aws_subnet.private[*].id
  tags       = var.tags
}

resource "aws_security_group" "redis" {
  name        = "${var.name}-redis"
  description = "Redis, from the cluster's nodes only."
  vpc_id      = aws_vpc.this.id
  tags        = merge(var.tags, { Name = "${var.name}-redis" })
}

resource "aws_vpc_security_group_ingress_rule" "redis" {
  security_group_id            = aws_security_group.redis.id
  referenced_security_group_id = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = local.redis_port
  to_port                      = local.redis_port
}

resource "aws_elasticache_replication_group" "this" {
  replication_group_id = var.name
  description          = "Lembos: the Portal's sessions and its Data Protection key ring."
  engine               = "valkey"
  engine_version       = var.redis.engine_version
  node_type            = var.redis.node_type
  port                 = local.redis_port
  tags                 = var.tags

  # A replica only where there is another zone to fail over into; the primary moves there on its own.
  num_cache_clusters         = local.redis_high_availability ? 2 : 1
  automatic_failover_enabled = local.redis_high_availability
  multi_az_enabled           = local.redis_high_availability

  subnet_group_name  = aws_elasticache_subnet_group.this.name
  security_group_ids = [aws_security_group.redis.id]

  transit_encryption_enabled = true
  at_rest_encryption_enabled = true
  auth_token                 = random_password.redis.result
}
