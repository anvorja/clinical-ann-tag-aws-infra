#!/usr/bin/env bash
# Construye la imagen del backend y la sube a ECR con la etiqueta de api_image_tag (o la indicada).
# Si la etiqueta ya está en ECR no hace nada (las etiquetas son inmutables).
#
# Se construye con --provenance=false --sbom=false para que la etiqueta apunte a un solo manifiesto
# (ver README, «Imagen de la API»). Al terminar muestra el resultado del escaneo de ECR.
#
# Uso: scripts/publicar-imagen.sh [etiqueta]
source "$(dirname "$0")/comun.sh"

comprobar_sesion
tf_init
ETIQUETA="${1:-$(etiqueta_imagen)}"

aws ecr describe-repositories --repository-names "$REPO_ECR" >/dev/null 2>&1 \
  || fallo "El repositorio $REPO_ECR no existe: ejecuta antes terraform apply (o scripts/levantar-todo.sh)."
REGISTRO="$CUENTA.dkr.ecr.$AWS_REGION.amazonaws.com"
IMAGEN="$REGISTRO/$REPO_ECR:$ETIQUETA"

if imagen_en_ecr "$ETIQUETA"; then
  info "La imagen $ETIQUETA ya está en ECR; no se reconstruye."
  exit 0
fi

[ -f "$BACKEND_DIR/Dockerfile" ] || fallo "No se encuentra el backend en $BACKEND_DIR (define BACKEND_DIR)."
command -v docker >/dev/null || fallo "Docker no está instalado."
if [ -d "$BACKEND_DIR/.git" ]; then
  info "Backend: $(git -C "$BACKEND_DIR" describe --tags --always --dirty) en la rama $(git -C "$BACKEND_DIR" branch --show-current)"
  [ -z "$(git -C "$BACKEND_DIR" status --porcelain)" ] || aviso "El backend tiene cambios sin commit: entrarán en la imagen."
fi

info "Construyendo $IMAGEN ..."
docker build --pull --provenance=false --sbom=false -t "$IMAGEN" "$BACKEND_DIR"
docker run --rm --entrypoint sh "$IMAGEN" -c 'test ! -e /app/.env' \
  || fallo "La imagen contiene /app/.env: revisa .dockerignore antes de publicar."

aws ecr get-login-password | docker login --username AWS --password-stdin "$REGISTRO" >/dev/null
info "Subiendo a ECR ..."
docker push "$IMAGEN" >/dev/null

info "Esperando el escaneo de vulnerabilidades ..."
aws ecr wait image-scan-complete --repository-name "$REPO_ECR" --image-id "imageTag=$ETIQUETA" \
  || aviso "El escaneo aún no termina."
echo "Hallazgos por severidad: $(aws ecr describe-image-scan-findings --repository-name "$REPO_ECR" \
  --image-id "imageTag=$ETIQUETA" --query 'imageScanFindings.findingSeverityCounts' --output json 2>/dev/null | tr -d ' \n')"
info "Imagen publicada: $IMAGEN"
