#!/usr/bin/env bash
# Registra el modelo actual como «campeón» (aprobado) en el Model Registry de SageMaker, para que
# el reentrenamiento mensual tenga con quién compararse. Es el modelo que sirve la API: su imagen
# de ECR y el modelo de Hugging Face que descarga al arrancar.
#
# No inventa métricas: la línea base en test aún no está medida (03_MLOPS_Y_VERSIONADO.md §2), así
# que el campeón se registra sin métricas y la Lambda usa umbral 0 hasta que se mida.
# Idempotente: si ya hay un modelo aprobado en el grupo, no hace nada.
#
# Uso: scripts/registrar-campeon.sh
source "$(dirname "$0")/comun.sh"

comprobar_sesion
tf_init
mlops_existe || fallo "No existe el grupo $GRUPO_MODELOS: aplica antes Terraform (scripts/levantar-todo.sh)."

aprobados="$(aws sagemaker list-model-packages --model-package-group-name "$GRUPO_MODELOS" \
  --model-approval-status Approved --query 'length(ModelPackageSummaryList)' --output text)"
if [ "$aprobados" != "0" ]; then
  info "Ya hay un campeón aprobado en $GRUPO_MODELOS; no se registra otro."
  exit 0
fi

ETIQUETA="$(etiqueta_imagen)"
imagen_en_ecr "$ETIQUETA" || fallo "La imagen $ETIQUETA no está en ECR: ejecuta scripts/publicar-imagen.sh."
IMAGEN="$(salida_tf ecr_repository_url):$ETIQUETA"

info "Registrando el campeón (imagen $ETIQUETA, modelo $MODELO_HF) ..."
aws sagemaker create-model-package \
  --model-package-group-name "$GRUPO_MODELOS" \
  --model-package-description "Modelo inicial: entrenado en Colab con split por oración. Línea base en test pendiente de medir." \
  --model-approval-status Approved \
  --inference-specification "$(jq -nc --arg img "$IMAGEN" '{
      Containers: [{Image: $img}],
      SupportedContentTypes: ["application/json"],
      SupportedResponseMIMETypes: ["application/json"]}')" \
  --customer-metadata-properties "$(jq -nc --arg m "$MODELO_HF" --arg t "$ETIQUETA" '{
      modelo_hf: $m, imagen_api: $t, corpus_version: "corpus-v0", convention_version: "conv-1.0",
      num_documentos: "0", entrenado_en: "colab", linea_base_test: "pendiente"}')" \
  --query ModelPackageArn --output text
