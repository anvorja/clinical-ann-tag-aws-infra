variable "aws_profile" {
  description = "Perfil de la AWS CLI (aws login --profile clinical-mlops)."
  type        = string
  default     = "clinical-mlops"
}

variable "account_id" {
  description = "Única cuenta en la que Terraform puede operar (allowed_account_ids)."
  type        = string
}

variable "region" {
  description = "La SCP de la cuenta educativa sólo permite servicios regionales en us-east-2."
  type        = string
  default     = "us-east-2"
}

variable "environment" {
  type    = string
  default = "dev"
}

variable "panel_origin" {
  description = "Origen del panel de analistas en Netlify (CORS y callback de Cognito)."
  type        = string
  default     = "https://clinical-ann-tag-analistas-ui.netlify.app"
}

variable "cognito_domain_prefix" {
  description = "Prefijo único del dominio de login de Cognito."
  type        = string
  default     = "clinical-ann-analistas-dev"
}

variable "api_image_tag" {
  description = "Etiqueta de la imagen de la API en ECR (debe existir antes del apply)."
  type        = string
  default     = "0.3.0" # + IP real tras proxies, imagen sin curl
}

variable "api_min_count" {
  description = "0 = API apagada. 1 = encendida (requiere la imagen en ECR)."
  type        = number
  default     = 0
}

variable "api_max_count" {
  type    = number
  default = 1
}

variable "alert_email" {
  description = "Correo para alarmas y presupuesto (en terraform.tfvars, no versionado)."
  type        = string
  default     = ""
}

variable "monthly_budget_usd" {
  type    = number
  default = 60
}

variable "enable_mlops" {
  description = "Escenario del reentrenamiento mensual (SageMaker Pipelines, registro, disparo). Sin coste en reposo."
  type        = bool
  default     = true
}
