#!/usr/bin/env bash
# Pruebas en vivo de que Clinical Ann Tag corre en AWS (para la presentación). Sólo lee: no crea,
# no cambia ni borra nada, salvo invocar la Lambda del reentrenamiento en modo simulación.
#
# Secciones:
#   cuenta      identidad: cuenta, región y perfil con los que se consulta
#   red         la API responde por CloudFront (cabeceras que pone la red de AWS), WAF y VPC origin
#   seguridad   sin token → 401; Cognito (pool, grupos, usuarios) y dominio de login
#   contenedor  la tarea de ECS en marcha (Fargate Spot, IP privada, hora de arranque) y su imagen en ECR
#   mlops       pipeline de reentrenamiento, registro de modelos, disparo mensual y simulación
#   logs        auditoría de la API de los últimos 10 minutos (usuario, ruta e IP, sin texto clínico)
#   envivo      lo mismo, en directo: se queda escuchando hasta Ctrl+C
#
# Uso: scripts/demostrar.sh                 todas las secciones salvo «envivo»
#      scripts/demostrar.sh --pausa         espera Enter entre secciones (para ir explicando)
#      scripts/demostrar.sh red mlops       sólo esas secciones
#      scripts/demostrar.sh envivo          logs en directo (abrir en otra terminal)
source "$(dirname "$0")/comun.sh"

PAUSA=0
SECCIONES=()
for a in "$@"; do
  case "$a" in
    --pausa) PAUSA=1 ;;
    cuenta | red | seguridad | contenedor | mlops | logs | envivo) SECCIONES+=("$a") ;;
    *) fallo "Sección desconocida: $a (cuenta, red, seguridad, contenedor, mlops, logs, envivo)" ;;
  esac
done
[ "${#SECCIONES[@]}" -gt 0 ] || SECCIONES=(cuenta red seguridad contenedor mlops logs)

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

titulo() { printf '\n\033[1;36m━━ %s ━━\033[0m\n' "$*"; }
dato() { printf '  \033[1m%-22s\033[0m %s\n' "$1" "$2"; }
pausa() { [ "$PAUSA" = "1" ] && read -r -p $'\n  (Enter para continuar) ' _ || true; }
filtro_auditoria='{ $.event = "request" || $.event = "unauthorized" }'

comprobar_sesion
tf_init
infra_existe || fallo "No hay infraestructura desplegada: scripts/levantar-todo.sh."
URL="$(salida_tf api_url)"
DOMINIO="${URL#https://}"

seccion_cuenta() {
  titulo "1. Cuenta de AWS"
  aws sts get-caller-identity --output json >"$TMP/id.json"
  dato "Cuenta" "$(jq -r .Account "$TMP/id.json")"
  dato "Identidad" "$(jq -r .Arn "$TMP/id.json")"
  dato "Región" "$AWS_REGION"
  dato "Recursos en Terraform" "$(tf state list | wc -l) (estado remoto en S3)"
}

seccion_red() {
  titulo "2. La API responde a través de CloudFront"
  dato "URL" "$URL"
  echo "  Cabeceras de la respuesta a /api/v1/health/ (las añade la red de AWS, no la aplicación):"
  curl -s -D - -o "$TMP/health.json" --max-time 20 "$URL/api/v1/health/" \
    | grep -iE '^(HTTP/|via|x-cache|x-amz-cf-pop|x-amz-cf-id|server):' | sed 's/^/    /' | tr -d '\r'
  dato "Cuerpo" "$(jq -c '{status, model_loaded, ner_model, auth_required}' "$TMP/health.json" 2>/dev/null \
    || tr -d '\n' <"$TMP/health.json" | cut -c1-160)"

  aws cloudfront list-distributions --output json \
    --query "DistributionList.Items[?DomainName=='$DOMINIO'] | [0]" >"$TMP/cf.json"
  dato "Distribución" "$(jq -r '.Id + " · " + .Status' "$TMP/cf.json")"
  dato "WAF asociado" "$(jq -r '.WebACLId | split("/") | .[-2] // "ninguno"' "$TMP/cf.json")"
  dato "Origen" "$(jq -r '.Origins.Items[0] | .DomainName + (if .VpcOriginConfig then "  (VPC origin: ALB interno, sin IP pública)" else "" end)' "$TMP/cf.json")"
}

