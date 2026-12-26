import json, sys, urllib.request

SRC = "http://127.0.0.1:8090/openapi.json"
OUT = "openapi30.json"
KEEP = sys.argv[1:]  # optional path prefixes, e.g. /api/v1/features

spec = json.load(urllib.request.urlopen(SRC))
DROP = ("examples", "contentMediaType", "contentEncoding", "$schema", "prefixItems", "propertyNames")

def conv(n):
    if isinstance(n, list):
        return [conv(x) for x in n]
    if not isinstance(n, dict):
        return n
    n = {k: conv(v) for k, v in n.items()}
    for num, bound in (("exclusiveMinimum", "minimum"), ("exclusiveMaximum", "maximum")):
        v = n.get(num)
        if isinstance(v, (int, float)) and not isinstance(v, bool):
            n[bound] = n.pop(num)
            n[num] = True
    if isinstance(n.get("anyOf"), list):
        nulls = [x for x in n["anyOf"] if isinstance(x, dict) and x.get("type") == "null"]
        rest = [x for x in n["anyOf"] if not (isinstance(x, dict) and x.get("type") == "null")]
        if nulls:
            if len(rest) == 1:
                n.pop("anyOf")
                if "$ref" in rest[0]:
                    n["allOf"] = rest
                else:
                    n.update(rest[0])
            else:
                n["anyOf"] = rest
            n["nullable"] = True
    if "const" in n:
        n["enum"] = [n.pop("const")]
    if isinstance(n.get("type"), list):
        t = [x for x in n["type"] if x != "null"]
        n["nullable"] = len(t) != len(n["type"]) or n.get("nullable", False)
        n["type"] = t[0] if t else "string"
    for k in DROP:
        n.pop(k, None)
    if n.get("type") == "array" and "items" not in n:
        n["items"] = {}
    return n

spec = conv(spec)
spec["openapi"] = "3.0.3"
spec.pop("jsonSchemaDialect", None)

if KEEP:
    spec["paths"] = {p: v for p, v in spec["paths"].items() if any(p.startswith(k) for k in KEEP)}

EXCLUDE_SEG = {"polygons", "lines", "fire-perimeters", "attributes"}
spec["paths"] = {p: v for p, v in spec["paths"].items()
                 if not (EXCLUDE_SEG & set(p.split("/"))) and "shape" not in p.lower()}

seen = set()
for p, ops in spec["paths"].items():
    ops.pop("head", None)
    for m, op in ops.items():
        if isinstance(op, dict) and "operationId" in op:
            oid = op["operationId"]
            if oid in seen:
                op["operationId"] = f"{oid}_{m}"
            seen.add(op["operationId"])

json.dump(spec, open(OUT, "w"), indent=2)
print(len(spec["paths"]), "paths written to", OUT)
