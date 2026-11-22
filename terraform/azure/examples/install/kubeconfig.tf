# The cluster's credentials, read from Azure: what the Kubernetes and Helm providers connect with, and a kubeconfig
# file beside this one for kubectl and helm (KUBECONFIG=./kubeconfig). Read here rather than output by the module, so
# the module hands out no credential.
#
# A data source is read at plan time, and the cluster does not exist before the first apply. So the first apply is
# terraform apply -target=module.lembos, and a plain apply makes the rest (README.md).

data "azurerm_kubernetes_cluster" "this" {
  name                = module.lembos.cluster_name
  resource_group_name = module.lembos.resource_group_name
}

locals {
  cluster = data.azurerm_kubernetes_cluster.this.kube_config[0]
}

# Terraform owns this file: a tool that edits it, such as kubens or `kubectl config set-context`, makes the next plan
# write it again. Copy it for a kubeconfig of your own.
resource "local_sensitive_file" "kubeconfig" {
  filename        = "${path.module}/kubeconfig"
  content         = data.azurerm_kubernetes_cluster.this.kube_config_raw
  file_permission = "0600"
}

provider "kubernetes" {
  host                   = local.cluster.host
  client_certificate     = base64decode(local.cluster.client_certificate)
  client_key             = base64decode(local.cluster.client_key)
  cluster_ca_certificate = base64decode(local.cluster.cluster_ca_certificate)
}

provider "helm" {
  kubernetes = {
    host                   = local.cluster.host
    client_certificate     = base64decode(local.cluster.client_certificate)
    client_key             = base64decode(local.cluster.client_key)
    cluster_ca_certificate = base64decode(local.cluster.cluster_ca_certificate)
  }
}
