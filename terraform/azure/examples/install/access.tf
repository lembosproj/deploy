# What the Worker's identity may do. AzureAmbient credentials run as it: the Worker runs Terraform as it, and the
# Orchestrator signs in as it to exchange it for an AKS cluster's token. It holds nothing beyond the tfstate container
# until these are given.
#
# User Access Administrator lets the identity give any role, itself included. The Azure sample's landing zone needs
# it to give its cluster's and Key Vault's roles; on a subscription that runs anything else, prefer a narrower scope.

data "azurerm_subscription" "current" {}

resource "azurerm_role_assignment" "worker" {
  for_each = { for grant in var.worker_roles : "${grant.role}@${coalesce(grant.scope, "subscription")}" => grant }

  scope                = coalesce(each.value.scope, data.azurerm_subscription.current.id)
  role_definition_name = each.value.role
  principal_id         = module.lembos.worker_identity.principal_id
  principal_type       = "ServicePrincipal"
}
