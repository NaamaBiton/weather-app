# Image signing key for cosign. The private key is generated inside AWS KMS and can never be
# exported: CI can only ask KMS to sign (kms:Sign), so the key can't leak from GitHub.
# Anyone with kms:GetPublicKey (or the exported public key) can verify the signatures, offline.

resource "aws_kms_key" "cosign" {
  description              = "${var.name}: cosign image signing"
  customer_master_key_spec = "ECC_NIST_P256" # ECDSA P-256, supported by cosign
  key_usage                = "SIGN_VERIFY"
  deletion_window_in_days  = 7
  # Asymmetric KMS keys can't be rotated automatically (AWS limitation).
  # Rotation = create a new key, sign new images with it, keep the old public key for verification.
}

resource "aws_kms_alias" "cosign" {
  name          = "alias/${var.name}-cosign"
  target_key_id = aws_kms_key.cosign.key_id
}

# CI may sign with this key - nothing else
resource "aws_iam_role_policy" "github_ci_sign" {
  name = "sign-images"
  role = aws_iam_role.github_ci.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["kms:Sign", "kms:GetPublicKey", "kms:DescribeKey"]
      Resource = aws_kms_key.cosign.arn
    }]
  })
}

output "cosign_key" {
  description = "KMS key used by cosign (verify with: cosign verify --key awskms:///<alias> ...)"
  value       = aws_kms_alias.cosign.name
}
