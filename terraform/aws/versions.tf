terraform {
  # Optional object attributes with defaults (1.3) and test mocks (1.7, OpenTofu 1.8) are the newest features used.
  required_version = ">= 1.7"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 6.0, < 7.0"
    }
    random = {
      source  = "hashicorp/random"
      version = ">= 3.9, < 4.0"
    }
  }
}
