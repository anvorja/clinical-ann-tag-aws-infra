variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "cidr_block" {
  type    = string
  default = "10.20.0.0/16"
}

variable "enable_nat" {
  description = "Salida a Internet de la capa de aplicación (descarga del modelo, ECR, logs)."
  type        = bool
  default     = true
}

variable "nat_per_az" {
  description = "true en prod (alta disponibilidad); false en dev (un solo NAT)."
  type        = bool
  default     = false
}

variable "flow_log_retention_days" {
  type    = number
  default = 7
}

output "vpc_id" {
  value = aws_vpc.this.id
}

output "vpc_cidr" {
  value = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  value = local.subnet_ids.public
}

output "app_subnet_ids" {
  value = local.subnet_ids.app
}

output "data_subnet_ids" {
  value = local.subnet_ids.data
}

output "ml_subnet_ids" {
  value = local.subnet_ids.ml
}

output "internet_gateway_id" {
  value = aws_internet_gateway.this.id
}
