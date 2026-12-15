#!/usr/bin/env bash
# Crea un usuario del panel en Cognito y lo añade a un grupo (rol). Cognito le envía por correo una
# contraseña temporal; al entrar por primera vez el panel le pide cambiarla. Si el usuario ya existe,
# sólo se añade al grupo.
#
# Uso: scripts/crear-usuario.sh <correo> [admin|ingeniero_ml|analista]      (por defecto analista)
source "$(dirname "$0")/comun.sh"

CORREO="${1:?Uso: $0 <correo> [admin|ingeniero_ml|analista]}"
GRUPO="${2:-analista}"
case "$GRUPO" in admin|ingeniero_ml|analista) ;; *) fallo "Grupo desconocido: $GRUPO" ;; esac
[[ "$CORREO" =~ ^[^@[:space:]]+@[^@[:space:]]+\.[^@[:space:]]+$ ]] || fallo "Correo no válido: $CORREO"

comprobar_sesion
tf_init
POOL="$(salida_tf cognito_user_pool_id)"
[ -n "$POOL" ] || fallo "No hay User Pool de Cognito: crea antes la infraestructura."

if aws cognito-idp admin-get-user --user-pool-id "$POOL" --username "$CORREO" >/dev/null 2>&1; then
  info "El usuario ya existe; sólo se añade al grupo $GRUPO."
else
  aws cognito-idp admin-create-user --user-pool-id "$POOL" --username "$CORREO" \
    --user-attributes Name=email,Value="$CORREO" Name=email_verified,Value=true \
    --desired-delivery-mediums EMAIL >/dev/null
  info "Usuario creado: Cognito envía la contraseña temporal a $CORREO."
fi
aws cognito-idp admin-add-user-to-group --user-pool-id "$POOL" --username "$CORREO" --group-name "$GRUPO"
info "$CORREO está en el grupo $GRUPO."
