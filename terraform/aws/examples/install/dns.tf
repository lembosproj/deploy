# *.<domain> pointed at Traefik's load balancer, once EKS has given it an address: in the module's private zone where
# private_dns asked for one, and in route53_zone_id where the domain's public zone is in this account. Without
# either, point the record yourself at the ingress_address output.

data "kubernetes_service_v1" "traefik" {
  metadata {
    name      = "traefik"
    namespace = helm_release.traefik.namespace
  }
}

locals {
  ingress_address = try(data.kubernetes_service_v1.traefik.status[0].load_balancer[0].ingress[0].hostname, "")

  dns_zones = merge(
    var.private_dns ? { private = module.lembos.private_zone_id } : {},
    var.route53_zone_id == null ? {} : { public = var.route53_zone_id },
  )
}

resource "aws_route53_record" "ingress" {
  for_each = local.dns_zones
  zone_id  = each.value
  name     = "*.${var.domain}"
  type     = "CNAME"
  ttl      = 300
  records  = [local.ingress_address]

  lifecycle {
    precondition {
      condition     = length(local.ingress_address) > 0
      error_message = "Traefik's Service has no load balancer address yet. Apply again once EKS has made it."
    }
  }
}
