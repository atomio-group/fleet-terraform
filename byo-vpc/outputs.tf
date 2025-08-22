output "byo-db" {
  value = module.byo-db
}

output "rds_aurora" {
  description = "Aurora cluster outputs (available when database_type = 'aurora')"
  value       = var.database_type == "aurora" ? module.rds_aurora[0] : null
}

output "rds_instance" {
  description = "RDS instance outputs (available when database_type = 'rds')"
  value       = var.database_type == "rds" ? module.rds_instance[0] : null
}

output "rds" {
  description = "Legacy output - Aurora cluster outputs for backward compatibility"
  value       = var.database_type == "aurora" ? module.rds_aurora[0] : null
}

output "database_endpoint" {
  description = "Database endpoint (Aurora cluster endpoint or RDS instance address)"
  value       = local.database_endpoint
}

output "database_reader_endpoint" {
  description = "Database reader endpoint (Aurora cluster reader endpoint or RDS instance address)"
  value       = local.database_reader_endpoint
}

output "database_name" {
  description = "Database name"
  value       = "fleet"
}

output "database_username" {
  description = "Database master username"
  value       = var.database_config.master_username
}

output "redis" {
  value = module.redis
}

output "secrets" {
  value = module.secrets-manager-1
}
