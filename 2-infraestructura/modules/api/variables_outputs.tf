variable "name" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "app_subnet_ids" {
  type = list(string)
}

variable "image_repository_url" {
  type = string
}

variable "image_tag" {
  type = string
}

variable "container_port" {
  type    = number
  default = 8000
}

variable "cpu" {
  description = "vCPU de la tarea en unidades ECS (2048 = 2 vCPU)."
  type        = number
  default     = 2048
}

variable "memory" {
  description = "MiB de la tarea. XLM-RoBERTa large + reglas necesita varios GB."
  type        = number
  default     = 8192
}

variable "min_count" {
  description = "0 = API apagada (sin costo de cómputo). Subir a 1 cuando exista la imagen con AUTH_MODE=cognito."
  type        = number
  default     = 0
}

variable "max_count" {
  type    = number
  default = 1
}

variable "use_spot" {
  description = "Fargate Spot (≈70 % más barato; puede interrumpirse). true en dev."
  type        = bool
  default     = true
}

variable "cognito_user_pool_id" {
  type = string
}

variable "cognito_client_id" {
  type = string
}

variable "cors_origins" {
  type = list(string)
}

variable "extra_environment" {
  description = "Variables de entorno adicionales NO secretas."
  type        = map(string)
  default     = {}
}

variable "secrets" {
  description = "Variables secretas: nombre => ARN de Secrets Manager. El valor nunca pasa por Terraform."
  type        = map(string)
  default     = {}
}

variable "log_retention_days" {
  type    = number
  default = 14
}

output "alb_arn" {
  value = aws_lb.this.arn
}

output "alb_dns_name" {
  value = aws_lb.this.dns_name
}

output "alb_security_group_id" {
  value = aws_security_group.alb.id
}

output "alb_arn_suffix" {
  value = aws_lb.this.arn_suffix
}

output "target_group_arn_suffix" {
  value = aws_lb_target_group.api.arn_suffix
}

output "cluster_name" {
  value = aws_ecs_cluster.this.name
}

output "service_name" {
  value = aws_ecs_service.api.name
}

output "log_group_name" {
  value = aws_cloudwatch_log_group.api.name
}
