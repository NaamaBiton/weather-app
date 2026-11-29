# The k3s node: one EC2 instance, bootstrapped automatically at first boot.
# It holds no important state (data lives in RDS, config in Git), so it can be
# replaced at any time: changing the bootstrap script rebuilds it from scratch.

data "aws_ssm_parameter" "al2023" {
  name = "/aws/service/ami-amazon-linux-latest/al2023-ami-kernel-default-x86_64"
}

# ---------- IAM: what the node itself may do ----------
resource "aws_iam_role" "node" {
  name = "${var.name}-node"
  assume_role_policy = jsonencode({
    Version   = "2012-10-17"
    Statement = [{ Effect = "Allow", Principal = { Service = "ec2.amazonaws.com" }, Action = "sts:AssumeRole" }]
  })
}

# SSM Session Manager: shell + port forwarding without SSH keys or open ports
resource "aws_iam_role_policy_attachment" "node_ssm" {
  role       = aws_iam_role.node.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "node" {
  name = "app-access"
  role = aws_iam_role.node.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid      = "EcrLogin"
        Effect   = "Allow"
        Action   = "ecr:GetAuthorizationToken"
        Resource = "*" # this action doesn't support resource scoping
      },
      {
        Sid      = "PullOurImagesOnly"
        Effect   = "Allow"
        Action   = ["ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer", "ecr:BatchCheckLayerAvailability"]
        Resource = [for r in aws_ecr_repository.app : r.arn]
      },
      {
        Sid    = "ReadAppSecretsOnly" # used by External Secrets Operator
        Effect = "Allow"
        Action = "secretsmanager:GetSecretValue"
        Resource = concat(
          [for s in aws_secretsmanager_secret.app_db : s.arn],
          [aws_db_instance.main.master_user_secret[0].secret_arn],
        )
      },
      {
        Sid      = "DecryptWithOurKey"
        Effect   = "Allow"
        Action   = "kms:Decrypt"
        Resource = aws_kms_key.main.arn
      },
    ]
  })
}

resource "aws_iam_instance_profile" "node" {
  name = "${var.name}-node"
  role = aws_iam_role.node.name
}

# ---------- Network interface + fixed public IP ----------
# The Elastic IP is attached to the network interface BEFORE the instance boots, so
# the bootstrap script has internet access from the first second, and the address
# (= CloudFront's origin) never changes on stop/start.
resource "aws_network_interface" "node" {
  subnet_id       = aws_subnet.public.id
  security_groups = [aws_security_group.node.id]
  tags            = { Name = "${var.name}-node" }
}

resource "aws_eip" "node" {
  domain            = "vpc"
  network_interface = aws_network_interface.node.id
  tags              = { Name = "${var.name}-node" }
  depends_on        = [aws_internet_gateway.main]
}

# ---------- The instance ----------
resource "aws_instance" "node" {
  ami                  = data.aws_ssm_parameter.al2023.insecure_value
  instance_type        = var.instance_type
  iam_instance_profile = aws_iam_instance_profile.node.name

  primary_network_interface {
    network_interface_id = aws_network_interface.node.id
  }

  metadata_options {
    http_tokens                 = "required" # IMDSv2 only (blocks SSRF-style credential theft)
    http_put_response_hop_limit = 1          # pods can't reach the node's credentials
    http_endpoint               = "enabled"
  }

  root_block_device {
    volume_type = "gp3"
    volume_size = 30
    encrypted   = true
    kms_key_id  = aws_kms_key.main.arn
  }

  user_data = templatefile("${path.module}/../../scripts/bootstrap-k3s.sh", {
    k3s_version    = var.k3s_version
    calico_version = var.calico_version
  })
  user_data_replace_on_change = true # new bootstrap script = fresh node

  tags = { Name = "${var.name}-k3s" }

  lifecycle {
    ignore_changes = [ami] # don't rebuild the node every time AWS publishes a new AMI
  }

  depends_on = [aws_eip.node]
}
