# Monitorización: tablero de CloudWatch, alarmas → SNS (correo) y presupuesto.
# Ninguna métrica ni log contiene texto clínico (sólo conteos, latencias y estados).

resource "aws_sns_topic" "alerts" {
  name = "${var.name}-alertas"
}

# Política del tema: la de AWS por defecto (sólo esta cuenta) + EventBridge, para los avisos del
# reentrenamiento (pipeline fallido, candidato pendiente de aprobar).
data "aws_caller_identity" "current" {}

data "aws_iam_policy_document" "alerts" {
  statement {
    sid = "CuentaPropietaria"
    actions = [
      "SNS:GetTopicAttributes", "SNS:SetTopicAttributes", "SNS:AddPermission",
      "SNS:RemovePermission", "SNS:DeleteTopic", "SNS:Subscribe",
      "SNS:ListSubscriptionsByTopic", "SNS:Publish",
    ]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "AWS"
      identifiers = ["*"]
    }
    condition {
      test     = "StringEquals"
      variable = "AWS:SourceOwner"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }

  statement {
    sid       = "EventBridge"
    actions   = ["sns:Publish"]
    resources = [aws_sns_topic.alerts.arn]
    principals {
      type        = "Service"
      identifiers = ["events.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_sns_topic_policy" "alerts" {
  arn    = aws_sns_topic.alerts.arn
  policy = data.aws_iam_policy_document.alerts.json
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alert_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

locals {
  alb_dims = { LoadBalancer = var.alb_arn_suffix, TargetGroup = var.target_group_arn_suffix }
  ecs_dims = { ClusterName = var.cluster_name, ServiceName = var.service_name }
}

resource "aws_cloudwatch_metric_alarm" "api_5xx" {
  alarm_name          = "${var.name}-api-errores-5xx"
  alarm_description   = "La API devolvió errores 5xx en 2 de los últimos 3 minutos."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "HTTPCode_Target_5XX_Count"
  dimensions          = local.alb_dims
  statistic           = "Sum"
  period              = 60
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  threshold           = 5
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "api_latency_p95" {
  alarm_name          = "${var.name}-api-latencia-p95"
  alarm_description   = "Latencia p95 de la API por encima del umbral durante 5 minutos."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "TargetResponseTime"
  dimensions          = local.alb_dims
  extended_statistic  = "p95"
  period              = 60
  evaluation_periods  = 5
  threshold           = var.latency_p95_threshold_seconds
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "api_unhealthy" {
  alarm_name          = "${var.name}-api-sin-tareas-sanas"
  alarm_description   = "Hay tareas de la API que no pasan el health check."
  namespace           = "AWS/ApplicationELB"
  metric_name         = "UnHealthyHostCount"
  dimensions          = local.alb_dims
  statistic           = "Maximum"
  period              = 60
  evaluation_periods  = 5
  threshold           = 0
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "api_memory" {
  alarm_name          = "${var.name}-api-memoria"
  alarm_description   = "Memoria de la API por encima del 85 %."
  namespace           = "AWS/ECS"
  metric_name         = "MemoryUtilization"
  dimensions          = local.ecs_dims
  statistic           = "Average"
  period              = 60
  evaluation_periods  = 5
  threshold           = 85
  comparison_operator = "GreaterThanThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

# ---------- Auditoría (líneas JSON del backend en el log de la API) ----------
# Cada evento lleva `event` (request, unauthorized…), usuario, método, ruta,
# estado e IP. Nunca tokens ni texto clínico.
locals {
  audit_namespace = "ClinicalAnnTag/Auditoria"
}

resource "aws_cloudwatch_log_metric_filter" "unauthorized" {
  name           = "${var.name}-auditoria-no-autorizado"
  log_group_name = var.api_log_group_name
  pattern        = "{ $.event = \"unauthorized\" }"

  metric_transformation {
    name          = "PeticionesNoAutorizadas"
    namespace     = local.audit_namespace
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_log_metric_filter" "authenticated" {
  name           = "${var.name}-auditoria-autenticadas"
  log_group_name = var.api_log_group_name
  pattern        = "{ $.event = \"request\" }"

  metric_transformation {
    name          = "PeticionesAutenticadas"
    namespace     = local.audit_namespace
    value         = "1"
    default_value = "0"
  }
}

resource "aws_cloudwatch_metric_alarm" "unauthorized_burst" {
  alarm_name          = "${var.name}-api-rechazos-de-autenticacion"
  alarm_description   = "Muchas peticiones sin credencial valida en 5 minutos: posible abuso o token caducado masivo."
  namespace           = local.audit_namespace
  metric_name         = aws_cloudwatch_log_metric_filter.unauthorized.metric_transformation[0].name
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = var.unauthorized_threshold_5min
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_query_definition" "audit" {
  name            = "${var.name}/auditoria"
  log_group_names = [var.api_log_group_name]
  query_string    = <<-EOT
    fields @timestamp, event, user, via, method, path, status, ip
    | filter ispresent(event)
    | sort @timestamp desc
    | limit 200
  EOT
}

resource "aws_cloudwatch_dashboard" "this" {
  dashboard_name = "${var.name}-inferencia"
  dashboard_body = jsonencode({
    widgets = [
      {
        type = "metric", x = 0, y = 0, width = 12, height = 6
        properties = {
          title  = "Peticiones y errores (API)"
          region = var.region
          stat   = "Sum"
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "RequestCount", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.target_group_arn_suffix],
            [".", "HTTPCode_Target_4XX_Count", ".", ".", ".", "."],
            [".", "HTTPCode_Target_5XX_Count", ".", ".", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 0, width = 12, height = 6
        properties = {
          title  = "Latencia de la API (s)"
          region = var.region
          period = 60
          metrics = [
            ["AWS/ApplicationELB", "TargetResponseTime", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.target_group_arn_suffix, { stat = "p50", label = "p50" }],
            ["...", { stat = "p95", label = "p95" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 6, width = 12, height = 6
        properties = {
          title  = "CPU y memoria de la API (%)"
          region = var.region
          stat   = "Average"
          period = 60
          metrics = [
            ["AWS/ECS", "CPUUtilization", "ClusterName", var.cluster_name, "ServiceName", var.service_name],
            [".", "MemoryUtilization", ".", ".", ".", "."],
          ]
        }
      },
      {
        type = "metric", x = 12, y = 6, width = 12, height = 6
        properties = {
          title  = "Tareas en ejecución y sanas"
          region = var.region
          period = 60
          metrics = [
            ["ECS/ContainerInsights", "RunningTaskCount", "ClusterName", var.cluster_name, "ServiceName", var.service_name, { stat = "Average" }],
            ["AWS/ApplicationELB", "HealthyHostCount", "LoadBalancer", var.alb_arn_suffix, "TargetGroup", var.target_group_arn_suffix, { stat = "Minimum" }],
          ]
        }
      },
      {
        type = "metric", x = 0, y = 12, width = 12, height = 6
        properties = {
          title  = "Auditoría: peticiones autenticadas y rechazadas"
          region = var.region
          stat   = "Sum"
          period = 300
          metrics = [
            [local.audit_namespace, "PeticionesAutenticadas"],
            [".", "PeticionesNoAutorizadas"],
          ]
        }
      },
    ]
  })
}

# Presupuesto mensual con avisos al 50, 80 y 100 % (gasto real).
resource "aws_budgets_budget" "monthly" {
  count        = var.alert_email == "" ? 0 : 1
  name         = "${var.name}-mensual"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [50, 80, 100]
    content {
      comparison_operator        = "GREATER_THAN"
      threshold                  = notification.value
      threshold_type             = "PERCENTAGE"
      notification_type          = "ACTUAL"
      subscriber_email_addresses = [var.alert_email]
    }
  }
}

variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "alert_email" {
  description = "Correo para alarmas y presupuesto. Se pasa por terraform.tfvars (no versionado)."
  type        = string
  default     = ""
}

variable "monthly_budget_usd" {
  type    = number
  default = 60
}

variable "latency_p95_threshold_seconds" {
  type    = number
  default = 30
}

variable "api_log_group_name" {
  description = "Grupo de logs de la API (incluye la auditoría en JSON)."
  type        = string
}

variable "unauthorized_threshold_5min" {
  type    = number
  default = 50
}

variable "alb_arn_suffix" {
  type = string
}

variable "target_group_arn_suffix" {
  type = string
}

variable "cluster_name" {
  type = string
}

variable "service_name" {
  type = string
}

output "alerts_topic_arn" {
  value = aws_sns_topic.alerts.arn
}

output "dashboard_name" {
  value = aws_cloudwatch_dashboard.this.dashboard_name
}
