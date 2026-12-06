# The domain answered inside the VPC, for an install whose domain has no public DNS. The install adds the wildcard
# record once the ingress's load balancer has an address, which only the cluster knows after the chart is in.
resource "aws_route53_zone" "private" {
  count = var.dns.private_zone ? 1 : 0
  name  = var.dns.domain
  tags  = var.tags

  vpc {
    vpc_id = aws_vpc.this.id
  }
}
