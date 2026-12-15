locals {
  name = "clinical-ann-${var.environment}"

  panel_origins = [var.panel_origin, "http://localhost:5173"]
}

module "network" {
  source = "../../modules/network"
  name   = local.name
  region = var.region
}

module "ecr" {
  source = "../../modules/ecr"
  name   = "clinical-ann"
}

module "identity" {
  source        = "../../modules/identity"
  name          = local.name
  region        = var.region
  domain_prefix = var.cognito_domain_prefix
  callback_urls = [for o in local.panel_origins : "${o}/auth/callback"]
  logout_urls   = [for o in local.panel_origins : "${o}/login"]

  allow_password_auth = true # demostración por CLI (06_IAC_COSTOS_Y_DEMO.md)
}

# Token de lectura de Hugging Face: el modelo NER es un repo restringido (gated).
# Terraform sólo crea el contenedor del secreto; el valor se carga aparte con la CLI
# (put-secret-value), así nunca pasa por el código ni por el estado de Terraform.
resource "aws_secretsmanager_secret" "huggingface_token" {
  name                    = "${local.name}/huggingface-token"
  description             = "Token de lectura de Hugging Face para descargar el modelo NER"
  recovery_window_in_days = 0 # dev: se puede recrear al instante tras un destroy
}

module "api" {
  source = "../../modules/api"
  name   = local.name

  vpc_id         = module.network.vpc_id
  app_subnet_ids = module.network.app_subnet_ids

  image_repository_url = module.ecr.repository_url
  image_tag            = var.api_image_tag
  min_count            = var.api_min_count
  max_count            = var.api_max_count
  use_spot             = true
  log_retention_days   = 30 # logs de la API + auditoría; en prod, 365 (05_SEGURIDAD)

  cognito_user_pool_id = module.identity.user_pool_id
  cognito_client_id    = module.identity.client_id
  cors_origins         = local.panel_origins

  secrets = {
    HUGGINGFACE_TOKEN = aws_secretsmanager_secret.huggingface_token.arn
  }
}

module "edge" {
  source       = "../../modules/edge"
  name         = local.name
  alb_arn      = module.api.alb_arn
  alb_dns_name = module.api.alb_dns_name

  alb_security_group_id = module.api.alb_security_group_id
  vpc_id                = module.network.vpc_id
}

module "observability" {
  source = "../../modules/observability"
  name   = local.name
  region = var.region

  alert_email        = var.alert_email
  monthly_budget_usd = var.monthly_budget_usd

  alb_arn_suffix          = module.api.alb_arn_suffix
  target_group_arn_suffix = module.api.target_group_arn_suffix
  api_log_group_name      = module.api.log_group_name
  cluster_name            = module.api.cluster_name
  service_name            = module.api.service_name
}

# Escenario del reentrenamiento mensual (03_MLOPS_Y_VERSIONADO.md): pipeline, registro de modelos,
# disparo mensual y bucket del corpus. En reposo no cuesta nada; el pipeline no se ejecuta.
module "mlops" {
  count  = var.enable_mlops ? 1 : 0
  source = "../../modules/mlops"
  name   = local.name
  region = var.region

  vpc_id        = module.network.vpc_id
  ml_subnet_ids = module.network.ml_subnet_ids

  alerts_topic_arn = module.observability.alerts_topic_arn
  inference_image  = "${module.ecr.repository_url}:${var.api_image_tag}"
}
