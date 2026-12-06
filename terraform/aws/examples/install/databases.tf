# The services' two databases. Identity and the Orchestrator wait for their own database before migrating, so they
# do not create it, and RDS makes none but its own; Temporal creates its two itself. PostgreSQL is reached only from
# inside the VPC, so a Job in the cluster makes them, over TLS verified against the same CA the services use. It
# makes only what is missing, so it runs again on every change of its inputs without harm.

locals {
  databases = values(module.lembos.postgresql.databases)
}

resource "kubernetes_job_v1" "databases" {
  metadata {
    # Named after what it makes, so a change of databases runs a new Job rather than editing a finished one.
    name      = "lembos-databases-${substr(sha1(join(",", local.databases)), 0, 8)}"
    namespace = kubernetes_namespace_v1.lembos.metadata[0].name
  }

  spec {
    backoff_limit = 6

    template {
      metadata {}

      spec {
        restart_policy = "OnFailure"

        container {
          name    = "create"
          image   = "postgres:17-alpine"
          command = ["sh", "-c"]
          args = [join(" ", [
            "for db in ${join(" ", local.databases)}; do",
            "psql -v ON_ERROR_STOP=1 -tAc \"select 1 from pg_database where datname = '$db'\" | grep -q 1",
            "|| psql -v ON_ERROR_STOP=1 -c \"create database \\\"$db\\\"\";",
            "done",
          ])]

          env {
            name  = "PGHOST"
            value = module.lembos.postgresql.host
          }
          env {
            name  = "PGPORT"
            value = tostring(module.lembos.postgresql.port)
          }
          env {
            name  = "PGUSER"
            value = module.lembos.postgresql.username
          }
          env {
            name  = "PGDATABASE"
            value = "postgres"
          }
          env {
            name  = "PGSSLMODE"
            value = "verify-full"
          }
          env {
            name  = "PGSSLROOTCERT"
            value = "/ca/ca.crt"
          }
          env {
            name = "PGPASSWORD"
            value_from {
              secret_key_ref {
                name = kubernetes_secret_v1.postgresql.metadata[0].name
                key  = module.lembos.secret_names.postgresql.key
              }
            }
          }

          volume_mount {
            name       = "ca"
            mount_path = "/ca"
            read_only  = true
          }
        }

        volume {
          name = "ca"
          secret {
            secret_name = kubernetes_secret_v1.database_ca.metadata[0].name
            items {
              key  = module.lembos.secret_names.database_ca.key
              path = "ca.crt"
            }
          }
        }
      }
    }
  }

  wait_for_completion = true

  timeouts {
    create = "10m"
  }
}
