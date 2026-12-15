#!/usr/bin/env bash
# Pone en Netlify las variables del panel que cambian al recrear la infraestructura
# (VITE_API_URL = URL de CloudFront, VITE_COGNITO_CLIENT_ID; VITE_COGNITO_DOMAIN no cambia)
# y lanza un nuevo despliegue. Si ya coinciden, no hace nada.
#
# Necesita un token personal de Netlify (User settings → Applications → Personal access tokens),
# en la variable NETLIFY_AUTH_TOKEN o en ~/.config/clinical-ann/netlify-token (permisos 600).
# Sin token, sólo muestra los valores para ponerlos a mano.
#
# Uso: scripts/actualizar-netlify.sh            (sitio: NETLIFY_SITE, por defecto el del panel)
source "$(dirname "$0")/comun.sh"

SITIO="${NETLIFY_SITE:-clinical-ann-tag-analistas-ui.netlify.app}"
ARCHIVO_TOKEN="$HOME/.config/clinical-ann/netlify-token"
API="https://api.netlify.com/api/v1"

comprobar_sesion
tf_init
infra_existe || fallo "No hay infraestructura creada."
declare -A VARS=(
  [VITE_API_URL]="$(salida_tf api_url)"
  [VITE_COGNITO_DOMAIN]="$(salida_tf cognito_hosted_ui)"
  [VITE_COGNITO_CLIENT_ID]="$(salida_tf cognito_client_id)"
)

mostrar() {
  echo "Variables del panel en Netlify (Site configuration → Environment variables):"
  for k in VITE_API_URL VITE_COGNITO_DOMAIN VITE_COGNITO_CLIENT_ID; do printf '  %-24s %s\n' "$k" "${VARS[$k]}"; done
  echo "Después: Deploys → Trigger deploy → Deploy site."
}

TOKEN="${NETLIFY_AUTH_TOKEN:-}"
[ -z "$TOKEN" ] && [ -s "$ARCHIVO_TOKEN" ] && TOKEN="$(tr -d '\r\n' < "$ARCHIVO_TOKEN")"
if [ -z "$TOKEN" ]; then
  aviso "Sin token de Netlify: no se actualiza automáticamente."
  mostrar
  exit 0
fi

TMP="$(mktemp -d)"
trap 'find "$TMP" -type f -exec shred -u {} + 2>/dev/null; rm -rf "$TMP"' EXIT
printf 'Authorization: Bearer %s' "$TOKEN" > "$TMP/cabecera"; unset TOKEN
nl() { curl -sS --max-time 30 -H @"$TMP/cabecera" -H 'Content-Type: application/json' "$@"; }

if ! nl -f "$API/sites/$SITIO" -o "$TMP/sitio.json"; then
  aviso "Netlify rechazó la consulta del sitio $SITIO (¿token caducado?)."
  mostrar
  exit 1
fi
SITE_ID="$(jq -r .id "$TMP/sitio.json")"
CUENTA_NL="$(jq -r .account_slug "$TMP/sitio.json")"

CAMBIOS=0
for k in VITE_API_URL VITE_COGNITO_DOMAIN VITE_COGNITO_CLIENT_ID; do
  v="${VARS[$k]}"
  [ -n "$v" ] || fallo "Output de Terraform vacío para $k."
  actual=""
  if nl -f "$API/accounts/$CUENTA_NL/env/$k?site_id=$SITE_ID" -o "$TMP/var.json" 2>/dev/null; then
    actual="$(jq -r '[.values[] | select(.context=="all" or .context=="production")][0].value // ""' "$TMP/var.json")"
    if [ "$actual" = "$v" ]; then echo "  $k: sin cambios"; continue; fi
    # PUT reemplaza la variable entera (PATCH no admite el contexto "all": responde 422).
    # Se conservan sus scopes y se deja un único valor para todos los contextos.
    jq --arg v "$v" '{key, scopes, is_secret, values: [{context:"all", value:$v}]}' "$TMP/var.json" > "$TMP/cuerpo.json"
    nl -f -X PUT "$API/accounts/$CUENTA_NL/env/$k?site_id=$SITE_ID" --data @"$TMP/cuerpo.json" -o /dev/null
  else
    jq -n --arg k "$k" --arg v "$v" '[{key:$k, scopes:["builds"], values:[{context:"all", value:$v}]}]' > "$TMP/cuerpo.json"
    nl -f -X POST "$API/accounts/$CUENTA_NL/env?site_id=$SITE_ID" --data @"$TMP/cuerpo.json" -o /dev/null
  fi
  echo "  $k: actualizada"
  CAMBIOS=1
done

if [ "$CAMBIOS" = "1" ]; then
  nl -f -X POST "$API/sites/$SITE_ID/builds" -o /dev/null
  info "Variables actualizadas y despliegue lanzado en Netlify (tarda 1-2 minutos): https://$SITIO"
else
  info "Netlify ya tiene los valores actuales; no hace falta redesplegar."
fi
