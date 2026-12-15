output "api_url" {
  description = "URL pública (HTTPS) de la API: va en VITE_API_URL de Netlify."
  value       = module.edge.api_url
}

output "ecr_repository_url" {
  value = module.ecr.repository_url
}

output "cognito_user_pool_id" {
  value = module.identity.user_pool_id
}

output "cognito_client_id" {
  value = module.identity.client_id
}

output "cognito_hosted_ui" {
  value = module.identity.hosted_ui_domain
}

output "huggingface_secret_id" {
  description = "Secreto donde se carga el token de Hugging Face (put-secret-value)."
  value       = aws_secretsmanager_secret.huggingface_token.name
}

output "dashboard" {
  value = "https://${var.region}.console.aws.amazon.com/cloudwatch/home?region=${var.region}#dashboards/dashboard/${module.observability.dashboard_name}"
}

output "mlops" {
  description = "Reentrenamiento mensual: bucket del corpus, pipeline, registro de modelos y disparo."
  value = var.enable_mlops ? {
    bucket              = module.mlops[0].bucket
    pipeline            = module.mlops[0].pipeline_name
    model_package_group = module.mlops[0].model_package_group
    trigger_function    = module.mlops[0].trigger_function
    schedule            = module.mlops[0].schedule_name
  } : null
}
