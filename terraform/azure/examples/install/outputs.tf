output "portal_url" {
  description = "Where to sign in."
  value       = "https://portal.${var.domain}"
}

output "admin_password" {
  description = "How to read the bootstrap administrator's password, which the chart's setup job generated. Run get_credentials first."
  value       = "kubectl --context ${module.lembos.cluster_name} -n ${local.namespace} get secret ${local.release}-secrets -o jsonpath='{.data.identity-admin-password}' | base64 -d"
}

output "grafana_url" {
  description = "Grafana, with the platform's dashboards, when var.observability installed it."
  value       = var.observability ? local.grafana_url : null
}

output "grafana_password" {
  description = "How to read the password of Grafana's admin user, which its chart generated. Run get_credentials first."
  value       = var.observability ? "kubectl --context ${module.lembos.cluster_name} -n observability get secret prometheus-grafana -o jsonpath='{.data.admin-password}' | base64 -d" : null
}

output "ingress_ip" {
  description = "The address *.<domain> points at."
  value       = module.lembos.ingress_ip
}

output "outbound_ip" {
  description = "Where every call out of the cluster comes from, for allow-lists of targets and registries."
  value       = module.lembos.outbound_ip
}

output "get_credentials" {
  description = "The az command that adds the cluster to your kubeconfig, as a context named after it, for kubectl and helm."
  value       = "az aks get-credentials --resource-group ${module.lembos.resource_group_name} --name ${module.lembos.cluster_name}"
}

output "resource_group_name" {
  value = module.lembos.resource_group_name
}

output "cluster_name" {
  value = module.lembos.cluster_name
}

output "worker_identity" {
  description = "The Worker's identity, which AzureAmbient credentials name by its client_id."
  value       = module.lembos.worker_identity
}

output "orchestrator_identity" {
  description = "The Orchestrator's identity, which keeps transcripts and kept state in the orchestrator container."
  value       = module.lembos.orchestrator_identity
}
