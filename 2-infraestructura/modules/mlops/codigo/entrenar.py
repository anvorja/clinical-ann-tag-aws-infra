"""Paso 3 del pipeline: ajuste fino desde el modelo base en GPU Spot (03_MLOPS_Y_VERSIONADO.md §5).

ESQUELETO: el contrato está fijado; el entrenamiento se porta desde el cuaderno de Colab
(Trainer de Hugging Face, misma semilla y mismos hiperparámetros). Falla a propósito.

Siempre desde el modelo base (no desde el último modelo): el resultado no depende del orden en
que llegaron los corpus y no olvida los cánceres anteriores.

Entradas (canales de SageMaker Training):
  /opt/ml/input/data/datos/        train.bio, valid.bio, label2id.json   (salida de Preparar)
  /opt/ml/input/data/modelo_base/  pesos y tokenizador del modelo base
  /opt/ml/input/config/hyperparameters.json   modelo_base, semilla, version_corpus
  /opt/ml/checkpoints/             checkpoints (se sincronizan con S3: sobrevive a la pérdida de Spot)
Salida:
  /opt/ml/model/                   mejor epoch según valid (early stopping); test no se toca aquí
"""
import sys

sys.exit("entrenar.py: paso preparado sin implementar. Ver el docstring.")
