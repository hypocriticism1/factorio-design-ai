#!/usr/bin/env python3
"""Summarise mod test results (concatenated fda-modtest.txt files, '##### <run>' headers).

  python3 scripts/analyze_modtest.py reports/mod/v0.1-results.txt [--md out.md]

Rate = (output at the last sample - output at tick 7200) / elapsed minutes, i.e. after warm-up.
"""
import argparse
import re

PRODUCT_OF = {"electronic-circuit": "electronic-circuit", "automation-science-pack": "automation-science-pack",
              "logistic-science-pack": "logistic-science-pack"}
TARGET = {"electronic-circuit": 180, "automation-science-pack": 90, "logistic-science-pack": 45}


def parse(text):
    runs = []
    for block in text.split("##### ")[1:]:
        name, _, body = block.partition("\n")
        r = {"run": name.strip(), "samples": {}, "fields": {}}
        for line in body.splitlines():
            p = line.split("\t")
            if p[0] == "T":
                r["samples"][int(p[1])] = {k: tuple(map(int, v.split("/"))) for k, v in
                                           (x.split("=") for x in p[3:])}
            elif p[0] in ("MODE", "PLAN", "APPLY", "GHOST", "BUILT", "PLANFAIL", "LUAERR", "PLANTIME", "KIT"):
                r["fields"][p[0]] = " ".join(p[1:])
        m = re.search(r"product=(\S+)", r["fields"].get("MODE", ""))
        r["product"] = m.group(1) if m else "electronic-circuit"
        m = re.search(r"rate=(\d+)", r["fields"].get("PLAN", ""))
        r["target"] = int(m.group(1)) if m else TARGET.get(r["product"])
        runs.append(r)
    return runs


def rate(r):
    s = r["samples"]
    if 7200 not in s or len(s) < 2:
        return None
    last = max(s)
    item = r["product"]
    a, b = s[7200].get(item, (0, 0))[0], s[last].get(item, (0, 0))[0]
    return (b - a) / ((last - 7200) / 3600)


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("results")
    ap.add_argument("--md")
    a = ap.parse_args()
    runs = parse(open(a.results).read())
    rows = ["| run | product | /min | target | plan time | apply | notes |", "|---|---|---:|---:|---|---|---|"]
    for r in runs:
        f = r["fields"]
        rt = rate(r)
        pt = re.search(r"([\d.]+)ms", f.get("PLANTIME", ""))
        notes = f.get("PLANFAIL") or f.get("LUAERR") or f.get("GHOST", "")
        rows.append(f"| {r['run']} | {r['product']} | {'-' if rt is None else f'{rt:.1f}'} | "
                    f"{r['target']} | {float(pt.group(1)) / 1000:.2f} s | "
                    f"{f.get('APPLY', '-')} | {notes} |" if pt else
                    f"| {r['run']} | {r['product']} | {'-' if rt is None else f'{rt:.1f}'} | "
                    f"{r['target']} | - | {f.get('APPLY', '-')} | {notes} |")
    out = "\n".join(rows) + "\n"
    print(out)
    if a.md:
        open(a.md, "w").write(out)


if __name__ == "__main__":
    main()
