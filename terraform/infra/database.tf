# PostgreSQL on RDS in the private subnets: managed backups, patching and encryption.

resource "aws_db_subnet_group" "main" {
  name       = var.name
  subnet_ids = aws_subnet.private[*].id
}

resource "aws_db_parameter_group" "main" {
  name   = var.name
  family = "postgres17"

  parameter {
    name         = "rds.force_ssl" # reject any unencrypted connection
    value        = "1"
    apply_method = "pending-reboot" # how RDS applies this parameter (avoids a permanent diff)
  }
}

resource "aws_db_instance" "main" {
  identifier     = var.name
  engine         = "postgres"
  engine_version = "17"
  instance_class = var.db_instance_class

  allocated_storage = 20
  storage_type      = "gp3"
  storage_encrypted = true
  kms_key_id        = aws_kms_key.main.arn

  db_name  = "weather"
  username = "weather_admin"
  # RDS generates the admin password and keeps it in Secrets Manager (rotated automatically).
  # It never appears in Terraform code or state.
  manage_master_user_password   = true
  master_user_secret_kms_key_id = aws_kms_key.main.arn

  db_subnet_group_name   = aws_db_subnet_group.main.name
  vpc_security_group_ids = [aws_security_group.db.id]
  parameter_group_name   = aws_db_parameter_group.main.name
  publicly_accessible    = false
  multi_az               = false # production: true (standby in a second AZ, automatic failover)

  backup_retention_period    = 1 # Free plan maximum; production: 7-35 days
  auto_minor_version_upgrade = true
  copy_tags_to_snapshot      = true
  apply_immediately          = true

  deletion_protection       = var.protect_data
  skip_final_snapshot       = !var.protect_data
  final_snapshot_identifier = var.protect_data ? "${var.name}-final" : null
}

# ---------- Passwords for the app's own DB users (weather_api, weather_collector) ----------
# Generated as "ephemeral" values and written with write-only attributes:
# they go straight into Secrets Manager and are NEVER saved in Terraform state.
ephemeral "random_password" "app_db" {
  for_each = toset(["api", "collector"])
  length   = 32
  special  = false
}

resource "aws_secretsmanager_secret" "app_db" {
  for_each                = toset(["api", "collector"])
  name                    = "${var.name}/db/${each.key}"
  kms_key_id              = aws_kms_key.main.arn
  recovery_window_in_days = var.protect_data ? 7 : 0
}

resource "aws_secretsmanager_secret_version" "app_db" {
  for_each                 = toset(["api", "collector"])
  secret_id                = aws_secretsmanager_secret.app_db[each.key].id
  secret_string_wo         = ephemeral.random_password.app_db[each.key].result
  secret_string_wo_version = 1 # bump to rotate
}
