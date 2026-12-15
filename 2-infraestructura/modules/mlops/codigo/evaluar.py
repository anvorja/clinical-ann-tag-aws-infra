"""Paso 4 del pipeline: evaluar una sola vez con el mejor epoch (03_MLOPS_Y_VERSIONADO.md §5).

ESQUELETO: el contrato está fijado (lo lee el paso Comparar); falla a propósito.

Entradas:
  /opt/ml/processing/input/modelo/   model.tar.gz del paso Entrenar
  /opt/ml/processing/input/datos/    test-frozen-v1.bio, test-current.bio, label2id.json
Salida: /opt/ml/processing/output/metricas.json
  {
    "f1_test_frozen": 0.0,          # F1 global (seqeval, micro) en test-frozen-v1
    "f1_test_current": 0.0,         # F1 global en el test acumulado
    "f1_por_etiqueta": {...},       # en test-frozen-v1
    "f1_por_cancer": {...},         # en test-current
    "criterios_ok": 0 | 1           # 1 si ninguna etiqueta crítica (BIOMARKER, CANCER_CONCEPT) cae
  }                                 #   más de 2 puntos frente al campeón y el cáncer nuevo
                                    #   alcanza el mínimo acordado
El paso Comparar exige f1_test_frozen >= F1 del campeón − 0,005 y criterios_ok == 1.
"""
import argparse
import sys

parser = argparse.ArgumentParser()
parser.add_argument("--version-corpus", required=True)
args = parser.parse_args()
sys.exit(f"evaluar.py: paso preparado sin implementar ({args.version_corpus}). Ver el docstring.")
