"""Extracts every blueprint from blueprint strings (or books) found in text
files, one per line as name<TAB>string, for tests/bp_check.sh. Books are
flattened; blueprints without rails are dropped.
Usage: python3 -I tests/bp_extract.py <file>... > blueprints.tsv"""
import base64, html, json, re, sys, zlib


def decode(s):
    return json.loads(zlib.decompress(base64.b64decode(s[1:])))


def encode(obj):
    return "0" + base64.b64encode(zlib.compress(json.dumps(obj, separators=(",", ":")).encode(), 9)).decode()


def walk(o, path, out):
    if "blueprint_book" in o:
        b = o["blueprint_book"]
        for x in b.get("blueprints", []):
            walk(x, path + [str(b.get("label") or "book")], out)
    elif "blueprint" in o:
        b = o["blueprint"]
        if any("rail" in e["name"] and "signal" not in e["name"] for e in b.get("entities", [])):
            out.append(("/".join(path + [str(b.get("label") or "unnamed")]), encode({"blueprint": b})))


for f in sys.argv[1:]:
    text = re.sub(r"<br\s*/?>|\s", "", html.unescape(open(f, errors="replace").read()))
    for m in re.finditer(r"0e[A-Za-z0-9+/=]{200,}", text):
        try:
            d = decode(m.group(0))
        except Exception:
            continue
        out = []
        walk(d, [f.rsplit("/", 1)[-1].split(".")[0]], out)
        for name, s in out:
            print(name.replace("\t", " ") + "\t" + s)
