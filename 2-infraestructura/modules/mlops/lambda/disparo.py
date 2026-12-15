"""Disparo del reentrenamiento mensual (EventBridge Scheduler → esta función).

Decide si hay un corpus nuevo que justifique entrenar (aws-ner/03_MLOPS_Y_VERSIONADO.md §5, paso 0):
  - busca el manifiesto más reciente en s3://<bucket>/manifiestos/corpus-v<MAYOR>.<MENOR>.json;
  - lo compara con el campeón (último modelo aprobado del registro);
  - si no hay nada nuevo, o hay menos de MIN_DOCUMENTOS_NUEVOS documentos nuevos y la convención
    no cambió, termina sin lanzar nada (sin coste);
  - si sí, lanza el pipeline con la versión del corpus y el umbral de F1 del campeón.

Con {"simular": true} sólo informa de lo que haría. Sólo lee manifiestos (identificadores,
hashes y conteos), nunca texto clínico, y sólo registra conteos y versiones.
"""
import json
import os
import re

import boto3

s3 = boto3.client("s3")
sagemaker = boto3.client("sagemaker")

BUCKET = os.environ["BUCKET"]
PIPELINE = os.environ["PIPELINE"]
GRUPO = os.environ["GRUPO_MODELOS"]
MIN_NUEVOS = int(os.environ.get("MIN_DOCUMENTOS_NUEVOS", "50"))
MARGEN_F1 = float(os.environ.get("MARGEN_F1", "0.005"))

MANIFIESTO = re.compile(r"^manifiestos/corpus-v(\d+)\.(\d+)\.json$")


def ultimo_manifiesto():
    versiones = []
    for pagina in s3.get_paginator("list_objects_v2").paginate(Bucket=BUCKET, Prefix="manifiestos/"):
        for objeto in pagina.get("Contents", []):
            m = MANIFIESTO.match(objeto["Key"])
            if m:
                versiones.append(((int(m[1]), int(m[2])), objeto["Key"]))
    return max(versiones)[1] if versiones else None


def leer_json_s3(uri):
    bucket, _, clave = uri.removeprefix("s3://").partition("/")
    return json.loads(s3.get_object(Bucket=bucket, Key=clave)["Body"].read())


def campeon():
    """Último modelo aprobado: su metadato de linaje y, si las tiene, sus métricas."""
    resumen = sagemaker.list_model_packages(
        ModelPackageGroupName=GRUPO, ModelApprovalStatus="Approved",
        SortBy="CreationTime", SortOrder="Descending", MaxResults=1,
    )["ModelPackageSummaryList"]
    if not resumen:
        return None
    paquete = sagemaker.describe_model_package(ModelPackageName=resumen[0]["ModelPackageArn"])
    datos = dict(paquete.get("CustomerMetadataProperties", {}))
    datos["arn"] = paquete["ModelPackageArn"]
    uri = paquete.get("ModelMetrics", {}).get("ModelQuality", {}).get("Statistics", {}).get("S3Uri")
    if uri:
        datos["f1_test_frozen"] = leer_json_s3(uri).get("f1_test_frozen")
    return datos


def handler(event, context):
    event = event or {}
    simular = bool(event.get("simular"))

    def fin(accion, motivo, **extra):
        respuesta = {"accion": accion, "motivo": motivo, "simulacion": simular, **extra}
        print(json.dumps(respuesta, ensure_ascii=False))
        return respuesta

    actual = campeon()
    resumen_campeon = None
    if actual:
        resumen_campeon = {k: actual.get(k) for k in ("corpus_version", "num_documentos", "f1_test_frozen", "arn")}

    clave = ultimo_manifiesto()
    if not clave:
        return fin("ninguna", f"No hay manifiestos en s3://{BUCKET}/manifiestos/: no hay corpus nuevo, no se entrena.",
                   campeon=resumen_campeon)

    manifiesto = json.loads(s3.get_object(Bucket=BUCKET, Key=clave)["Body"].read())
    version = manifiesto["version"]
    convencion = manifiesto.get("convention_version", "")
    documentos = len(manifiesto.get("documents", []))

    if actual and actual.get("corpus_version") == version:
        return fin("ninguna", f"El campeón ya se entrenó con {version}.", campeon=resumen_campeon)

    previos = int(actual.get("num_documentos") or 0) if actual else 0
    nuevos = documentos - previos
    cambio_convencion = bool(actual and actual.get("convention_version")
                             and actual.get("convention_version") != convencion)
    if nuevos < MIN_NUEVOS and not cambio_convencion:
        return fin("ninguna", f"{version} trae {nuevos} documentos nuevos (mínimo {MIN_NUEVOS}).",
                   campeon=resumen_campeon)

    f1 = actual.get("f1_test_frozen") if actual else None
    umbral = max(float(f1) - MARGEN_F1, 0.0) if isinstance(f1, (int, float)) else 0.0
    parametros = [
        {"Name": "VersionCorpus", "Value": version},
        {"Name": "VersionConvencion", "Value": convencion},
        {"Name": "NumDocumentos", "Value": str(documentos)},
        {"Name": "UmbralF1", "Value": str(umbral)},
    ]
    motivo = (f"{version}: {nuevos} documentos nuevos"
              + (", cambio de convención" if cambio_convencion else "")
              + f". Umbral de F1 frente al campeón: {umbral:.3f}.")
    if simular:
        return fin("entrenaria", motivo, parametros=parametros, campeon=resumen_campeon)

    ejecucion = sagemaker.start_pipeline_execution(
        PipelineName=PIPELINE,
        PipelineExecutionDisplayName=re.sub(r"[^a-zA-Z0-9-]", "-", version),
        PipelineParameters=parametros,
    )
    return fin("entrenar", motivo, ejecucion=ejecucion["PipelineExecutionArn"], campeon=resumen_campeon)
