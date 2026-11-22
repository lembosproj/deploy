# *.<domain> pointed at the ingress address, when the domain is in a Cloudflare zone. DNS only, not proxied: Traefik
# terminates TLS with cert-manager's certificates, and Let's Encrypt's HTTP-01 check must reach Traefik. Without a
# zone, point the record yourself at the ingress_ip output.
#
# The provider reads no token unless a record is made, so an install without Cloudflare needs none.

provider "cloudflare" {
  api_token = var.cloudflare_api_token
}

data "cloudflare_zone" "this" {
  count = var.cloudflare == null ? 0 : 1

  filter = {
    name = var.cloudflare.zone
  }
}

resource "cloudflare_dns_record" "ingress" {
  count = var.cloudflare == null ? 0 : 1

  zone_id = data.cloudflare_zone.this[0].zone_id
  name    = "*.${var.domain}"
  type    = "A"
  content = module.lembos.ingress_ip
  ttl     = 1
  proxied = false
  comment = "Lembos: every host under ${var.domain}"
}
