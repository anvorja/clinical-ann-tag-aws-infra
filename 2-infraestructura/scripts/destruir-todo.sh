#!/usr/bin/env bash
# DESMONTAJE TOTAL de Clinical Ann Tag en AWS: borra todo lo que gestiona Terraform en envs/dev
# (red, ALB, ECS, CloudFront, WAF, Cognito CON SUS USUARIOS, secreto, logs, alarmas, presupuesto,
# imágenes de ECR, escenario de reentrenamiento con su bucket del corpus y modelos registrados)
# y los restos que quedan fuera de Terraform. No se puede deshacer.
# Para volver a tenerlo todo: scripts/levantar-todo.sh (recrea, reconstruye la imagen y vuelve a
# cargar el token; los usuarios de Cognito y el historial de logs no se recuperan).
#
# No toca: el panel en Netlify, las sesiones de la AWS CLI ni lo que no sea del proyecto.
# Al final pregunta si borrar también el bucket del estado de Terraform (cuesta céntimos al mes).
#
# Uso: scripts/destruir-todo.sh
source "$(dirname "$0")/comun.sh"

comprobar_sesion
BUCKET="clinical-ann-tfstate-$CUENTA"

echo "Vas a DESTRUIR todo Clinical Ann Tag (dev) en la cuenta $CUENTA, incluidos los usuarios de"
echo "Cognito, las imágenes de ECR y el historial de logs y auditoría."
read -r -p "Para continuar escribe exactamente  destruir clinical-ann $CUENTA  : " r
[ "$r" = "destruir clinical-ann $CUENTA" ] || { echo "Cancelado."; exit 1; }

if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
  tf_init
fi

if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1 && infra_existe; then
  # ECR no borra un repositorio con imágenes (force_delete = false, a propósito): se vacían antes.
  if aws ecr describe-repositories --repository-names "$REPO_ECR" >/dev/null 2>&1; then
    info "1/3 Borrando las imágenes de ECR ..."
    for _ in $(seq 1 50); do
      ids="$(aws ecr list-images --repository-name "$REPO_ECR" --max-items 100 --query 'imageIds' --output json)"
      [ "$(jq length <<<"$ids")" = "0" ] && break
      aws ecr batch-delete-image --repository-name "$REPO_ECR" --image-ids "$ids" >/dev/null
    done
  fi

  # SageMaker no borra un grupo de modelos con versiones registradas (el campeón se crea con la CLI).
  if mlops_existe; then
    info "1/3 Borrando los modelos registrados en $GRUPO_MODELOS ..."
    for arn in $(aws sagemaker list-model-packages --model-package-group-name "$GRUPO_MODELOS" \
                   --query 'ModelPackageSummaryList[].ModelPackageArn' --output text); do
      aws sagemaker delete-model-package --model-package-name "$arn" && echo "  $arn"
    done
  fi

  info "2/3 Destruyendo la infraestructura gestionada por Terraform ..."
  # CloudFront tarda en soltar las interfaces de red del VPC origin; mientras tanto la VPC no se puede
  # borrar. Si el destroy falla por eso, se espera y se reintenta.
  intento=1
  until tf destroy -input=false "${APROBAR[@]}" -var api_min_count=0; do
    [ "$intento" -ge 4 ] && fallo "El destroy sigue fallando; revisa el error y vuelve a ejecutar el script."
    aviso "El destroy no terminó (intento $intento). Suele ser la red del VPC origin de CloudFront; esperando 5 minutos ..."
    sleep 300
    for vpc in $(aws ec2 describe-vpcs --filters Name=tag:Project,Values=clinical-ann-tag \
                   --query 'Vpcs[].VpcId' --output text); do
      for sg in $(aws ec2 describe-security-groups --filters "Name=vpc-id,Values=$vpc" \
                    Name=group-name,Values=CloudFront-VPCOrigins-Service-SG --query 'SecurityGroups[].GroupId' --output text); do
        aws ec2 delete-security-group --group-id "$sg" 2>/dev/null && echo "  grupo de seguridad de CloudFront borrado: $sg" || true
      done
    done
    intento=$((intento + 1))
    APROBAR=(-auto-approve) # ya confirmado
  done
else
  info "1-2/3 No hay infraestructura en el estado de Terraform; se omite."
fi

info "3/3 Restos fuera de Terraform ..."
aws logs delete-log-group --log-group-name "/aws/ecs/containerinsights/$CLUSTER/performance" 2>/dev/null \
  && echo "  logs de Container Insights borrados" || true

if aws s3api head-bucket --bucket "$BUCKET" >/dev/null 2>&1; then
  read -r -p "¿Borrar también el bucket del estado de Terraform ($BUCKET, todas sus versiones)? [s/N] " b
  if [ "$b" = "s" ] || [ "$b" = "S" ]; then
    while :; do
      lote="$(aws s3api list-object-versions --bucket "$BUCKET" --max-items 500 --output json \
        --query '{Objects: [Versions[], DeleteMarkers[]][] | [].{Key:Key,VersionId:VersionId}}')"
      [ "$(jq '.Objects // [] | length' <<<"$lote")" = "0" ] && break
      aws s3api delete-objects --bucket "$BUCKET" --delete "$lote" >/dev/null
    done
    aws s3api delete-bucket --bucket "$BUCKET" && echo "  bucket $BUCKET borrado"
    # El estado local del bootstrap ya no describe nada real.
    rm -f "$BOOTSTRAP_DIR"/terraform.tfstate "$BOOTSTRAP_DIR"/terraform.tfstate.backup
  fi
fi

info "Desmontaje terminado. Revisa en Billing que no aparezcan cargos nuevos en las próximas horas."
echo "El panel de Netlify sigue publicado pero sin API hasta que ejecutes scripts/levantar-todo.sh."
