# The Kubernetes and Helm providers, connected with the credentials the module outputs. They are known only once the
# cluster exists, and Terraform plans what is new in the cluster without them, so one apply makes the cluster and
# then everything in it, and a destroy that stopped part way runs again as it is.

provider "kubernetes" {
  host                   = module.lembos.cluster_credentials.host
  client_certificate     = base64decode(module.lembos.cluster_credentials.client_certificate)
  client_key             = base64decode(module.lembos.cluster_credentials.client_key)
  cluster_ca_certificate = base64decode(module.lembos.cluster_credentials.cluster_ca_certificate)
}

provider "helm" {
  kubernetes = {
    host                   = module.lembos.cluster_credentials.host
    client_certificate     = base64decode(module.lembos.cluster_credentials.client_certificate)
    client_key             = base64decode(module.lembos.cluster_credentials.client_key)
    cluster_ca_certificate = base64decode(module.lembos.cluster_credentials.cluster_ca_certificate)
  }
}
