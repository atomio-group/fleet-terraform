locals {
  replica_numbers = [
    "one", "two", "three", "four", "five", "six", "seven", "eight",
    "nine", "ten", "eleven", "twelve", "thirteen", "fourteen",
    "fifteen", "sixteen"
  ]

  aurora_replica_instances = {
    for index, replica_number in local.replica_numbers :
    replica_number => {} if index < var.aurora_config.replicas
  }

  database_endpoint        = var.database_type == "rds" ? module.rds_instance[0].db_instance_address : module.rds_aurora[0].cluster_endpoint
  database_reader_endpoint = var.database_type == "rds" ? module.rds_instance[0].db_instance_address : module.rds_aurora[0].cluster_reader_endpoint
  database_password        = var.database_type == "rds" ? module.rds_instance[0].db_instance_password : module.rds_aurora[0].cluster_master_password
}

module "byo-db" {
  source = "./byo-db"
  vpc_id = var.vpc_config.vpc_id
  fleet_config = merge(var.fleet_config, {
    database = {
      address             = local.database_endpoint
      rr_address          = local.database_reader_endpoint
      database            = "fleet"
      user                = "fleet"
      password_secret_arn = module.secrets-manager-1.secret_arns["${var.database_config.name}-database-password"]
    }
    redis = {
      address = "${module.redis.endpoint}:${module.redis.port}"
    }
    networking = {
      subnets         = var.vpc_config.networking.subnets
      security_groups = var.fleet_config.networking.security_groups
      ingress_sources = var.fleet_config.networking.ingress_sources
    }
  })
  ecs_cluster      = var.ecs_cluster
  migration_config = var.migration_config
  alb_config       = var.alb_config
}

resource "random_password" "rds" {
  length           = 16
  special          = true
  override_special = "!#$%&*()-_=+[]{}<>:?"
}

module "rds_aurora" {
  count   = var.database_type == "aurora" ? 1 : 0
  source  = "terraform-aws-modules/rds-aurora/aws"
  version = "7.6.0"

  name           = var.database_config.name
  engine         = "aurora-mysql"
  engine_version = var.aurora_config.engine_version
  instance_class = var.aurora_config.instance_class

  instances = local.aurora_replica_instances

  serverlessv2_scaling_configuration = var.aurora_config.serverless ? {
    min_capacity = var.aurora_config.serverless_min_capacity
    max_capacity = var.aurora_config.serverless_max_capacity
  } : {}

  vpc_id  = var.vpc_config.vpc_id
  subnets = var.database_config.subnets

  allowed_security_groups = concat(tolist(module.byo-db.byo-ecs.non_circular.security_groups), var.database_config.allowed_security_groups)
  allowed_cidr_blocks     = var.database_config.allowed_cidr_blocks

  performance_insights_enabled = true
  storage_encrypted            = true
  apply_immediately            = var.database_config.apply_immediately
  monitoring_interval          = var.database_config.monitoring_interval

  db_parameter_group_name         = var.rds_config.db_parameter_group_name == null ? aws_db_parameter_group.main.id : var.rds_config.db_parameter_group_name
  db_cluster_parameter_group_name = var.rds_config.db_cluster_parameter_group_name == null && !var.rds_config.use_rds_instance ? aws_aurora_cluster_parameter_group.main[0].id : var.rds_config.db_cluster_parameter_group_name

  enabled_cloudwatch_logs_exports = var.database_config.enabled_cloudwatch_logs_exports
  master_username                 = var.rds_config.master_username
  master_password                 = random_password.rds.result
  database_name                   = "fleet"
  skip_final_snapshot             = var.database_config.skip_final_snapshot
  snapshot_identifier             = var.rds_config.snapshot_identifier
  backup_retention_period         = var.database_config.backup_retention_period

  preferred_maintenance_window = var.rds_config.preferred_maintenance_window

  cluster_tags = var.database_config.tags
}

# RDS DB Instance (when use_rds_instance = true)
module "rds_instance" {
  count   = var.database_type == "rds" ? 1 : 0
  source  = "terraform-aws-modules/rds/aws"
  version = "6.3.0"

  identifier = var.database_config.name

  engine                = "mysql"
  engine_version        = var.rds_config.engine_version
  instance_class        = var.rds_config.instance_class
  allocated_storage     = var.rds_config.allocated_storage
  max_allocated_storage = var.rds_config.max_allocated_storage
  storage_type          = var.rds_config.storage_type
  storage_encrypted     = var.rds_config.storage_encrypted
  iops                  = var.rds_config.iops

  db_name  = "fleet"
  username = var.database_config.master_username
  password = random_password.rds.result

  multi_az               = var.rds_config.multi_az
  subnet_ids             = var.database_config.subnets
  vpc_security_group_ids = concat(tolist(module.byo-db.byo-ecs.non_circular.security_groups), var.database_config.allowed_security_groups)

