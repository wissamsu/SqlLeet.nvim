#!/usr/bin/env python3
import json
import re
import sqlite3
import sys


def translate(sql):
    if not sql:
        return sql
    sql = re.sub(r"::[a-zA-Z_][\w ]*?(\[\])?(?=[\s,)\];]|$)", "", sql)

    def _trunc(m):
        unit, x = m.group(1).lower(), m.group(2).strip()
        return {
            "month": f"date({x},'start of month')",
            "year": f"date({x},'start of year')",
            "day": f"date({x})",
            "hour": f"strftime('%Y-%m-%d %H:00:00',{x})",
            "week": f"date({x},'-'||((strftime('%w',{x})+6)%7)||' days')",
        }[unit]

    sql = re.sub(r"DATE_TRUNC\(\s*'(month|year|day|hour|week)'\s*,\s*([^)]+)\)", _trunc, sql, flags=re.I)

    def _iv2(m):
        n = m.group(3) or m.group(5)
        u = (m.group(4) or m.group(6)).lower().rstrip("s")
        return f"date({m.group(1)},'{m.group(2)}{n} {u}s')"

    sql = re.sub(
        r"(CURRENT_DATE|[A-Za-z_][\w.]*(?:\([^)]*\))?)\s*([+-])\s*INTERVAL\s*(?:'(\d+)\s*([A-Za-z]+)'|(\d+)\s*([A-Za-z]+))",
        _iv2, sql, flags=re.I)

    def _extract(m):
        fmt = {"YEAR": "%Y", "MONTH": "%m", "DAY": "%d", "HOUR": "%H",
               "MINUTE": "%M", "SECOND": "%S"}[m.group(1).upper()]
        return f"CAST(strftime('{fmt}', {m.group(2).strip()}) AS INTEGER)"

    sql = re.sub(r"EXTRACT\(\s*(YEAR|MONTH|DAY|HOUR|MINUTE|SECOND)\s+FROM\s+([^)]+)\)", _extract, sql, flags=re.I)
    sql = re.sub(r"\bILIKE\b", "LIKE", sql, flags=re.I)
    sql = re.sub(r"\bSTRING_AGG\s*\(", "GROUP_CONCAT(", sql, flags=re.I)
    return sql


def _num(v):
    if isinstance(v, bool):
        return None
    if isinstance(v, (int, float)):
        return float(v)
    try:
        return float(str(v).strip())
    except (TypeError, ValueError):
        return None


def eq_val(a, b):
    if a is None or b is None:
        return a is None and b is None
    na, nb = _num(a), _num(b)
    if na is not None and nb is not None:
        return abs(na - nb) <= 1e-6 * max(1.0, abs(nb))
    if isinstance(a, str) and isinstance(b, str):
        a, b = a.strip(), b.strip()
        if a == b:
            return True
        if b.endswith(" 00:00:00") and a == b[:-9]:
            return True
        if a.endswith(" 00:00:00") and a[:-9] == b:
            return True
    return str(a) == str(b)


def compare(cols, rows, exp, ordered):
    if [c.lower() for c in cols] != [c.lower() for c in exp["columns"]]:
        return f"columns differ:\n  expected: {exp['columns']}\n  got:      {cols}"
    erows = exp["rows"]
    if len(rows) != len(erows):
        return f"row count differs: expected {len(erows)}, got {len(rows)}"
    if ordered:
        for i, (r, e) in enumerate(zip(rows, erows)):
            if len(r) != len(e) or any(not eq_val(x, y) for x, y in zip(r, e)):
                return f"first differing row #{i + 1}:\n  expected: {e}\n  got:      {list(r)}"
    else:
        used = [False] * len(erows)
        for r in rows:
            for idx, e in enumerate(erows):
                if not used[idx] and len(r) == len(e) and all(eq_val(x, y) for x, y in zip(r, e)):
                    used[idx] = True
                    break
            else:
                return f"unexpected row: {list(r)}\n  expected rows: {erows}"
    return None


