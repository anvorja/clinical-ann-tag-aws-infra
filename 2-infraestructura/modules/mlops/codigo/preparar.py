"""Paso 2 del pipeline: BRAT → BIO con el tokenizador del modelo base (03_MLOPS_Y_VERSIONADO.md §5).

ESQUELETO: el contrato de entradas y salidas está fijado; la conversión se porta desde el
cuaderno de entrenamiento cuando exista el primer corpus versionado. Hasta entonces el paso
falla a propósito para que el pipeline nunca entrene con datos sin preparar.

Entradas:
  /opt/ml/processing/input/manifiestos/<version>.json
  /opt/ml/processing/input/documentos/<doc_uid>/v<n>/...
  /opt/ml/processing/input/modelo_base/            (tokenizador; la capa ML no tiene Internet)
Salida:
  /opt/ml/processing/output/{train,valid,test-frozen-v1,test-current}.bio
  /opt/ml/processing/output/label2id.json          (orden inmutable: etiquetas nuevas al final)
"""
import argparse
import sys

parser = argparse.ArgumentParser()
parser.add_argument("--version-corpus", required=True)
args = parser.parse_args()
sys.exit(f"preparar.py: paso preparado sin implementar ({args.version_corpus}). Ver el docstring.")
