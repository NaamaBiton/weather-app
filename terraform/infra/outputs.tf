output "app_url" {
  value = "https://${aws_cloudfront_distribution.main.domain_name}"
}

output "instance_id" {
  value = aws_instance.node.id
}

output "ssm_shell" {
  description = "Open a shell on the node (no SSH)"
  value       = "aws ssm start-session --target ${aws_instance.node.id}"
}

output "ssm_kubectl_tunnel" {
  description = "Forward the Kubernetes API to localhost:6443 through SSM"
  value       = "aws ssm start-session --target ${aws_instance.node.id} --document-name AWS-StartPortForwardingSession --parameters portNumber=6443,localPortNumber=6443"
}

output "ecr_repositories" {
  value = { for k, r in aws_ecr_repository.app : k => r.repository_url }
}

output "github_ci_role_arn" {
  value = aws_iam_role.github_ci.arn
}

output "db_endpoint" {
  value = aws_db_instance.main.address
}

output "secrets" {
  description = "Secrets Manager ARNs (read by External Secrets Operator)"
  value = {
    db_admin     = aws_db_instance.main.master_user_secret[0].secret_arn
    db_api       = aws_secretsmanager_secret.app_db["api"].arn
    db_collector = aws_secretsmanager_secret.app_db["collector"].arn
  }
}
