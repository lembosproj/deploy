# The Kubernetes and Helm providers, connected with what the module outputs. They are known only once the cluster
# exists, and Terraform plans what is new in the cluster without them, so one apply makes the cluster and then
# everything in it, and a destroy that stopped part way runs again as it is. The token comes from the AWS CLI on each
# call, so an apply longer than a token's fifteen minutes keeps its access; the module gave the identity that applies
# it an administrator's access entry.

locals {
  eks_token = {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", module.lembos.cluster_name, "--region", module.lembos.region, "--output", "json"]
  }
}

provider "kubernetes" {
  host                   = module.lembos.cluster_credentials.host
  cluster_ca_certificate = base64decode(module.lembos.cluster_credentials.cluster_ca_certificate)

  exec {
    api_version = local.eks_token.api_version
    command     = local.eks_token.command
    args        = local.eks_token.args
  }
}

provider "helm" {
  kubernetes = {
    host                   = module.lembos.cluster_credentials.host
    cluster_ca_certificate = base64decode(module.lembos.cluster_credentials.cluster_ca_certificate)
    exec                   = local.eks_token
  }
}
