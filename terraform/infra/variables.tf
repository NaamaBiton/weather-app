variable "region" {
  description = "AWS region (this account's Free plan only allows eu-north-1)"
  type        = string
  default     = "eu-north-1"
}

variable "name" {
  description = "Prefix for all resource names"
  type        = string
  default     = "weather"
}

variable "github_repo" {
  description = "GitHub repo allowed to push images via OIDC (owner/name)"
  type        = string
  default     = "NaamaBiton/weather-app"
}

variable "github_owner_id" {
  description = "Immutable numeric ID of the GitHub owner (gh api repos/OWNER/REPO -q .owner.id)"
  type        = string
  default     = "124172473"
}

variable "github_repo_id" {
  description = "Immutable numeric ID of the GitHub repo (gh api repos/OWNER/REPO -q .id)"
  type        = string
  default     = "1476504147"
}

variable "instance_type" {
  description = "EC2 type for the k3s node. 2 vCPU / 4 GB: k3s + Calico + app use ~1.8 GB, leaving room for monitoring (see docs/costs.md)"
  type        = string
  default     = "c7i-flex.large"
}

variable "k3s_version" {
  description = "k3s release. 1.34 = newest Kubernetes version Calico 3.33 is tested against"
  type        = string
  default     = "v1.34.13+k3s1"
}

variable "calico_version" {
  description = "Calico release"
  type        = string
  default     = "v3.33.0"
}

variable "db_instance_class" {
  description = "RDS instance size"
  type        = string
  default     = "db.t4g.micro"
}

variable "protect_data" {
  description = "Production safety switches: deletion protection, final snapshot, 7-day secret recovery. Off for this sandbox so it can be torn down cleanly."
  type        = bool
  default     = false
}
