#!/usr/bin/env bash
# Apaga la API (0 tareas). Se conserva todo lo demás: Cognito y sus usuarios, imágenes, token, logs.
# Siguen cobrando el NAT, el ALB y el WAF (~2 USD/día); para no pagar nada: scripts/destruir-todo.sh.
#
# Uso: scripts/apagar.sh
source "$(dirname "$0")/comun.sh"

comprobar_sesion
tf_init
infra_existe || { info "No hay infraestructura creada; nada que apagar."; exit 0; }

info "Apagando la API ..."
tf apply -input=false "${APROBAR[@]}" -var api_min_count=0
# Bajar el mínimo del auto scaling no reduce las tareas que ya corren: se fija a 0 (Terraform
# ignora desired_count, así que no queda diferencia con el estado).
aws ecs update-service --cluster "$CLUSTER" --service "$SERVICIO" --desired-count 0 >/dev/null
aws ecs wait services-stable --cluster "$CLUSTER" --services "$SERVICIO"
info "API apagada (0 tareas). Para volver: scripts/encender.sh"
