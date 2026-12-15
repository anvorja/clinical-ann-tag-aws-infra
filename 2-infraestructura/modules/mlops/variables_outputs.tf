variable "name" {
  type = string
}

variable "region" {
  type = string
}

variable "vpc_id" {
  type = string
}

variable "ml_subnet_ids" {
  description = "Capa ML de la VPC: sin ruta a Internet, S3 por endpoint de puerta de enlace."
  type        = list(string)
}

variable "alerts_topic_arn" {
  description = "Tema SNS de alertas (pipeline fallido, candidato pendiente de aprobar)."
  type        = string
}

variable "inference_image" {
  description = "Imagen de inferencia que se asocia a los modelos registrados (la de la API en ECR)."
  type        = string
}

variable "base_model" {
  description = "Modelo base desde el que se reentrena siempre (no desde el último). Se copia a s3://<bucket>/modelos-base/<modelo>/ porque la capa ML no tiene Internet."
  type        = string
  default     = "xlm-roberta-large"
}

# Imágenes oficiales de AWS (Deep Learning Containers y SageMaker) en us-east-2.
# No se descargan hasta que el pipeline se ejecuta.
variable "training_image" {
  type    = string
  default = "763104351884.dkr.ecr.us-east-2.amazonaws.com/huggingface-pytorch-training:2.1.0-transformers4.36.0-gpu-py310-cu121-ubuntu20.04"
}

variable "processing_image" {
  type    = string
  default = "257758044811.dkr.ecr.us-east-2.amazonaws.com/sagemaker-scikit-learn:1.2-1-cpu-py3"
}

variable "training_instance_type" {
  description = "GPU para entrenar (Spot). La cuenta tiene cuota 1 de ml.g5.xlarge Spot (el valor por defecto de AWS es 0)."
  type        = string
  default     = "ml.g5.xlarge"
}

variable "processing_instance_type" {
  type    = string
  default = "ml.t3.medium"
}

variable "evaluation_instance_type" {
  type    = string
  default = "ml.m5.xlarge"
}

variable "schedule_expression" {
  description = "Día 1 de cada mes a las 03:00."
  type        = string
  default     = "cron(0 3 1 * ? *)"
}

variable "schedule_timezone" {
  type    = string
  default = "America/Bogota"
}

variable "schedule_enabled" {
  type    = bool
  default = true
}

variable "min_new_documents" {
  description = "Documentos nuevos mínimos para que valga la pena reentrenar."
  type        = number
  default     = 50
}

variable "log_retention_days" {
  type    = number
  default = 30
}

output "bucket" {
  value = aws_s3_bucket.corpus.id
}

output "pipeline_name" {
  value = aws_sagemaker_pipeline.reentrenamiento.pipeline_name
}

output "model_package_group" {
  value = aws_sagemaker_model_package_group.ner.model_package_group_name
}

output "trigger_function" {
  value = aws_lambda_function.disparo.function_name
}

output "schedule_name" {
  value = aws_scheduler_schedule.mensual.name
}