  maintenance_window      = var.database_config.preferred_maintenance_window
  backup_window           = var.database_config.preferred_backup_window
  backup_retention_period = var.database_config.backup_retention_period
  skip_final_snapshot     = var.database_config.skip_final_snapshot
  deletion_protection     = false

  performance_insights_enabled = true
  monitoring_interval          = var.database_config.monitoring_interval
  monitoring_role_arn          = var.database_config.monitoring_interval > 0 ? aws_iam_role.rds_enhanced_monitoring[0].arn : null

  enabled_cloudwatch_logs_exports = var.database_config.enabled_cloudwatch_logs_exports

  parameter_group_name = var.rds_config.db_parameter_group_name == null ? aws_db_parameter_group.main.id : var.rds_config.db_parameter_group_name

  apply_immediately = var.database_config.apply_immediately

  tags = var.database_config.tags
}

data "aws_subnet" "redis" {
  for_each = toset(var.redis_config.subnets)
  id       = each.value
}

module "redis" {
  source  = "cloudposse/elasticache-redis/aws"
  version = "0.53.0"

  name                          = var.redis_config.name
  replication_group_id          = var.redis_config.replication_group_id == null ? var.redis_config.name : var.redis_config.replication_group_id
  elasticache_subnet_group_name = var.redis_config.elasticache_subnet_group_name == null ? var.redis_config.name : var.redis_config.elasticache_subnet_group_name
  availability_zones            = var.redis_config.availability_zones
  vpc_id                        = var.vpc_config.vpc_id
  description                   = "Fleet Redis"
  #allowed_security_group_ids = concat(var.redis_config.allowed_security_group_ids, module.byo-db.ecs.security_group)
  subnets                    = var.redis_config.subnets
  cluster_size               = var.redis_config.cluster_size
  instance_type              = var.redis_config.instance_type
  apply_immediately          = var.redis_config.apply_immediately
  automatic_failover_enabled = var.redis_config.automatic_failover_enabled
  engine_version             = var.redis_config.engine_version
  family                     = var.redis_config.family
  at_rest_encryption_enabled = var.redis_config.at_rest_encryption_enabled
  transit_encryption_enabled = var.redis_config.transit_encryption_enabled
  parameter                  = var.redis_config.parameter
  log_delivery_configuration = var.redis_config.log_delivery_configuration
  additional_security_group_rules = [{
    type        = "ingress"
    from_port   = 0
    to_port     = 65535
    protocol    = "tcp"
    cidr_blocks = var.redis_config.allowed_cidrs
  }]
  tags = var.redis_config.tags
}

module "secrets-manager-1" {
  source  = "lgallard/secrets-manager/aws"
  version = "0.6.1"

  secrets = {
    "${var.database_config.name}-database-password" = {
      description             = "fleet-database-password"
      recovery_window_in_days = 0
      secret_string           = local.database_password
    },
  }
}

resource "aws_db_parameter_group" "main" {
  name        = var.database_type == "aurora" ? (var.aurora_config.db_parameter_group_name != null ? var.aurora_config.db_parameter_group_name : var.database_config.name) : (var.rds_config.db_parameter_group_name != null ? var.rds_config.db_parameter_group_name : var.database_config.name)
  family      = var.database_type == "rds" ? "mysql8.0" : "aurora-mysql8.0"
  description = "fleet"

  dynamic "parameter" {
    for_each = var.database_type == "aurora" ? var.aurora_config.db_parameters : var.rds_config.db_parameters
    content {
      name  = parameter.key
      value = parameter.value
    }
  }
}

resource "aws_aurora_cluster_parameter_group" "main" {
  count       = var.database_type == "aurora" && var.aurora_config.db_cluster_parameter_group_name == null ? 1 : 0
  name        = var.database_config.name
  family      = "aurora-mysql8.0"
  description = "fleet"

  dynamic "parameter" {
    for_each = var.aurora_config.db_cluster_parameters
    content {
      name  = parameter.key
      value = parameter.value
    }
  }
}

# IAM Role for Enhanced Monitoring (only needed for RDS instance when monitoring_interval > 0)
resource "aws_iam_role" "rds_enhanced_monitoring" {
  count = var.database_type == "rds" && var.database_config.monitoring_interval > 0 ? 1 : 0
  name  = "${var.database_config.name}-rds-enhanced-monitoring"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Action = "sts:AssumeRole"
        Effect = "Allow"
        Principal = {
          Service = "monitoring.rds.amazonaws.com"
        }
      }
    ]
  })
}

resource "aws_iam_role_policy_attachment" "rds_enhanced_monitoring" {
  count      = var.database_type == "rds" && var.database_config.monitoring_interval > 0 ? 1 : 0
  role       = aws_iam_role.rds_enhanced_monitoring[0].name
  policy_arn = "arn:aws:iam::aws:policy/service-role/AmazonRDSEnhancedMonitoringRole"
}
