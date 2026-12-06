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

# The CA bundle PostgreSQL's certificate chains to, which the services verify it against (sslMode VerifyFull).
data "http" "database_ca" {
  url = var.database_ca_bundle_url

  lifecycle {
    postcondition {
      condition     = self.status_code == 200 && strcontains(self.response_body, "BEGIN CERTIFICATE")
      error_message = "No certificate bundle at ${var.database_ca_bundle_url}."
    }
  }
}

resource "kubernetes_secret_v1" "database_ca" {
  metadata {
    name      = module.lembos.secret_names.database_ca.name
    namespace = kubernetes_namespace_v1.lembos.metadata[0].name
  }

  data = {
    (module.lembos.secret_names.database_ca.key) = data.http.database_ca.response_body
  }
}

# Extra CAs the services trust beside the system's roots. Certificates are no secret, so a ConfigMap.
resource "kubernetes_config_map_v1" "trusted_ca" {
  count = var.trusted_ca == null ? 0 : 1

  metadata {
    name      = "lembos-trusted-ca"
    namespace = kubernetes_namespace_v1.lembos.metadata[0].name
  }

  data = {
    "ca.crt" = var.trusted_ca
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
