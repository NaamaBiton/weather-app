# Deployment path: a versioned SSM document = the deploy runbook (scripts/deploy.sh) with the
# Kubernetes manifests (k8s/*.yaml) embedded. Changing manifests or the runbook needs a reviewed
# terraform apply; CI may only RUN this document, with one parameter: the image tag.

locals {
  # Deploy stages: 1. namespace + network policies + config  ->  (runbook creates the Secrets)
  #                2. migrate Job (must finish first)          ->  3. the app
  k8s_stages = {
    base    = ["namespace.yaml", "networkpolicy.yaml", "configmap.yaml"]
    migrate = ["job.yaml"]
    app     = ["deployment.yaml", "service.yaml", "ingress.yaml", "cronjob.yaml"]
  }
}

resource "aws_ssm_document" "deploy" {
  name            = "${var.name}-deploy"
  document_type   = "Command"
  document_format = "JSON"
  content = jsonencode({
    schemaVersion = "2.2"
    description   = "Deploy a signed weather-app release (by git SHA) to the k3s node"
    parameters = {
      ImageTag = {
        type           = "String"
        description    = "Full git commit SHA of the release"
        allowedPattern = "^[0-9a-f]{40}$" # nothing else can be injected
      }
    }
    mainSteps = [{
      action = "aws:runShellScript"
      name   = "deploy"
      inputs = {
        timeoutSeconds = "900"
        runCommand = split("\n", templatefile("${path.module}/../../scripts/deploy.sh", {
          region           = var.region
          registry         = split("/", aws_ecr_repository.app["backend"].repository_url)[0]
          cosign_key_alias = aws_kms_alias.cosign.name
          cosign_version   = "v3.1.4"
          cosign_sha256    = "424e2c97d0b45fd7a6b608a87f090f35633f4c23ece5f092d48bba11aaf4bbfa"
          db_host          = aws_db_instance.main.address
          secret_admin     = aws_db_instance.main.master_user_secret[0].secret_arn
          secret_api       = aws_secretsmanager_secret.app_db["api"].arn
          secret_collector = aws_secretsmanager_secret.app_db["collector"].arn
          # The manifests are bundled in the order the runbook applies them (k8s/, one file per kind):
          base_b64    = base64encode(join("\n---\n", [for f in local.k8s_stages.base : file("${path.module}/../../k8s/${f}")]))
          migrate_b64 = base64encode(join("\n---\n", [for f in local.k8s_stages.migrate : file("${path.module}/../../k8s/${f}")]))
          app_b64     = base64encode(join("\n---\n", [for f in local.k8s_stages.app : file("${path.module}/../../k8s/${f}")]))
        }))
      }
    }]
  })
}

# The node verifies signatures before deploying (public key only - it can't sign)
resource "aws_iam_role_policy" "node_verify" {
  name = "verify-image-signatures"
  role = aws_iam_role.node.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["kms:GetPublicKey", "kms:DescribeKey", "kms:Verify"]
      Resource = aws_kms_key.cosign.arn
    }]
  })
}

# CI may run ONLY this document, ONLY on the k3s node, and read the result
resource "aws_iam_role_policy" "github_ci_deploy" {
  name = "deploy"
  role = aws_iam_role.github_ci.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "RunOnlyTheDeployDocument"
        Effect   = "Allow"
        Action   = "ssm:SendCommand"
        Resource = aws_ssm_document.deploy.arn
      },
      {
        Sid      = "OnlyOnTheK3sNode"
        Effect   = "Allow"
        Action   = "ssm:SendCommand"
        Resource = "arn:aws:ec2:${var.region}:${data.aws_caller_identity.current.account_id}:instance/*"
        Condition = {
          StringEquals = { "ssm:resourceTag/Name" = "${var.name}-k3s" }
        }
      },
      {
        Sid      = "ReadCommandResults"
        Effect   = "Allow"
        Action   = ["ssm:ListCommandInvocations", "ssm:GetCommandInvocation"]
        Resource = "*" # these read-only actions don't support resource scoping
      },
    ]
  })
}

output "deploy_command" {
  description = "Deploy a release manually (same thing CI does)"
  value       = "aws ssm send-command --document-name ${aws_ssm_document.deploy.name} --targets Key=tag:Name,Values=${var.name}-k3s --parameters ImageTag=<full-git-sha>"
}
