output "portal_url" {
  description = "Where to sign in."
  value       = "https://portal.${var.domain}${var.https_port == 443 ? "" : ":${var.https_port}"}"
}

output "admin_password" {
  description = "How to read the bootstrap administrator's password, which the chart's setup job generated. Run get_credentials first."
  value       = "kubectl -n ${local.namespace} get secret ${local.release}-secrets -o jsonpath='{.data.identity-admin-password}' | base64 -d"
}

output "grafana_url" {
  description = "Grafana, with the platform's dashboards, when var.observability installed it."
  value       = var.observability ? local.grafana_url : null
}

output "grafana_password" {
  description = "How to read the password of Grafana's admin user, which its chart generated. Run get_credentials first."
  value       = var.observability ? "kubectl -n observability get secret prometheus-grafana -o jsonpath='{.data.admin-password}' | base64 -d" : null
}

output "ingress_address" {
  description = "The load balancer's name *.<domain> points at, as a CNAME."
  value       = local.ingress_address
}

output "outbound_ips" {
  description = "Where every call out of the cluster comes from, for allow-lists of targets and registries."
  value       = module.lembos.outbound_ips
}

output "get_credentials" {
  description = "The aws command that adds the cluster to your kubeconfig, for kubectl and helm."
  value       = "aws eks update-kubeconfig --region ${module.lembos.region} --name ${module.lembos.cluster_name}"
}

output "cluster_name" {
  value = module.lembos.cluster_name
}

output "worker_role_arn" {
  description = "The Worker's role, which AwsAmbient credentials run as."
  value       = module.lembos.worker_role_arn
}

output "orchestrator_role_arn" {
  description = "The Orchestrator's role, which a role named in sampleData.aws.roleArn must let assume it."
  value       = module.lembos.orchestrator_role_arn
}