def compare_cells(cols, rows, exp, ordered):
    expected_cols = exp["columns"]
    expected_rows = exp["rows"] or []
    if [c.lower() for c in cols] != [c.lower() for c in expected_cols]:
        return {
            "columns_match": False,
            "expected_columns": expected_cols,
            "expected_count": len(expected_rows),
            "matched": 0,
            "row_ok": [False] * len(rows),
            "cell_ok": [[False] * len(r) for r in rows],
        }
    row_ok = [False] * len(rows)
    cell_ok = [[False] * len(r) for r in rows]
    if ordered:
        for i, (r, e) in enumerate(zip(rows, expected_rows)):
            if len(r) == len(e):
                cell_ok[i] = [eq_val(x, y) for x, y in zip(r, e)]
                row_ok[i] = all(cell_ok[i])
    else:
        used = [False] * len(expected_rows)
        for i, r in enumerate(rows):
            for idx, e in enumerate(expected_rows):
                if not used[idx] and len(r) == len(e) and all(eq_val(x, y) for x, y in zip(r, e)):
                    used[idx] = True
                    row_ok[i] = True
                    cell_ok[i] = [True] * len(r)
                    break
            else:
                best, best_score = None, -1
                for idx, e in enumerate(expected_rows):
                    if used[idx] or len(e) != len(r):
                        continue
                    score = sum(1 for x, y in zip(r, e) if eq_val(x, y))
                    if score > best_score:
                        best, best_score = idx, score
                if best is not None:
                    cell_ok[i] = [eq_val(x, y) for x, y in zip(r, expected_rows[best])]
    return {
        "columns_match": True,
        "expected_columns": expected_cols,
        "expected_count": len(expected_rows),
        "ordered": ordered,
        "matched": sum(1 for ok in row_ok if ok),
        "row_ok": row_ok,
        "cell_ok": cell_ok,
    }


def preview_tables(schema_sql, seed_sql, limit=10):
    con = sqlite3.connect(":memory:")
    try:
        con.executescript(translate(schema_sql) + ";\n" + translate(seed_sql))
        names = [r[0] for r in con.execute(
            "SELECT name FROM sqlite_master WHERE type='table' "
            "AND name NOT LIKE 'sqlite_%' ORDER BY name")]
        out = []
        for name in names:
            cur = con.execute(f'SELECT * FROM "{name}" LIMIT {limit + 1}')
            cols = [d[0] for d in cur.description] if cur.description else []
            rows = [list(r) for r in cur.fetchall()]
            out.append({"name": name, "columns": cols, "rows": rows[:limit],
                        "truncated": len(rows) > limit})
        return out
    finally:
        con.close()


def run_query(schema_sql, seed_sql, user_sql):
    con = sqlite3.connect(":memory:")
    try:
        con.executescript(translate(schema_sql) + ";\n" + translate(seed_sql))
        cur = con.execute(user_sql.strip().rstrip(";"))
        cols = [d[0] for d in cur.description] if cur.description else []
        rows = cur.fetchall()
        return cols, [list(r) for r in rows]
    finally:
        con.close()


def main():
    mode = sys.argv[1]
    try:
        req = json.load(sys.stdin)
    except Exception as e:
        print(json.dumps({"error": f"bad request envelope: {e}"}))
        return
    user_sql = req.get("sql", "")
    try:
        if mode == "preview":
            tables = preview_tables(req["schemaSQL"], req["seedSQL"])
            print(json.dumps({"tables": tables}))
            return
        if not user_sql.strip():
            print(json.dumps({"error": "empty query"}))
            return
        if mode == "run":
            cols, rows = run_query(req["schemaSQL"], req["seedSQL"], user_sql)
            out = {"columns": cols, "rows": rows, "truncated": len(rows) > 200}
            exp = req.get("expected")
            if exp:
                out["compare"] = compare_cells(cols, rows, exp, req.get("ordered", False))
            print(json.dumps(out))
        elif mode == "check":
            problem = req["problem"]
            expected = problem["expected"]
            total = len(expected)
            cases, passed = [], 0
            for i, (case, exp) in enumerate(zip(problem["cases"], expected)):
                entry = {"case": i + 1, "ok": False}
                try:
                    cols, rows = run_query(problem["schemaSQL"], case, user_sql)
                except sqlite3.Error as e:
                    entry["detail"] = f"SQL error: {e}"
                    cases.append(entry)
                    continue
                mismatch = compare(cols, rows, exp, problem.get("ordered", False))
                if mismatch:
                    entry["detail"] = mismatch
                else:
                    entry["ok"] = True
                    passed += 1
                cases.append(entry)
            print(json.dumps({"ok": passed == total, "passed": passed,
                              "total": total, "cases": cases}))
        else:
            print(json.dumps({"error": f"unknown mode {mode!r}"}))
    except sqlite3.Error as e:
        print(json.dumps({"error": str(e)}))
    except Exception as e:
        print(json.dumps({"error": f"{type(e).__name__}: {e}"}))


if __name__ == "__main__":
    main()
