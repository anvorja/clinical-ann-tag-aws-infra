#!/usr/bin/env bash
# Muestra el estado del entorno: si existe, si la API está encendida, imagen, token, usuarios y /health.
#
# Uso: scripts/estado.sh
source "$(dirname "$0")/comun.sh"

comprobar_sesion
echo "Cuenta $CUENTA · perfil $AWS_PROFILE · región $AWS_REGION"
tf_init
if ! infra_existe; then
  echo "Infraestructura: no creada (scripts/levantar-todo.sh)"
  exit 0
fi
echo "Infraestructura: creada ($(tf state list | wc -l) recursos en el estado)"

ETIQUETA="$(etiqueta_imagen)"
imagen_en_ecr "$ETIQUETA" && echo "Imagen $ETIQUETA:  en ECR" || echo "Imagen $ETIQUETA:  FALTA en ECR (scripts/publicar-imagen.sh)"
secreto_hf_cargado && echo "Token Hugging Face: cargado" || echo "Token Hugging Face: FALTA (scripts/cargar-token-hf.sh)"

read -r deseadas activas < <(aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICIO" \
  --query 'services[0].[desiredCount,runningCount]' --output text 2>/dev/null || echo "? ?")
echo "API: $activas/$deseadas tareas $([ "$deseadas" = "0" ] && echo '(apagada)' || echo '(encendida, ~3 USD/día)')"

POOL="$(salida_tf cognito_user_pool_id)"
[ -n "$POOL" ] && echo "Usuarios en Cognito: $(aws cognito-idp list-users --user-pool-id "$POOL" --query 'length(Users)' --output text)"

URL="$(salida_tf api_url)"
echo "URL de la API: $URL"
if [ "$deseadas" != "0" ] && [ -n "$URL" ]; then
  echo "Health: $(curl -s --max-time 15 "$URL/api/v1/health/" || echo 'sin respuesta')"
fi

if mlops_existe; then
  echo "Reentrenamiento: pipeline $PIPELINE · $(aws sagemaker list-model-packages --model-package-group-name "$GRUPO_MODELOS" \
    --query 'length(ModelPackageSummaryList)' --output text) modelo(s) registrado(s) · disparo $(aws scheduler get-schedule \
    --name "$HORARIO" --query '[ScheduleExpression,ScheduleExpressionTimezone,State]' --output text 2>/dev/null | tr '\t' ' ')"
else
  echo "Reentrenamiento: no montado"
fi
