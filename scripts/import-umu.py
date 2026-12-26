import argparse
import csv
import hashlib
import json
from pathlib import Path
import re


def candidates(source, recipes):
    with source.open(encoding="utf-8-sig", newline="") as stream:
        for row in csv.DictReader(stream):
            store = row["STORE"].strip().lower()
            code = row["CODENAME"].strip().lower()
            umu = row["UMU_ID"].strip().lower()
            if store not in {"gog", "egs", "steam", "humble", "ubisoft", "amazon", "itchio"}:
                continue
            if not re.fullmatch(r"[a-z0-9_-][a-z0-9_.-]{0,127}", code) or code == "none":
                continue
            if not re.fullmatch(r"umu-[1-9][0-9]*", umu):
                continue
            product = store + "." + code
            steam = "steam." + umu[4:]
            related = sorted({product, steam} & recipes)
            draft = None
            if product not in recipes and store in {"steam", "gog"} and code.isdigit():
                draft = dict(schema=2, id=product, title=row["TITLE"].strip(), installer=store,
                             dx_version=None, renderer=None, min_macos=None, compatibility=None)
            yield dict(product=product, steam=steam, umu=umu, title=row["TITLE"].strip(),
                       matchingRecipes=related, review="pending", platform="macOS", proposedRecipe=draft)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("csv", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--linked", action="store_true")
    args = parser.parse_args()
    root = Path(__file__).resolve().parents[1] / "MacBottleKit/Sources/MacBottleKit/Recipes"
    ids = {json.loads(p.read_bytes())["id"] for p in root.glob("*/*.json")}
    records = list(candidates(args.csv, ids))
    links = {}
    for item in records:
        links.setdefault(item["product"], set()).add(item["umu"])
    result = dict(sourceSha256=hashlib.sha256(args.csv.read_bytes()).hexdigest())
    if args.linked:
        products = {}
        for item in records:
            if item["matchingRecipes"] and len(links[item["product"]]) == 1:
                products[item["product"]] = item["umu"]
                products[item["steam"]] = item["umu"]
        result["products"] = products
    else:
        result["candidates"] = [dict(item, ambiguous=len(links[item["product"]]) > 1) for item in records]
    with args.output.open("x", encoding="utf-8") as stream:
        json.dump(result, stream, ensure_ascii=False, indent=2, sort_keys=True)
        stream.write("\n")


if __name__ == "__main__":
    main()
