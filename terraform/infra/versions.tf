terraform {
  required_version = ">= 1.11" # write-only attributes (secrets never stored in state)

  required_providers {
    aws    = { source = "hashicorp/aws", version = "~> 6.72" } # exact version + hashes: .terraform.lock.hcl
    random = { source = "hashicorp/random", version = "~> 3.9" }
  }

  # Remote state in S3 (created by terraform/bootstrap). Bucket name comes from backend.hcl:
  #   terraform init -backend-config=backend.hcl
  backend "s3" {
    key          = "infra/terraform.tfstate"
    region       = "eu-north-1"
    encrypt      = true
    use_lockfile = true # native S3 locking, no DynamoDB table needed
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { Project = "weather-app", ManagedBy = "terraform", Repo = var.github_repo }
  }
}

# A WAF for CloudFront must live in us-east-1 (AWS requirement). This provider is used for that
# web ACL only; the account's region-lock SCP allows it (verified with a test create/delete).
provider "aws" {
  alias  = "us_east_1"
  region = "us-east-1"
  default_tags {
    tags = { Project = "weather-app", ManagedBy = "terraform", Repo = var.github_repo }
  }
}