seccion_seguridad() {
  titulo "3. Seguridad: autenticación obligatoria"
  local codigo
  codigo="$(curl -s -o /dev/null -w '%{http_code}' --max-time 20 -X POST "$URL/api/v1/ner/entities" \
    -H 'Content-Type: application/json' -d '{"text":"texto de prueba"}')"
  dato "POST /ner sin token" "HTTP $codigo $([ "$codigo" = "401" ] && echo '(rechazado: falta el JWT de Cognito)')"
  local pool
  pool="$(salida_tf cognito_user_pool_id)"
  dato "Cognito user pool" "$(aws cognito-idp describe-user-pool --user-pool-id "$pool" \
    --query 'UserPool.[Name,Id]' --output text | tr '\t' ' ')"
  dato "Grupos (roles)" "$(aws cognito-idp list-groups --user-pool-id "$pool" \
    --query 'Groups[].GroupName' --output text | tr '\t' ' ')"
  dato "Usuarios" "$(aws cognito-idp list-users --user-pool-id "$pool" --query 'length(Users)' --output text) (sin auto-registro: los crea un admin)"
  dato "Login" "$(salida_tf cognito_hosted_ui)"
}

seccion_contenedor() {
  titulo "4. La API es un contenedor en ECS Fargate"
  aws ecs describe-services --cluster "$CLUSTER" --services "$SERVICIO" --output json \
    --query 'services[0].{d:desiredCount,r:runningCount,cp:capacityProviderStrategy[0].capacityProvider,tg:loadBalancers[0].targetGroupArn}' >"$TMP/svc.json"
  dato "Servicio" "$CLUSTER/$SERVICIO · $(jq -r '"\(.r)/\(.d) tareas · \(.cp // "FARGATE")"' "$TMP/svc.json")"
  local tarea
  tarea="$(aws ecs list-tasks --cluster "$CLUSTER" --service-name "$SERVICIO" --desired-status RUNNING \
    --query 'taskArns[0]' --output text)"
  if [ "$tarea" = "None" ] || [ -z "$tarea" ]; then
    aviso "No hay tareas en marcha: la API está apagada (scripts/encender.sh)."
  else
    aws ecs describe-tasks --cluster "$CLUSTER" --tasks "$tarea" --output json --query 'tasks[0]' >"$TMP/task.json"
    dato "Tarea" "$(jq -r '.taskArn | split("/") | .[-1]' "$TMP/task.json")"
    dato "Estado" "$(jq -r '"\(.lastStatus) · \(.capacityProviderName // .launchType)"' "$TMP/task.json")"
    dato "Salud en el ALB" "$(aws elbv2 describe-target-health --target-group-arn "$(jq -r .tg "$TMP/svc.json")" \
      --query 'TargetHealthDescriptions[].[Target.Id,TargetHealth.State]' --output text | tr '\t' ' ' | paste -sd ',' -)"
    dato "En marcha desde" "$(jq -r '.startedAt' "$TMP/task.json")"
    dato "Zona / IP privada" "$(jq -r '.availabilityZone + " / " + ([.attachments[0].details[] | select(.name=="privateIPv4Address") | .value][0])' "$TMP/task.json")"
    dato "CPU / memoria" "$(jq -r '"\(.cpu) / \(.memory) MiB"' "$TMP/task.json")"
    dato "Imagen" "$(jq -r '.containers[0].image | split("/") | .[-1]' "$TMP/task.json")"
  fi
  local etiqueta
  etiqueta="$(etiqueta_imagen)"
  aws ecr describe-images --repository-name "$REPO_ECR" --image-ids "imageTag=$etiqueta" --output json \
    --query 'imageDetails[0].{p:imagePushedAt,t:imageSizeInBytes,d:imageDigest,s:imageScanFindingsSummary.findingSeverityCounts}' >"$TMP/img.json"
  dato "ECR" "$REPO_ECR:$etiqueta · $(jq -r '"\(.t/1048576|floor) MB · subida \(.p)"' "$TMP/img.json")"
  dato "Digest" "$(jq -r '.d' "$TMP/img.json")"
  dato "Escaneo de vulnerab." "$(jq -c '.s // "sin hallazgos"' "$TMP/img.json")"
}

seccion_mlops() {
  titulo "5. Reentrenamiento mensual (montado, sin ejecutar)"
  if ! mlops_existe; then
    aviso "El escenario de reentrenamiento no está desplegado (enable_mlops = false)."
    return 0
  fi
  aws sagemaker describe-pipeline --pipeline-name "$PIPELINE" --output json >"$TMP/pipe.json"
  dato "Pipeline" "$PIPELINE · $(jq -r .PipelineStatus "$TMP/pipe.json")"
  dato "Pasos" "$(jq -r '.PipelineDefinition | fromjson | [.Steps[] | .Name, (.Arguments.IfSteps[]?.Name), (.Arguments.ElseSteps[]?.Name | "si no: " + .)] | join(" → ")' "$TMP/pipe.json")"
  dato "Entrenamiento" "$(jq -r '.PipelineDefinition | fromjson | (.Parameters[] | select(.Name=="InstanciaEntrenamiento") | .DefaultValue) + " Spot, en la subred ML sin Internet"' "$TMP/pipe.json")"
  dato "Ejecuciones" "$(aws sagemaker list-pipeline-executions --pipeline-name "$PIPELINE" \
    --query 'length(PipelineExecutionSummaries)' --output text)"
  echo "  Registro de modelos ($GRUPO_MODELOS):"
  aws sagemaker list-model-packages --model-package-group-name "$GRUPO_MODELOS" --output json \
    --query 'ModelPackageSummaryList[].{v:ModelPackageVersion,e:ModelApprovalStatus,f:CreationTime,d:ModelPackageDescription}' \
    | jq -r '.[] | "    v\(.v)  \(.e)  \(.f | .[0:10])  \(.d)"'
  dato "Disparo" "$(aws scheduler get-schedule --name "$HORARIO" \
    --query '[ScheduleExpression,ScheduleExpressionTimezone,State]' --output text | tr '\t' ' ')"
  echo "  Simulación del disparo mensual (Lambda en modo simular: decide, pero no lanza nada):"
  aws lambda invoke --function-name "$LAMBDA_DISPARO" --cli-binary-format raw-in-base64-out \
    --payload '{"simular": true}' "$TMP/lambda.json" >/dev/null
  jq -r '"    decisión: \(.accion)\n    motivo:   \(.motivo)"' "$TMP/lambda.json"
}

seccion_logs() {
  titulo "6. Auditoría de la API: últimos 10 minutos"
  echo "  Grupo $LOG_API (CloudWatch Logs). Sólo usuario, ruta e IP: nunca texto clínico."
  aws logs tail "$LOG_API" --since 10m --format short --filter-pattern "$filtro_auditoria" \
    | tail -15 | sed 's/^/    /'
}

seccion_envivo() {
  titulo "Auditoría de la API en directo (Ctrl+C para salir)"
  echo "  Haz una petición desde el panel y aparecerá aquí en unos segundos."
  aws logs tail "$LOG_API" --follow --since 1m --format short --filter-pattern "$filtro_auditoria"
}

for s in "${SECCIONES[@]}"; do
  "seccion_$s"
  [ "$s" = "envivo" ] || pausa
done
