# The release's namespace and the Secrets it reads, made from the module's outputs and var.mail_password, so no
# password passes through a shell. Every value is in Terraform's state too, so keep the state where its passwords
# would be safe.

locals {
  namespace = "lembos"

  # The chart reads credential-<name>-secret from the Secret that secrets.credentials.<name>.existingSecret names.
  mail_credential = "mail"
  mail_secret     = "lembos-mail"
}

resource "kubernetes_namespace_v1" "lembos" {
  metadata {
    name = local.namespace
  }

  # Destroyed before the cluster, so the namespace is deleted while something can still delete it.
  depends_on = [module.lembos]
}

resource "kubernetes_secret_v1" "postgresql" {
  metadata {
    name      = module.lembos.secret_names.postgresql.name
    namespace = kubernetes_namespace_v1.lembos.metadata[0].name
  }

  data = {
    (module.lembos.secret_names.postgresql.key) = module.lembos.postgresql_password
  }
}

resource "kubernetes_secret_v1" "redis" {
  metadata {
    name      = module.lembos.secret_names.redis.name
    namespace = kubernetes_namespace_v1.lembos.metadata[0].name
  }

  data = {
    (module.lembos.secret_names.redis.key) = module.lembos.redis_password
  }
}

resource "kubernetes_secret_v1" "mail" {
  metadata {
    name      = local.mail_secret
    namespace = kubernetes_namespace_v1.lembos.metadata[0].name
  }

  data = {
    "credential-${local.mail_credential}-secret" = var.mail_password
  }
}
