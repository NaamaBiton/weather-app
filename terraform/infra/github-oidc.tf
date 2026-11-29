# GitHub Actions -> AWS without stored keys (OIDC).
# GitHub issues a short-lived signed token per workflow run; AWS trusts it only if it
# comes from our repo's main branch, and returns temporary credentials (1 hour max).

locals {
  github_owner        = split("/", var.github_repo)[0]
  github_repo_name    = split("/", var.github_repo)[1]
  github_oidc_subject = "repo:${local.github_owner}@${var.github_owner_id}/${local.github_repo_name}@${var.github_repo_id}:ref:refs/heads/main"
}

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

resource "aws_iam_role" "github_ci" {
  name                 = "${var.name}-github-ci"
  max_session_duration = 3600
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.github.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "token.actions.githubusercontent.com:aud" = "sts.amazonaws.com"
          # Only workflows running on main in OUR repo (not forks, not other branches).
          # GitHub's subject includes the immutable owner/repo IDs (name@id): if the repo were
          # deleted and someone recreated the same name, their tokens would NOT match.
          "token.actions.githubusercontent.com:sub" = local.github_oidc_subject
        }
      }
    }]
  })
}

# CI can only push images to our two repos - nothing else in the account
resource "aws_iam_role_policy" "github_ci" {
  name = "push-images"
  role = aws_iam_role.github_ci.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      { Effect = "Allow", Action = "ecr:GetAuthorizationToken", Resource = "*" },
      {
        Effect = "Allow"
        Action = [
          "ecr:BatchCheckLayerAvailability", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
          "ecr:InitiateLayerUpload", "ecr:UploadLayerPart", "ecr:CompleteLayerUpload", "ecr:PutImage",
        ]
        Resource = [for r in aws_ecr_repository.app : r.arn]
      },
    ]
  })
}
