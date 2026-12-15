#!/usr/bin/env bash
# Enciende la API (api_min_count = 1) y espera a que /health responda a través de CloudFront.
# Requiere la infraestructura creada, la imagen en ECR y el token de Hugging Face cargado.
#
# Uso: scripts/encender.sh
source "$(dirname "$0")/comun.sh"

comprobar_sesion
tf_init
infra_existe || fallo "No hay infraestructura creada: usa scripts/levantar-todo.sh."
ETIQUETA="$(etiqueta_imagen)"
imagen_en_ecr "$ETIQUETA" || fallo "La imagen $ETIQUETA no está en ECR: ejecuta scripts/publicar-imagen.sh."
secreto_hf_cargado || fallo "Falta el token de Hugging Face: ejecuta scripts/cargar-token-hf.sh."

info "Encendiendo la API (imagen $ETIQUETA) ..."
tf apply -input=false "${APROBAR[@]}" -var api_min_count=1
esperar_api
echo "Recuerda apagarla al terminar: scripts/apagar.sh (con la API encendida son ~3 USD/día)."
