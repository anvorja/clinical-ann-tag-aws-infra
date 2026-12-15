# MLOps: escenario del reentrenamiento mensual (aws-ner/03_MLOPS_Y_VERSIONADO.md §4-5).
#
#   EventBridge Scheduler (día 1, 03:00) → Lambda «disparo»
#     ¿hay un manifiesto de corpus nuevo con suficientes documentos? si no, termina sin coste
#     si sí → SageMaker Pipeline: Validar → Preparar → Entrenar (GPU Spot) → Evaluar
#                                 → Comparar con el campeón → Registrar (aprobación manual)
#   Model Registry: grupo de modelos con el campeón y los candidatos, con su linaje.
#
# En reposo no cuesta nada: el pipeline, el registro, el scheduler y la Lambda sólo cobran al
# ejecutarse; el bucket, por lo que guarde. Los trabajos corren en la capa ML de la VPC, sin
# ruta a Internet: leen S3 por el endpoint de puerta de enlace y el modelo base desde el bucket.

data "aws_caller_identity" "current" {}
data "aws_partition" "current" {}

locals {
  account_id = data.aws_caller_identity.current.account_id
  bucket     = "${var.name}-corpus-${local.account_id}"
  s3         = "s3://${local.bucket}"
  pipeline   = "${var.name}-reentrenamiento"
  grupo      = "${var.name}-ner"
}

# ---------- Corpus y artefactos ----------
# Prefijos (03_MLOPS §4): entrada/, documentos/, manifiestos/, derivados/, modelos-base/,
# codigo/, ejecuciones/, checkpoints/.
resource "aws_s3_bucket" "corpus" {
  bucket        = local.bucket
  force_destroy = true # dev: destruir-todo.sh lo vacía. En prod: false + Object Lock (gobernanza)
}

