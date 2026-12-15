# Funciones comunes de los scripts de operación. No se ejecuta: se carga con
#   source "$(dirname "$0")/comun.sh"
#
# Variables que se pueden cambiar desde fuera:
#   CLINICAL_AWS_PROFILE  perfil de la AWS CLI          (por defecto clinical-mlops)
#   BACKEND_DIR           repo del backend para la imagen (por defecto ../xlm-roberta-railway)
#   AUTO_APROBAR=1        terraform apply/destroy sin pedir confirmación
set -euo pipefail
umask 077

RAIZ="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ENV_DIR="$RAIZ/envs/dev"
BOOTSTRAP_DIR="$RAIZ/bootstrap"
BACKEND_DIR="${BACKEND_DIR:-$RAIZ/../xlm-roberta-railway}"

# El perfil se fija aquí: el de la terminal (p. ej. default) puede apuntar a otra cuenta.
export AWS_PROFILE="${CLINICAL_AWS_PROFILE:-clinical-mlops}"
export AWS_REGION="us-east-2" AWS_DEFAULT_REGION="us-east-2" AWS_PAGER=""

NOMBRE="clinical-ann-dev"
CLUSTER="$NOMBRE"
SERVICIO="api"
REPO_ECR="clinical-ann/api"
SECRETO_HF="$NOMBRE/huggingface-token"
LOG_API="/ecs/$NOMBRE/api"

# Reentrenamiento mensual (modules/mlops)
GRUPO_MODELOS="$NOMBRE-ner"
PIPELINE="$NOMBRE-reentrenamiento"
LAMBDA_DISPARO="$NOMBRE-disparo-reentrenamiento"
HORARIO="$NOMBRE-reentrenamiento-mensual"
MODELO_HF="anvorja/panoncology-biomedical-ner-sp"

APROBAR=()
[ "${AUTO_APROBAR:-0}" = "1" ] && APROBAR=(-auto-approve)

info() { printf '\033[1;34m==>\033[0m %s\n' "$*"; }
aviso() { printf '\033[1;33m[aviso]\033[0m %s\n' "$*" >&2; }
fallo() { printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2; exit 1; }

tf() { terraform -chdir="$ENV_DIR" "$@"; }

# Valor de una variable en envs/dev/terraform.tfvars (vacío si no está).
tfvar() {
  [ -f "$ENV_DIR/terraform.tfvars" ] || return 0
  sed -n "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"\{0,1\}\([^\"#]*\)\"\{0,1\}.*/\1/p" \
    "$ENV_DIR/terraform.tfvars" | head -1 | xargs
}

# Sesión válida y en la cuenta de terraform.tfvars (nunca en otra).
comprobar_sesion() {
  [ -f "$ENV_DIR/terraform.tfvars" ] || fallo "Falta envs/dev/terraform.tfvars (copia terraform.tfvars.example)."
  [ -f "$ENV_DIR/backend.hcl" ] || fallo "Falta envs/dev/backend.hcl (copia backend.hcl.example)."
  local esperada
  esperada="$(tfvar account_id)"
  [ -n "$esperada" ] || fallo "account_id está vacío en terraform.tfvars."
  if ! CUENTA="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)"; then
    fallo "La sesión de AWS del perfil $AWS_PROFILE no es válida o caducó. Ejecuta: aws login --profile $AWS_PROFILE"
  fi
  [ "$CUENTA" = "$esperada" ] || fallo "El perfil $AWS_PROFILE apunta a la cuenta $CUENTA, no a $esperada."
  export CUENTA
}

tf_init() {
  tf init -input=false -reconfigure -backend-config=backend.hcl >/dev/null
}

# ¿Hay recursos en el estado? (falso si el entorno está destruido)
infra_existe() {
  [ -n "$(tf state list 2>/dev/null | head -1)" ]
}

salida_tf() { tf output -raw "$1" 2>/dev/null || true; }

# Etiqueta de la imagen que usará Terraform (tfvars o valor por defecto).
etiqueta_imagen() {
  local t
  t="$(tfvar api_image_tag)"
  [ -n "$t" ] || t="$(sed -n '/variable "api_image_tag"/,/^}/s/.*default[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "$ENV_DIR/variables.tf")"
  [ -n "$t" ] || fallo "No se pudo leer api_image_tag."
  printf '%s' "$t"
}

imagen_en_ecr() {
  aws ecr describe-images --repository-name "$REPO_ECR" --image-ids "imageTag=$1" >/dev/null 2>&1
}

# ¿El secreto de Hugging Face ya tiene un valor cargado?
secreto_hf_cargado() {
  local v
  v="$(aws secretsmanager describe-secret --secret-id "$SECRETO_HF" \
        --query 'length(VersionIdsToStages || `{}`)' --output text 2>/dev/null || echo 0)"
  [ "${v:-0}" != "0" ] && [ "$v" != "None" ]
}

# Espera a que el servicio quede estable y comprueba /health a través de CloudFront.
esperar_api() {
  info "Esperando a que la API arranque (el modelo tarda 2-3 minutos en cargar)..."
  aws ecs wait services-stable --cluster "$CLUSTER" --services "$SERVICIO" \
    || aviso "ECS todavía no reporta el servicio estable; revisa la consola o vuelve a ejecutar scripts/estado.sh."
  local url codigo i
  url="$(salida_tf api_url)"
  [ -n "$url" ] || { aviso "Sin output api_url."; return 0; }
  for i in $(seq 1 30); do
    codigo="$(curl -s -o /dev/null -w '%{http_code}' --max-time 15 "$url/api/v1/health/" || true)"
    [ "$codigo" = "200" ] && break
    sleep 10
  done
  if [ "$codigo" = "200" ]; then
    info "API lista: $url"
    curl -s --max-time 15 "$url/api/v1/health/"; echo
  else
    aviso "La API aún responde $codigo en $url/api/v1/health/ (puede tardar unos minutos más)."
  fi
}

# ¿Está montado el escenario de reentrenamiento?
mlops_existe() {
  aws sagemaker describe-model-package-group --model-package-group-name "$GRUPO_MODELOS" >/dev/null 2>&1
}
