# Identidad de los analistas: Amazon Cognito User Pool.
#
# - Sin auto-registro: el administrador invita (admin_create_user_config).
# - Grupos = roles; llegan en el claim `cognito:groups` del access token y la API
#   los usa para autorizar.
# - Cliente público (SPA en Netlify): flujo Authorization Code + PKCE, sin secreto.
# - La API valida el JWT contra las claves públicas (JWKS) del pool: sin estado
#   compartido entre tareas, así escala horizontalmente.

resource "aws_cognito_user_pool" "this" {
  name                = "${var.name}-analistas"
  deletion_protection = var.deletion_protection ? "ACTIVE" : "INACTIVE"
  user_pool_tier      = "LITE"

  username_attributes      = ["email"]
  auto_verified_attributes = ["email"]

  username_configuration {
    case_sensitive = false
  }

  admin_create_user_config {
    allow_admin_create_user_only = true
    invite_message_template {
      email_subject = "Acceso al panel de inferencia de Clinical Ann Tag"
      email_message = "Se creó tu cuenta para el panel de inferencia. Usuario: {username}. Contraseña temporal: {####}. Deberás cambiarla al entrar."
      sms_message   = "Usuario {username}, contraseña temporal {####}"
    }
  }

  password_policy {
    minimum_length                   = 12
    require_lowercase                = true
    require_uppercase                = true
    require_numbers                  = true
    require_symbols                  = false
    temporary_password_validity_days = 3
  }

  mfa_configuration = "OPTIONAL"
  software_token_mfa_configuration {
    enabled = true
  }

  account_recovery_setting {
    recovery_mechanism {
      name     = "verified_email"
      priority = 1
    }
  }

  # Correos con el remitente por defecto de Cognito (límite diario bajo; suficiente
  # para invitar a pocos analistas). En prod: SES con dominio verificado.
  email_configuration {
    email_sending_account = "COGNITO_DEFAULT"
  }
}

resource "aws_cognito_user_group" "roles" {
  for_each = var.groups

  user_pool_id = aws_cognito_user_pool.this.id
  name         = each.key
  description  = each.value.description
  precedence   = each.value.precedence
}

resource "aws_cognito_user_pool_domain" "this" {
  domain       = var.domain_prefix
  user_pool_id = aws_cognito_user_pool.this.id
}

resource "aws_cognito_user_pool_client" "panel" {
  name         = "${var.name}-panel-analistas"
  user_pool_id = aws_cognito_user_pool.this.id

  generate_secret                      = false
  allowed_oauth_flows_user_pool_client = true
  allowed_oauth_flows                  = ["code"]
  allowed_oauth_scopes                 = ["openid", "email", "profile"]
  supported_identity_providers         = ["COGNITO"]
  callback_urls                        = var.callback_urls
  logout_urls                          = var.logout_urls

  # USER_PASSWORD_AUTH sólo para la demostración por CLI en dev (initiate-auth);
  # el panel usa siempre la pantalla de Cognito con PKCE.
  explicit_auth_flows = concat(
    ["ALLOW_REFRESH_TOKEN_AUTH", "ALLOW_USER_SRP_AUTH"],
    var.allow_password_auth ? ["ALLOW_USER_PASSWORD_AUTH"] : [],
  )

  access_token_validity  = 60
  id_token_validity      = 60
  refresh_token_validity = 8
  token_validity_units {
    access_token  = "minutes"
    id_token      = "minutes"
    refresh_token = "hours"
  }

  enable_token_revocation       = true
  prevent_user_existence_errors = "ENABLED"
}