resource "aws_s3_bucket_versioning" "corpus" {
  bucket = aws_s3_bucket.corpus.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "corpus" {
  bucket = aws_s3_bucket.corpus.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_public_access_block" "corpus" {
  bucket                  = aws_s3_bucket.corpus.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "corpus" {
  bucket = aws_s3_bucket.corpus.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

# Sólo HTTPS.
data "aws_iam_policy_document" "corpus_bucket" {
  statement {
    sid       = "SoloTLS"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.corpus.arn, "${aws_s3_bucket.corpus.arn}/*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "corpus" {
  bucket     = aws_s3_bucket.corpus.id
  policy     = data.aws_iam_policy_document.corpus_bucket.json
  depends_on = [aws_s3_bucket_public_access_block.corpus]
}

# Las ejecuciones y checkpoints viejos se borran solos; el corpus y los manifiestos, nunca.
resource "aws_s3_bucket_lifecycle_configuration" "corpus" {
  bucket = aws_s3_bucket.corpus.id

  rule {
    id     = "checkpoints"
    status = "Enabled"
    filter {
      prefix = "checkpoints/"
    }
    expiration {
      days = 14
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }

  rule {
    id     = "versiones-antiguas-de-ejecuciones"
    status = "Enabled"
    filter {
      prefix = "ejecuciones/"
    }
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
  }
}

# Código de los pasos del pipeline (contrato de entradas y salidas fijo).
resource "aws_s3_object" "codigo" {
  for_each = fileset("${path.module}/codigo", "*.py")

  bucket = aws_s3_bucket.corpus.id
  key    = "codigo/${each.value}"
  source = "${path.module}/codigo/${each.value}"
  etag   = filemd5("${path.module}/codigo/${each.value}")
}

# ---------- Registro de modelos ----------
resource "aws_sagemaker_model_package_group" "ner" {
  model_package_group_name        = local.grupo
  model_package_group_description = "NER clínico (XLM-RoBERTa). Campeón aprobado y candidatos del reentrenamiento mensual."
}

# ---------- Red de los trabajos ----------
data "aws_prefix_list" "s3" {
  name = "com.amazonaws.${var.region}.s3"
}

resource "aws_security_group" "jobs" {
  name        = "${var.name}-mlops-jobs"
  description = "Trabajos de SageMaker en la capa ML: sin entrada; salida solo a S3"
  vpc_id      = var.vpc_id
  tags        = { Name = "${var.name}-mlops-jobs" }
}

resource "aws_vpc_security_group_egress_rule" "jobs_s3" {
  security_group_id = aws_security_group.jobs.id
  description       = "S3 por el endpoint de puerta de enlace"
  ip_protocol       = "tcp"
  from_port         = 443
  to_port           = 443
  prefix_list_id    = data.aws_prefix_list.s3.id
}

# ---------- Rol de ejecución del pipeline y de sus trabajos ----------
data "aws_iam_policy_document" "sagemaker_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["sagemaker.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "sagemaker" {
  name               = "${var.name}-mlops-sagemaker"
  assume_role_policy = data.aws_iam_policy_document.sagemaker_assume.json
}

data "aws_iam_policy_document" "sagemaker" {
  statement {
    sid       = "Corpus"
    actions   = ["s3:GetObject", "s3:PutObject", "s3:ListBucket", "s3:GetBucketLocation"]
    resources = [aws_s3_bucket.corpus.arn, "${aws_s3_bucket.corpus.arn}/*"]
  }

  statement {
    sid = "Trabajos"
    actions = [
      "sagemaker:CreateProcessingJob", "sagemaker:DescribeProcessingJob", "sagemaker:StopProcessingJob",
      "sagemaker:CreateTrainingJob", "sagemaker:DescribeTrainingJob", "sagemaker:StopTrainingJob",
      "sagemaker:AddTags",
    ]
    resources = ["arn:${data.aws_partition.current.partition}:sagemaker:${var.region}:${local.account_id}:*"]
  }

  statement {
    sid = "Registro"
    actions = [
      "sagemaker:CreateModelPackage", "sagemaker:DescribeModelPackage",
      "sagemaker:DescribeModelPackageGroup",
    ]
    resources = [
      aws_sagemaker_model_package_group.ner.arn,
      "arn:${data.aws_partition.current.partition}:sagemaker:${var.region}:${local.account_id}:model-package/${local.grupo}/*",
    ]
  }

  statement {
    sid       = "PasarseASiMismo"
    actions   = ["iam:PassRole"]
    resources = [aws_iam_role.sagemaker.arn]
    condition {
      test     = "StringEquals"
      variable = "iam:PassedToService"
      values   = ["sagemaker.amazonaws.com"]
    }
  }

  statement {
    sid = "Imagenes"
    actions = [
      "ecr:GetAuthorizationToken", "ecr:BatchGetImage", "ecr:GetDownloadUrlForLayer",
      "ecr:BatchCheckLayerAvailability",
    ]
    resources = ["*"]
  }

  statement {
    sid = "Logs"
    actions = [
      "logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams",
    ]
    resources = ["arn:${data.aws_partition.current.partition}:logs:${var.region}:${local.account_id}:log-group:/aws/sagemaker/*"]
  }

  statement {
    sid       = "Metricas"
    actions   = ["cloudwatch:PutMetricData"]
    resources = ["*"]
  }

  # Interfaces de red de los trabajos en la capa ML.
  statement {
    sid = "RedVPC"
    actions = [
      "ec2:CreateNetworkInterface", "ec2:CreateNetworkInterfacePermission",
      "ec2:DeleteNetworkInterface", "ec2:DeleteNetworkInterfacePermission",
      "ec2:DescribeNetworkInterfaces", "ec2:DescribeVpcs", "ec2:DescribeDhcpOptions",
      "ec2:DescribeSubnets", "ec2:DescribeSecurityGroups",
    ]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "sagemaker" {
  role   = aws_iam_role.sagemaker.id
  policy = data.aws_iam_policy_document.sagemaker.json
}

# ---------- Pipeline ----------
locals {
  vpc_config = {
    SecurityGroupIds = [aws_security_group.jobs.id]
    Subnets          = var.ml_subnet_ids
  }

  ejecucion = { Get = "Execution.PipelineExecutionId" }

  # s3://<bucket>/ejecuciones/<id>/<parte>
  salida = { for parte in ["validacion", "bio", "modelo", "evaluacion", "checkpoints"] :
    parte => { "Std:Join" = { On = "/", Values = ["${local.s3}/ejecuciones", local.ejecucion, parte] } }
  }

  entrada = {
    codigo      = { s3 = "${local.s3}/codigo/", local = "/opt/ml/processing/input/codigo" }
    manifiestos = { s3 = "${local.s3}/manifiestos/", local = "/opt/ml/processing/input/manifiestos" }
    documentos  = { s3 = "${local.s3}/documentos/", local = "/opt/ml/processing/input/documentos" }
    modelo_base = { s3 = "${local.s3}/modelos-base/${var.base_model}/", local = "/opt/ml/processing/input/modelo_base" }
  }

  procesamiento_entrada = { for k, v in local.entrada : k => {
    InputName  = k
    AppManaged = false
    S3Input = {
      S3Uri                  = v.s3
      LocalPath              = v.local
      S3DataType             = "S3Prefix"
      S3InputMode            = "File"
      S3DataDistributionType = "FullyReplicated"
    }
  } }

  canal = { for k, uri in {
    codigo      = "${local.s3}/codigo/"
    modelo_base = "${local.s3}/modelos-base/${var.base_model}/"
    datos       = { Get = "Steps.Preparar.ProcessingOutputConfig.Outputs['bio'].S3Output.S3Uri" }
    } : k => {
    ChannelName = k
    DataSource = { S3DataSource = {
      S3DataType             = "S3Prefix"
      S3Uri                  = uri
      S3DataDistributionType = "FullyReplicated"
    } }
  } }

  version_corpus = { Get = "Parameters.VersionCorpus" }

  paso_procesamiento = {
    for nombre, p in {
      Validar = {
        script   = "validar.py"
        imagen   = var.processing_image
        tipo     = var.processing_instance_type
        entradas = ["codigo", "manifiestos", "documentos"]
        salida   = "validacion"
        extra    = {}
      }
      Preparar = {
        script   = "preparar.py"
        imagen   = var.processing_image
        tipo     = var.processing_instance_type
        entradas = ["codigo", "manifiestos", "documentos", "modelo_base"]
        salida   = "bio"
        extra    = { DependsOn = ["Validar"] } # no usa salidas de Validar: la dependencia es explícita
      }
      } : nombre => merge(p.extra, {
        Name = nombre
        Type = "Processing"
        Arguments = {
          RoleArn = aws_iam_role.sagemaker.arn
          ProcessingResources = { ClusterConfig = {
            InstanceType = p.tipo, InstanceCount = 1, VolumeSizeInGB = 30
          } }
          AppSpecification = {
            ImageUri            = p.imagen
            ContainerEntrypoint = ["python3", "/opt/ml/processing/input/codigo/${p.script}"]
            ContainerArguments  = ["--version-corpus", local.version_corpus]
          }
          ProcessingInputs = [for e in p.entradas : local.procesamiento_entrada[e]]
          ProcessingOutputConfig = { Outputs = [{
            OutputName = p.salida
            AppManaged = false
            S3Output = {
              S3Uri        = local.salida[p.salida]
              LocalPath    = "/opt/ml/processing/output"
              S3UploadMode = "EndOfJob"
            }
          }] }
          NetworkConfig     = { VpcConfig = local.vpc_config, EnableNetworkIsolation = false }
          StoppingCondition = { MaxRuntimeInSeconds = 3600 }
        }
    })
  }

  pipeline_definition = {
    Version  = "2020-12-01"
    Metadata = {}
    Parameters = [
      { Name = "VersionCorpus", Type = "String", DefaultValue = "corpus-v1.0" },
      { Name = "VersionConvencion", Type = "String", DefaultValue = "conv-1.0" },
      { Name = "NumDocumentos", Type = "String", DefaultValue = "0" },
      { Name = "UmbralF1", Type = "Float", DefaultValue = 0.0 },
      { Name = "InstanciaEntrenamiento", Type = "String", DefaultValue = var.training_instance_type },
    ]
    PipelineExperimentConfig = {
      ExperimentName = local.pipeline
      TrialName      = local.ejecucion
    }
    Steps = [
      # 1. Validar: offsets, etiquetas, convención, ningún paciente en dos splits, test congelado intacto.
      local.paso_procesamiento["Validar"],

      # 2. Preparar: BRAT → BIO con el tokenizador del modelo base.
      local.paso_procesamiento["Preparar"],

      # 3. Entrenar desde el modelo base (no desde el último) en GPU Spot con checkpoints en S3.
      {
        Name = "Entrenar"
        Type = "Training"
        Arguments = {
          RoleArn = aws_iam_role.sagemaker.arn
          AlgorithmSpecification = {
            TrainingImage       = var.training_image
            TrainingInputMode   = "File"
            ContainerEntrypoint = ["python3", "/opt/ml/input/data/codigo/entrenar.py"]
          }
          HyperParameters = {
            modelo_base    = var.base_model
            semilla        = "42"
            version_corpus = local.version_corpus
          }
          InputDataConfig  = [local.canal["codigo"], local.canal["modelo_base"], local.canal["datos"]]
          OutputDataConfig = { S3OutputPath = local.salida["modelo"] }
          ResourceConfig = {
            InstanceType   = { Get = "Parameters.InstanciaEntrenamiento" }
            InstanceCount  = 1
            VolumeSizeInGB = 50
          }
          EnableManagedSpotTraining = true
          CheckpointConfig          = { S3Uri = local.salida["checkpoints"] }
          StoppingCondition = {
            MaxRuntimeInSeconds  = 4 * 3600
            MaxWaitTimeInSeconds = 8 * 3600
          }
          VpcConfig = local.vpc_config
        }
      },

      # 4. Evaluar en test congelado y acumulado, una sola vez, con el mejor epoch.
      {
        Name = "Evaluar"
        Type = "Processing"
        Arguments = {
          RoleArn = aws_iam_role.sagemaker.arn
          ProcessingResources = { ClusterConfig = {
            InstanceType = var.evaluation_instance_type, InstanceCount = 1, VolumeSizeInGB = 30
          } }
          AppSpecification = {
            ImageUri            = var.training_image
            ContainerEntrypoint = ["python3", "/opt/ml/processing/input/codigo/evaluar.py"]
            ContainerArguments  = ["--version-corpus", local.version_corpus]
          }
          ProcessingInputs = [
            local.procesamiento_entrada["codigo"],
            {
              InputName  = "modelo"
              AppManaged = false
              S3Input = {
                S3Uri                  = { Get = "Steps.Entrenar.ModelArtifacts.S3ModelArtifacts" }
                LocalPath              = "/opt/ml/processing/input/modelo"
                S3DataType             = "S3Prefix"
                S3InputMode            = "File"
                S3DataDistributionType = "FullyReplicated"
              }
            },
            {
              InputName  = "datos"
              AppManaged = false
              S3Input = {
                S3Uri                  = { Get = "Steps.Preparar.ProcessingOutputConfig.Outputs['bio'].S3Output.S3Uri" }
                LocalPath              = "/opt/ml/processing/input/datos"
                S3DataType             = "S3Prefix"
                S3InputMode            = "File"
                S3DataDistributionType = "FullyReplicated"
              }
            },
          ]
          ProcessingOutputConfig = { Outputs = [{
            OutputName = "evaluacion"
            AppManaged = false
            S3Output = {
              S3Uri        = local.salida["evaluacion"]
              LocalPath    = "/opt/ml/processing/output"
              S3UploadMode = "EndOfJob"
            }
          }] }
          NetworkConfig     = { VpcConfig = local.vpc_config, EnableNetworkIsolation = false }
          StoppingCondition = { MaxRuntimeInSeconds = 3600 }
        }
        PropertyFiles = [{
          PropertyFileName = "metricas"
          OutputName       = "evaluacion"
          FilePath         = "metricas.json"
        }]
      },

      # 5. Comparar con el campeón (03_MLOPS §5): no empeorar en test-frozen-v1, ninguna etiqueta
      #    crítica cae más de 2 puntos y el cáncer nuevo alcanza el mínimo. evaluar.py calcula los
      #    dos últimos criterios; la Lambda pasa UmbralF1 = F1 del campeón − 0,005.
      {
        Name = "Comparar"
        Type = "Condition"
        Arguments = {
          Conditions = [
            {
              Type = "GreaterThanOrEqualTo"
              LeftValue = { "Std:JsonGet" = {
                PropertyFile = { Get = "Steps.Evaluar.PropertyFiles.metricas" }
                Path         = "f1_test_frozen"
              } }
              RightValue = { Get = "Parameters.UmbralF1" }
            },
            {
              Type = "Equals"
              LeftValue = { "Std:JsonGet" = {
                PropertyFile = { Get = "Steps.Evaluar.PropertyFiles.metricas" }
                Path         = "criterios_ok"
              } }
              RightValue = 1
            },
          ]
          IfSteps = [
            # 6. Registrar como candidato: no se despliega sin que un ingeniero_ml lo apruebe.
            {
              Name = "Registrar"
              Type = "RegisterModel"
              Arguments = {
                ModelPackageGroupName   = local.grupo
                ModelPackageDescription = "Candidato del reentrenamiento mensual"
                ModelApprovalStatus     = "PendingManualApproval"
                InferenceSpecification = {
                  Containers = [{
                    Image        = var.inference_image
                    ModelDataUrl = { Get = "Steps.Entrenar.ModelArtifacts.S3ModelArtifacts" }
                  }]
                  SupportedContentTypes      = ["application/json"]
                  SupportedResponseMIMETypes = ["application/json"]
                }
                ModelMetrics = { ModelQuality = { Statistics = {
                  ContentType = "application/json"
                  S3Uri = { "Std:Join" = { On = "/", Values = [
                    { Get = "Steps.Evaluar.ProcessingOutputConfig.Outputs['evaluacion'].S3Output.S3Uri" },
                    "metricas.json",
                  ] } }
                } } }
                CustomerMetadataProperties = {
                  corpus_version     = local.version_corpus
                  convention_version = { Get = "Parameters.VersionConvencion" }
                  num_documentos     = { Get = "Parameters.NumDocumentos" }
                  modelo_base        = var.base_model
                  pipeline_execution = local.ejecucion
                }
              }
            },
          ]
          ElseSteps = [
            {
              Name = "NoSuperaAlCampeon"
              Type = "Fail"
              Arguments = {
                ErrorMessage = "El candidato no supera al campeón en el test congelado o en las etiquetas críticas: se conserva el modelo actual."
              }
            },
          ]
        }
      },
    ]
  }
}

resource "aws_sagemaker_pipeline" "reentrenamiento" {
  pipeline_name         = local.pipeline
  pipeline_display_name = local.pipeline
  pipeline_description  = "Reentrenamiento mensual del NER: validar, preparar, entrenar, evaluar, comparar y registrar."
  role_arn              = aws_iam_role.sagemaker.arn
  pipeline_definition   = jsonencode(local.pipeline_definition)

  depends_on = [aws_iam_role_policy.sagemaker]
}

# ---------- Disparo mensual: Scheduler → Lambda ----------
data "archive_file" "disparo" {
  type        = "zip"
  source_file = "${path.module}/lambda/disparo.py"
  output_path = "${path.module}/.build/disparo.zip"
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "disparo" {
  name               = "${var.name}-mlops-disparo"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
}

resource "aws_cloudwatch_log_group" "disparo" {
  name              = "/aws/lambda/${var.name}-disparo-reentrenamiento"
  retention_in_days = var.log_retention_days
}

data "aws_iam_policy_document" "disparo" {
  statement {
    sid       = "LeerManifiestos"
    actions   = ["s3:ListBucket"]
    resources = [aws_s3_bucket.corpus.arn]
    condition {
      test     = "StringLike"
      variable = "s3:prefix"
      values   = ["manifiestos/*"]
    }
  }

  # Manifiestos (sin texto clínico) y métricas de los modelos registrados.
  statement {
    sid       = "LeerManifiestosYMetricas"
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.corpus.arn}/manifiestos/*", "${aws_s3_bucket.corpus.arn}/ejecuciones/*"]
  }

  statement {
    sid       = "ConsultarCampeon"
    actions   = ["sagemaker:ListModelPackages", "sagemaker:DescribeModelPackage"]
    resources = ["*"]
  }

  statement {
    sid       = "LanzarPipeline"
    actions   = ["sagemaker:StartPipelineExecution"]
    resources = [aws_sagemaker_pipeline.reentrenamiento.arn]
  }

  statement {
    sid       = "Logs"
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.disparo.arn}:*"]
  }
}

resource "aws_iam_role_policy" "disparo" {
  role   = aws_iam_role.disparo.id
  policy = data.aws_iam_policy_document.disparo.json
}

resource "aws_lambda_function" "disparo" {
  function_name    = "${var.name}-disparo-reentrenamiento"
  description      = "Decide cada mes si hay corpus nuevo y, si lo hay, lanza el pipeline de reentrenamiento."
  role             = aws_iam_role.disparo.arn
  runtime          = "python3.12"
  handler          = "disparo.handler"
  filename         = data.archive_file.disparo.output_path
  source_code_hash = data.archive_file.disparo.output_base64sha256
  timeout          = 30
  memory_size      = 128

  environment {
    variables = {
      BUCKET                = aws_s3_bucket.corpus.id
      PIPELINE              = aws_sagemaker_pipeline.reentrenamiento.pipeline_name
      GRUPO_MODELOS         = aws_sagemaker_model_package_group.ner.model_package_group_name
      MIN_DOCUMENTOS_NUEVOS = tostring(var.min_new_documents)
      MARGEN_F1             = "0.005"
    }
  }

  depends_on = [aws_cloudwatch_log_group.disparo, aws_iam_role_policy.disparo]
}

data "aws_iam_policy_document" "scheduler_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["scheduler.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "aws:SourceAccount"
      values   = [local.account_id]
    }
  }
}

resource "aws_iam_role" "scheduler" {
  name               = "${var.name}-mlops-scheduler"
  assume_role_policy = data.aws_iam_policy_document.scheduler_assume.json
}

resource "aws_iam_role_policy" "scheduler" {
  role = aws_iam_role.scheduler.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "lambda:InvokeFunction"
      Resource = aws_lambda_function.disparo.arn
    }]
  })
}

resource "aws_scheduler_schedule" "mensual" {
  name                         = "${var.name}-reentrenamiento-mensual"
  description                  = "Día 1 de cada mes: ¿hay corpus nuevo? (si no, no se entrena ni se cobra)"
  schedule_expression          = var.schedule_expression
  schedule_expression_timezone = var.schedule_timezone
  state                        = var.schedule_enabled ? "ENABLED" : "DISABLED"

  flexible_time_window {
    mode = "OFF"
  }

  target {
    arn      = aws_lambda_function.disparo.arn
    role_arn = aws_iam_role.scheduler.arn
    input    = jsonencode({ origen = "scheduler-mensual" })

    retry_policy {
      maximum_retry_attempts = 2
    }
  }
}

# ---------- Avisos por correo (tema SNS de alertas) ----------
# Pipeline fallido (incluye «no supera al campeón») y candidato registrado pendiente de aprobar.
resource "aws_cloudwatch_event_rule" "pipeline_fallido" {
  name        = "${var.name}-mlops-pipeline-fallido"
  description = "El reentrenamiento falló o el candidato no superó al campeón"
  event_pattern = jsonencode({
    source        = ["aws.sagemaker"]
    "detail-type" = ["SageMaker Model Building Pipeline Execution Status Change"]
    detail = {
      pipelineArn                    = [aws_sagemaker_pipeline.reentrenamiento.arn]
      currentPipelineExecutionStatus = ["Failed"]
    }
  })
}

resource "aws_cloudwatch_event_target" "pipeline_fallido" {
  rule = aws_cloudwatch_event_rule.pipeline_fallido.name
  arn  = var.alerts_topic_arn
}

resource "aws_cloudwatch_event_rule" "candidato_registrado" {
  name        = "${var.name}-mlops-candidato-registrado"
  description = "Hay un modelo candidato esperando aprobación del ingeniero de ML"
  event_pattern = jsonencode({
    source        = ["aws.sagemaker"]
    "detail-type" = ["SageMaker Model Package State Change"]
    detail = {
      ModelPackageGroupName = [local.grupo]
      ModelApprovalStatus   = ["PendingManualApproval"]
    }
  })
}

resource "aws_cloudwatch_event_target" "candidato_registrado" {
  rule = aws_cloudwatch_event_rule.candidato_registrado.name
  arn  = var.alerts_topic_arn
}
