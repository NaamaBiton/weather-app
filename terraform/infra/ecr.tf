# Private container registry: one repo per image.

resource "aws_ecr_repository" "app" {
  for_each             = toset(["backend", "frontend"])
  name                 = "${var.name}/${each.key}"
  image_tag_mutability = "IMMUTABLE" # a tag (git SHA) always means the same image
  force_delete         = !var.protect_data

  image_scanning_configuration {
    scan_on_push = true # AWS scans every pushed image for known CVEs
  }

  encryption_configuration {
    encryption_type = "KMS"
    kms_key         = aws_kms_key.main.arn
  }
}

resource "aws_ecr_lifecycle_policy" "app" {
  for_each   = aws_ecr_repository.app
  repository = each.value.name
  policy = jsonencode({
    rules = [{
      rulePriority = 1
      # each release = 1 image + 1 cosign signature (stored as a sha256-<digest> tag) -> ~20 releases
      description = "Keep the last 40 artifacts (~20 signed releases)"
      selection   = { tagStatus = "any", countType = "imageCountMoreThan", countNumber = 40 }
      action      = { type = "expire" }
    }]
  })
}
