resource "random_password" "postgresql" {
  length  = 32
  special = false
}

resource "aws_db_subnet_group" "this" {
  name       = var.name
  subnet_ids = aws_subnet.private[*].id
  tags       = var.tags
}

# The nodes are in the cluster's security group, so that group alone may connect.
resource "aws_security_group" "postgresql" {
  name        = "${var.name}-postgresql"
  description = "PostgreSQL, from the cluster's nodes only."
  vpc_id      = aws_vpc.this.id
  tags        = merge(var.tags, { Name = "${var.name}-postgresql" })
}

resource "aws_vpc_security_group_ingress_rule" "postgresql" {
  security_group_id            = aws_security_group.postgresql.id
  referenced_security_group_id = aws_eks_cluster.this.vpc_config[0].cluster_security_group_id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

# TLS only: every connection is encrypted, as the chart's VerifyFull assumes. Temporal's schema uses btree_gin, which
# RDS allows without listing it.
resource "aws_db_parameter_group" "this" {
  name   = "${var.name}-postgres${split(".", var.postgresql.engine_version)[0]}"
  family = "postgres${split(".", var.postgresql.engine_version)[0]}"
  tags   = var.tags

  parameter {
    name  = "rds.force_ssl"
    value = "1"
  }

  parameter {
    name         = "max_connections"
    value        = tostring(var.postgresql.max_connections)
    apply_method = "pending-reboot"
  }
}

resource "aws_db_instance" "this" {
  identifier     = var.name
  engine         = "postgres"
  engine_version = var.postgresql.engine_version
  instance_class = var.postgresql.instance_class
  tags           = var.tags

  allocated_storage     = var.postgresql.allocated_storage
  max_allocated_storage = var.postgresql.max_allocated_storage
  storage_type          = "gp3"
  storage_encrypted     = true

  username = var.postgresql.username
  password = random_password.postgresql.result

  db_subnet_group_name   = aws_db_subnet_group.this.name
  vpc_security_group_ids = [aws_security_group.postgresql.id]
  parameter_group_name   = aws_db_parameter_group.this.name
  publicly_accessible    = false
  multi_az               = local.postgresql_multi_az

  backup_retention_period   = var.postgresql.backup_retention_days
  copy_tags_to_snapshot     = true
  deletion_protection       = var.postgresql.deletion_protection
  final_snapshot_identifier = "${var.name}-final"
  skip_final_snapshot       = false

  # A minor version moves inside the maintenance window, so the version state holds drifts on its own.
  auto_minor_version_upgrade = true
  lifecycle {
    ignore_changes = [engine_version]
  }
}
