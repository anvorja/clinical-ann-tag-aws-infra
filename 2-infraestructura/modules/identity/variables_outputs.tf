variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "domain_prefix" {
  description = "Prefijo del dominio de Cognito: <prefijo>.auth.<region>.amazoncognito.com (único en la región)."
  type        = string
}

variable "callback_urls" {
  description = "URLs a las que Cognito devuelve el código tras el login (panel en Netlify y localhost)."
  type        = list(string)
}

variable "logout_urls" {
  type = list(string)
}

variable "allow_password_auth" {
  description = "Permite USER_PASSWORD_AUTH (login por CLI para la demo). Sólo en dev."
  type        = bool
  default     = false
}

variable "deletion_protection" {
  type    = bool
  default = false
}

variable "groups" {
  description = "Grupos = roles de la API."
  type = map(object({
    description = string
    precedence  = number
  }))
  default = {
    admin = {
      description = "Administra organizaciones, cuotas y la versión del modelo"
      precedence  = 1
    }
    ingeniero_ml = {
      description = "Lo del analista más métricas del modelo y de deriva"
      precedence  = 10
    }
    analista = {
      description = "Crea trabajos y descarga resultados de su organización"
      precedence  = 20
    }
  }
}

output "user_pool_id" {
  value = aws_cognito_user_pool.this.id
}

output "user_pool_arn" {
  value = aws_cognito_user_pool.this.arn
}

output "client_id" {
  value = aws_cognito_user_pool_client.panel.id
}

output "issuer" {
  value = "https://cognito-idp.${var.region}.amazonaws.com/${aws_cognito_user_pool.this.id}"
}

output "hosted_ui_domain" {
  value = "https://${aws_cognito_user_pool_domain.this.domain}.auth.${var.region}.amazoncognito.com"
}
