#!/usr/bin/env python3
import json
import os
import re
import sqlite3
import sys
import urllib.request

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from run import compare, translate

BASE = "https://raw.githubusercontent.com/heroldben/sql-practice-ide/main/js/data/"
SLICES = [
    "problems-lc-1.js", "problems-lc-2.js", "problems-lc-3.js",
    "problems-lc-4.js", "problems-lc-5.js",
    "problems-dl-1.js", "problems-dl-2.js", "problems-dl-3.js", "problems-dl-4.js",
    "problems-ss-1.js", "problems-ss-2.js", "problems-ss-3.js",
    "problems-ss-easy-1.js", "problems-ss-easy-2.js",
    "problems-ss-premium-1.js", "problems-ss-premium-2.js",
]

ESC = {"n": "\n", "t": "\t", "r": "\r", "b": "\b", "f": "\f",
       '"': '"', "'": "'", "`": "`", "\\": "\\", "/": "/"}


def js_to_json(text):
    text = re.sub(r"^//.*$", "", text, flags=re.M)
    s = text[text.index("["): text.rindex("]") + 1]
    out, k, last_sig = [], 0, ""
    while k < len(s):
        c = s[k]
        if c in "`'\"":
            buf = []
            while k < len(s):
                q = s[k]
                k += 1
                while k < len(s) and s[k] != q:
                    if s[k] == "\\" and k + 1 < len(s):
                        buf.append(ESC.get(s[k + 1], s[k + 1]))
                        k += 2
                        continue
                    buf.append(s[k])
                    k += 1
                k += 1
                p = k
                while p < len(s) and s[p].isspace():
                    p += 1
                if p < len(s) and s[p] == "+":
                    p3 = p + 1
                    while p3 < len(s) and s[p3].isspace():
                        p3 += 1
                    if p3 < len(s) and s[p3] in "`'\"":
                        k = p3
                        continue
                break
            out.append(json.dumps("".join(buf)))
            last_sig = '"'
            continue
        if c.isalpha() or c == "_":
            m = re.match(r"[A-Za-z_]\w*", s[k:])
            word, k = m.group(0), k + len(m.group(0))
            p = k
            while p < len(s) and s[p] in " \t":
                p += 1
            out.append(json.dumps(word) if p < len(s) and s[p] == ":" and last_sig in "{," else word)
            last_sig = "w"
            continue
        out.append(c)
        if not c.isspace():
            last_sig = c
        k += 1
    s = "".join(out)
    s = re.sub(r",(\s*[}\]])", r"\1", s)
    return json.loads(s)


def fetch(name):
    req = urllib.request.Request(BASE + name, headers={"User-Agent": "sqlleet.nvim"})
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read().decode("utf-8")


def verify(problem, exp_cases):
    cases = [problem["seedSQL"]] + [t["seedSQL"] for t in problem.get("testCases", [])]
    if len(cases) != len(exp_cases):
        return False
    solution = translate(problem["solutionSQL"])
    for seed, exp in zip(cases, exp_cases):
        con = sqlite3.connect(":memory:")
        try:
            con.executescript(translate(problem["schemaSQL"]) + ";\n" + translate(seed))
            cur = con.execute(solution.strip().rstrip(";"))
            cols = [d[0] for d in cur.description] if cur.description else []
            rows = [list(r) for r in cur.fetchall()]
        except sqlite3.Error:
            return False
        finally:
            con.close()
        if compare(cols, rows, exp, problem.get("ordered", False)) is not None:
            return False
    problem["solutionSQL"] = solution
    problem["cases"] = cases
    problem["expected"] = exp_cases
    return True


def main():
    out_path = sys.argv[1]
    problems = []
    for name in SLICES:
        print(f"fetch {name}", file=sys.stderr)
        problems.extend(js_to_json(fetch(name)))
    print("fetch expected.json", file=sys.stderr)
    expected = json.loads(fetch("expected.json"))

    kept = []
    for p in problems:
        exp = expected.get(p["id"])
        if exp and verify(p, exp["cases"]):
            kept.append(p)
    print(f"verified {len(kept)}/{len(problems)} problems on SQLite", file=sys.stderr)

    catalog = {
        "provider": "github.com/heroldben/sql-practice-ide (MIT)",
        "upstream_total": len(problems),
        "problems": kept,
    }
    tmp = out_path + ".tmp"
    with open(tmp, "w") as f:
        json.dump(catalog, f)
    os.replace(tmp, out_path)
    print(json.dumps({"ok": True, "problems": len(kept), "upstream_total": len(problems), "path": out_path}))


if __name__ == "__main__":
    main()
