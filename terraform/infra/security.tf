# Firewall rules. The node accepts traffic ONLY from CloudFront on port 80:
# no SSH (we use SSM), no Kubernetes API (we tunnel through SSM), no direct web access.

data "aws_ec2_managed_prefix_list" "cloudfront" {
  name = "com.amazonaws.global.cloudfront.origin-facing" # AWS-maintained list of CloudFront IPs
}

resource "aws_security_group" "node" {
  name        = "${var.name}-node"
  description = "k3s node: HTTP from CloudFront only"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "node_http_from_cloudfront" {
  security_group_id = aws_security_group.node.id
  description       = "HTTP from CloudFront (TLS terminates at CloudFront)"
  prefix_list_id    = data.aws_ec2_managed_prefix_list.cloudfront.id
  ip_protocol       = "tcp"
  from_port         = 80
  to_port           = 80
}

# Egress limited to HTTPS (images, packages, AWS APIs, SSM, Open-Meteo) and the DB.
# Per-pod egress is restricted further by Calico network policies inside the cluster.
resource "aws_vpc_security_group_egress_rule" "node_https" {
  security_group_id = aws_security_group.node.id
  description       = "HTTPS out"
  cidr_ipv4         = "0.0.0.0/0"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
}

resource "aws_vpc_security_group_egress_rule" "node_to_db" {
  security_group_id            = aws_security_group.node.id
  description                  = "PostgreSQL"
  referenced_security_group_id = aws_security_group.db.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}

resource "aws_security_group" "db" {
  name        = "${var.name}-db"
  description = "RDS: PostgreSQL from the k3s node only"
  vpc_id      = aws_vpc.main.id
}

resource "aws_vpc_security_group_ingress_rule" "db_from_node" {
  security_group_id            = aws_security_group.db.id
  description                  = "PostgreSQL from k3s node"
  referenced_security_group_id = aws_security_group.node.id
  ip_protocol                  = "tcp"
  from_port                    = 5432
  to_port                      = 5432
}
# (no egress rules on the DB security group = it can't initiate any connection)
