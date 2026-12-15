"""Paso 1 del pipeline: validar el corpus antes de gastar una GPU (03_MLOPS_Y_VERSIONADO.md §5).

Entradas (montadas por SageMaker Processing):
  /opt/ml/processing/input/manifiestos/<version>.json
  /opt/ml/processing/input/documentos/<doc_uid>/v<n>/<doc_uid>.txt|.ann
Salida:
  /opt/ml/processing/output/informe.json   (sólo conteos y identificadores, nunca texto clínico)

Falla (código 1) si:
  - un paciente aparece en dos splits (fuga de información);
  - un documento del test congelado (frozen_test) no está en test;
  - falta un archivo o su sha256 no coincide con el manifiesto;
  - una entidad del .ann tiene offsets fuera del .txt o su texto no coincide con el span;
  - una etiqueta no está en el conjunto de etiquetas del manifiesto.
"""
import argparse
import hashlib
import json
import sys
from collections import defaultdict
from pathlib import Path

ENTRADA = Path("/opt/ml/processing/input")
SALIDA = Path("/opt/ml/processing/output")
SPLITS = {"train", "valid", "test"}


def sha256(ruta):
    return hashlib.sha256(ruta.read_bytes()).hexdigest()


def etiquetas_permitidas(manifiesto):
    bio = manifiesto.get("label_set", {}).get("labels", [])
    return {e.split("-", 1)[1] for e in bio if e != "O" and "-" in e}


def validar_ann(txt, ann, permitidas, errores, doc_uid):
    for n, linea in enumerate(ann.splitlines(), 1):
        if not linea.startswith("T"):
            continue  # relaciones, atributos y notas: no tienen offsets propios
        try:
            _, tipo_y_spans, texto = linea.split("\t", 2)
            etiqueta, spans = tipo_y_spans.split(" ", 1)
        except ValueError:
            errores.append(f"{doc_uid}: línea {n} del .ann mal formada")
            continue
        if permitidas and etiqueta not in permitidas:
            errores.append(f"{doc_uid}: etiqueta {etiqueta} fuera del conjunto (línea {n})")
        fragmentos = []
        for span in spans.split(";"):
            inicio, fin = (int(x) for x in span.split())
            if not 0 <= inicio < fin <= len(txt):
                errores.append(f"{doc_uid}: offsets {inicio}-{fin} fuera del .txt (línea {n})")
                break
            fragmentos.append(txt[inicio:fin])
        else:
            if " ".join(fragmentos) != texto:
                errores.append(f"{doc_uid}: el texto de la entidad no coincide con su span (línea {n})")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--version-corpus", required=True)
    args = parser.parse_args()

    ruta = ENTRADA / "manifiestos" / f"{args.version_corpus}.json"
    if not ruta.exists():
        sys.exit(f"No existe el manifiesto {ruta.name}")
    manifiesto = json.loads(ruta.read_text(encoding="utf-8"))
    if manifiesto.get("version") != args.version_corpus:
        sys.exit(f"El manifiesto dice {manifiesto.get('version')} y se pidió {args.version_corpus}")

    permitidas = etiquetas_permitidas(manifiesto)
    errores = []
    splits_por_paciente = defaultdict(set)
    conteo = defaultdict(int)

    for doc in manifiesto.get("documents", []):
        uid, split = doc["doc_uid"], doc.get("split")
        if split not in SPLITS:
            errores.append(f"{uid}: split inválido {split!r}")
            continue
        splits_por_paciente[doc["patient_uid"]].add(split)
        conteo[f"{split}/{doc.get('cancer', '?')}"] += 1
        if doc.get("frozen_test") and split != "test":
            errores.append(f"{uid}: pertenece al test congelado {doc['frozen_test']} pero está en {split}")

        carpeta = ENTRADA / "documentos" / uid / f"v{doc.get('doc_version', 1)}"
        txt_ruta, ann_ruta = carpeta / f"{uid}.txt", carpeta / f"{uid}.ann"
        if not (txt_ruta.exists() and ann_ruta.exists()):
            errores.append(f"{uid}: falta el .txt o el .ann en {carpeta.relative_to(ENTRADA)}")
            continue
        if doc.get("txt_sha256") and sha256(txt_ruta) != doc["txt_sha256"]:
            errores.append(f"{uid}: el sha256 del .txt no coincide")
        if doc.get("ann_sha256") and sha256(ann_ruta) != doc["ann_sha256"]:
            errores.append(f"{uid}: el sha256 del .ann no coincide")
        validar_ann(txt_ruta.read_text(encoding="utf-8"), ann_ruta.read_text(encoding="utf-8"),
                    permitidas, errores, uid)

    fugas = sorted(p for p, s in splits_por_paciente.items() if len(s) > 1)
    errores += [f"paciente {p} en varios splits" for p in fugas]

    informe = {
        "version": args.version_corpus,
        "convention_version": manifiesto.get("convention_version"),
        "documentos": len(manifiesto.get("documents", [])),
        "pacientes": len(splits_por_paciente),
        "por_split_y_cancer": dict(sorted(conteo.items())),
        "errores": errores[:200],
        "total_errores": len(errores),
        "valido": not errores,
    }
    SALIDA.mkdir(parents=True, exist_ok=True)
    (SALIDA / "informe.json").write_text(json.dumps(informe, ensure_ascii=False, indent=2), encoding="utf-8")
    print(json.dumps({k: informe[k] for k in ("version", "documentos", "total_errores", "valido")}))
    sys.exit(0 if not errores else 1)


if __name__ == "__main__":
    main()
