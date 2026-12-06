# A role per service that reaches AWS itself, assumed through IRSA by its ServiceAccount alone: the Orchestrator writes
# its bucket, and the Worker its state bucket and whatever worker_policy_arns adds.

locals {
  oidc_issuer = trimprefix(aws_eks_cluster.this.identity[0].oidc[0].issuer, "https://")

  # Each service's own buckets: the Orchestrator's, and the Worker's tfstate where storage.buckets keeps one.
  service_buckets = {
    orchestrator = [for name, bucket in aws_s3_bucket.this : bucket.arn if name == "orchestrator"]
    worker       = [for name, bucket in aws_s3_bucket.this : bucket.arn if name == "tfstate"]
  }
}

resource "aws_iam_role" "service" {
  for_each = local.service_accounts
  name     = "${var.name}-${each.key}"
  tags     = var.tags

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.eks.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.oidc_issuer}:sub" = "system:serviceaccount:${var.kubernetes.namespace}:${each.value}"
          "${local.oidc_issuer}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "buckets" {
  for_each = { for service, buckets in local.service_buckets : service => buckets if length(buckets) > 0 }
  name     = "buckets"
  role     = aws_iam_role.service[each.key].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:ListBucket", "s3:GetBucketLocation", "s3:GetBucketVersioning"]
        Resource = each.value
      },
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"]
        Resource = [for bucket in each.value : "${bucket}/*"]
      },
    ]
  })
}

resource "aws_iam_role_policy_attachment" "worker" {
  for_each   = toset(var.worker_policy_arns)
  role       = aws_iam_role.service["worker"].name
  policy_arn = each.value
}
