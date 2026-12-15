#!/usr/bin/env bash
# Guarda el token de Hugging Face en Secrets Manager (clinical-ann-dev/huggingface-token) sin
# imprimirlo ni pasarlo por Terraform, la línea de comandos o el historial.
#
# Busca el token, en este orden:
#   1. variable de entorno HF_TOKEN o HUGGINGFACE_TOKEN
#   2. archivo de `hf auth login` / `huggingface-cli login` ($HF_HOME/token o ~/.cache/huggingface/token)
#   3. HUGGINGFACE_TOKEN en el .env del backend (../xlm-roberta-railway/.env)
#   4. lo pide por teclado (sin eco)
# Antes de guardarlo comprueba que da acceso al modelo NER (repositorio restringido).
#
# Uso: scripts/cargar-token-hf.sh [--si-falta] [--reiniciar] [--comprobar]
#   --si-falta   no hace nada si el secreto ya tiene un valor
#   --comprobar  sólo busca el token y comprueba el acceso al modelo; no guarda nada
#   --reiniciar  redespliega la API para que lea el token nuevo
source "$(dirname "$0")/comun.sh"

SI_FALTA=0 REINICIAR=0 COMPROBAR=0
for a in "$@"; do
  case "$a" in
    --si-falta) SI_FALTA=1 ;;
    --comprobar) COMPROBAR=1 ;;
    --reiniciar) REINICIAR=1 ;;
    *) fallo "Opción desconocida: $a" ;;
  esac
done
MODELO_HF="${MODELO_HF:-anvorja/panoncology-biomedical-ner-sp}"

comprobar_sesion
aws secretsmanager describe-secret --secret-id "$SECRETO_HF" >/dev/null 2>&1 \
  || fallo "El secreto $SECRETO_HF no existe: ejecuta antes terraform apply (o scripts/levantar-todo.sh)."
if [ "$SI_FALTA" = "1" ] && secreto_hf_cargado; then
  info "El token de Hugging Face ya está en Secrets Manager; no se toca."
  exit 0
fi

TMP="$(mktemp -d)"
trap 'find "$TMP" -type f -exec shred -u {} + 2>/dev/null; rm -rf "$TMP"' EXIT
TOKEN_F="$TMP/token"

desde_env_backend() {
  local f="$BACKEND_DIR/.env"
  [ -f "$f" ] || return 1
  sed -n 's/^[[:space:]]*HUGGINGFACE_TOKEN[[:space:]]*=[[:space:]]*//p' "$f" | tail -1 \
    | sed 's/[[:space:]]*#.*$//; s/^["'\'']//; s/["'\'']$//' | tr -d '\r\n' > "$TOKEN_F"
  [ -s "$TOKEN_F" ]
}

ORIGEN=""
if [ -n "${HF_TOKEN:-}${HUGGINGFACE_TOKEN:-}" ]; then
  printf '%s' "${HF_TOKEN:-$HUGGINGFACE_TOKEN}" > "$TOKEN_F"; ORIGEN="variable de entorno"
elif [ -s "${HF_HOME:-$HOME/.cache/huggingface}/token" ]; then
  tr -d '\r\n' < "${HF_HOME:-$HOME/.cache/huggingface}/token" > "$TOKEN_F"; ORIGEN="login de Hugging Face (~/.cache/huggingface/token)"
elif desde_env_backend; then
  ORIGEN=".env del backend"
else
  read -r -s -p "Token de Hugging Face (sólo lectura, no se muestra): " t; echo
  printf '%s' "$t" > "$TOKEN_F"; unset t; ORIGEN="teclado"
fi
[ -s "$TOKEN_F" ] || fallo "No se encontró ningún token."
grep -q '^hf_[A-Za-z0-9]\{20,\}$' "$TOKEN_F" || fallo "El token (de: $ORIGEN) no tiene el formato hf_..."
info "Token leído de: $ORIGEN"

# Comprobación contra Hugging Face (el token sólo viaja a Hugging Face, en una cabecera desde archivo).
printf 'Authorization: Bearer %s' "$(cat "$TOKEN_F")" > "$TMP/cabecera"
# Un archivo del repositorio restringido: sin acceso responde 401/403; con acceso, 200 o redirección.
codigo="$(curl -s -I -o /dev/null -w '%{http_code}' --max-time 20 -H @"$TMP/cabecera" \
  "https://huggingface.co/$MODELO_HF/resolve/main/config.json" || echo 000)"
case "$codigo" in
  200|302|307) info "El token tiene acceso a $MODELO_HF." ;;
  401|403) fallo "El token no tiene acceso a $MODELO_HF (HTTP $codigo). Revisa el token o el acceso al repositorio." ;;
  *) aviso "No se pudo comprobar el acceso al modelo (HTTP $codigo); se guarda igualmente." ;;
esac

[ "$COMPROBAR" = "1" ] && { info "Modo comprobación: no se guarda nada."; exit 0; }

aws secretsmanager put-secret-value --secret-id "$SECRETO_HF" --secret-string "file://$TOKEN_F" >/dev/null
info "Token guardado en Secrets Manager ($SECRETO_HF)."

if [ "$REINICIAR" = "1" ]; then
  aws ecs update-service --cluster "$CLUSTER" --service "$SERVICIO" --force-new-deployment >/dev/null
  info "API redesplegada para que lea el token nuevo."
fi
