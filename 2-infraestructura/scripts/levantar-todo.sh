#!/usr/bin/env bash
# Levanta Clinical Ann Tag en AWS desde cero (o completa lo que falte) y deja la API encendida:
#   0. bucket del estado de Terraform (bootstrap), si no existe
#   1. repositorio ECR y contenedor del secreto de Hugging Face
#   2. token de Hugging Face en Secrets Manager (scripts/cargar-token-hf.sh)
#   3. imagen de la API en ECR (scripts/publicar-imagen.sh)
#   4. todo lo demás con la API encendida, y espera a que /health responda
#   5. campeón en el registro de modelos del reentrenamiento (scripts/registrar-campeon.sh)
#   6. variables del panel en Netlify (scripts/actualizar-netlify.sh)
# Es idempotente: si algo ya existe, se reutiliza. Los usuarios de Cognito se crean aparte
# (scripts/crear-usuario.sh o la consola); un entorno recreado empieza sin usuarios.
#
# Uso: scripts/levantar-todo.sh
#      AUTO_APROBAR=1 scripts/levantar-todo.sh      (sin confirmar cada terraform apply)
source "$(dirname "$0")/comun.sh"
DIR="$(dirname "$0")"

comprobar_sesion
command -v terraform >/dev/null || fallo "Terraform no está instalado."

BUCKET="clinical-ann-tfstate-$CUENTA"
if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
  info "0/6 Bucket del estado: $BUCKET (ya existe)"
else
  info "0/6 Creando el bucket del estado ($BUCKET) ..."
  terraform -chdir="$BOOTSTRAP_DIR" init -input=false >/dev/null
  terraform -chdir="$BOOTSTRAP_DIR" apply -input=false "${APROBAR[@]}" \
    -var "aws_profile=$AWS_PROFILE" -var "account_id=$CUENTA"
fi
tf_init

if aws ecr describe-repositories --repository-names "$REPO_ECR" >/dev/null 2>&1 \
   && aws secretsmanager describe-secret --secret-id "$SECRETO_HF" >/dev/null 2>&1; then
  info "1/6 ECR y secreto de Hugging Face: ya existen"
else
  info "1/6 Creando ECR y el secreto de Hugging Face ..."
  tf apply -input=false "${APROBAR[@]}" -var api_min_count=0 \
    -target=module.ecr -target=aws_secretsmanager_secret.huggingface_token
fi

info "2/6 Token de Hugging Face"
"$DIR/cargar-token-hf.sh" --si-falta

info "3/6 Imagen de la API ($(etiqueta_imagen))"
"$DIR/publicar-imagen.sh"

info "4/6 Infraestructura completa con la API encendida (CloudFront tarda ~5-10 minutos la primera vez) ..."
tf apply -input=false "${APROBAR[@]}" -var api_min_count=1
esperar_api

if mlops_existe; then
  info "5/6 Registro de modelos: campeón actual"
  "$DIR/registrar-campeon.sh"
else
  info "5/6 Escenario de reentrenamiento desactivado (enable_mlops = false); se omite."
fi

info "6/6 Panel en Netlify"
"$DIR/actualizar-netlify.sh"

echo
info "Listo. Revisa también:"
echo "  - Si el entorno era nuevo: confirma la suscripción a las alarmas (correo de AWS Notifications)"
echo "    y crea los usuarios del panel (scripts/crear-usuario.sh <correo> admin)."
echo "  - Apaga la API al terminar: scripts/apagar.sh (o todo: scripts/destruir-todo.sh)."
