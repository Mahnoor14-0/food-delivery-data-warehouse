"""Indexing experiments: EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) before/after CREATE INDEX.
Each query is run 7 times per state; median execution time is reported. JIT off, parallel off for stable plans."""
import json, os, sys, statistics, psycopg2

# use the same connection settings as the Phase 2 pipeline (config.py in the repo root)
_here = os.path.dirname(os.path.abspath(__file__))
for _p in (os.path.dirname(_here), os.path.dirname(os.path.dirname(_here))):
    if os.path.exists(os.path.join(_p, "config.py")): sys.path.insert(0, _p); break
from config import DB
RUNS = 7
EXPS = [
 dict(id="E1", title="Customer order history (point lookup on an unindexed FK)",
  table="fact_delivery", index="ix_exp_fd_customer",
  create="CREATE INDEX ix_exp_fd_customer ON project_dw.fact_delivery (customer_key)",
  sql="""SELECT order_id, order_placed_ts, order_total_amount, delivered_on_time_flag
FROM project_dw.fact_delivery WHERE customer_key = 5468 ORDER BY order_placed_ts"""),
 dict(id="E2", title="Restaurant revenue for one month (existing single-column index vs composite covering index)",
  table="fact_order_item", index="ix_exp_foi_rest_date_cov",
  create="CREATE INDEX ix_exp_foi_rest_date_cov ON project_dw.fact_order_item (restaurant_key, order_date_key) INCLUDE (net_item_amount, quantity)",
  sql="""SELECT SUM(net_item_amount) AS revenue, SUM(quantity) AS units
FROM project_dw.fact_order_item
WHERE restaurant_key = 564 AND order_date_key BETWEEN 20220301 AND 20220331"""),
 dict(id="E3", title="Cancelled / failed lines by restaurant (selective status filter, ~6.6% of rows)",
  table="fact_order_item", index="ix_exp_foi_status_cov",
  create="CREATE INDEX ix_exp_foi_status_cov ON project_dw.fact_order_item (order_status_key) INCLUDE (restaurant_key, net_item_amount)",
  sql="""SELECT restaurant_key, SUM(net_item_amount) AS lost_revenue, COUNT(*) AS lines
FROM project_dw.fact_order_item WHERE order_status_key IN (2,3,4,5)
GROUP BY restaurant_key ORDER BY lost_revenue DESC LIMIT 10"""),
 dict(id="E4", title="NEGATIVE CASE: same index, but filter matches ~93% of rows (Completed)",
  table="fact_order_item", index="ix_exp_foi_status_cov",
  create="CREATE INDEX ix_exp_foi_status_cov ON project_dw.fact_order_item (order_status_key) INCLUDE (restaurant_key, net_item_amount)",
  sql="""SELECT restaurant_key, SUM(net_item_amount) AS revenue, COUNT(*) AS lines
FROM project_dw.fact_order_item WHERE order_status_key = 1
GROUP BY restaurant_key ORDER BY revenue DESC LIMIT 10"""),
]

def nodes(p, acc):
    acc.append(p["Node Type"] + (f" on {p['Relation Name']}" if "Relation Name" in p else "") + (f" using {p['Index Name']}" if "Index Name" in p else ""))
    for c in p.get("Plans", []): nodes(c, acc)
    return acc

def explain(cur, sql, analyze=True):
    cur.execute(f"EXPLAIN ({'ANALYZE, ' if analyze else ''}BUFFERS, FORMAT JSON) {sql}")
    return cur.fetchone()[0][0]

def measure(cur, sql):
    times, last = [], None
    explain(cur, sql)  # warm cache
    for _ in range(RUNS):
        last = explain(cur, sql); times.append(last["Execution Time"])
    p = last["Plan"]; buf = p.get("Shared Hit Blocks", 0) + p.get("Shared Read Blocks", 0)
    txt = None
    cur.execute(f"EXPLAIN (ANALYZE, BUFFERS) {sql}"); txt = "\n".join(r[0] for r in cur.fetchall())
    return dict(median_ms=round(statistics.median(times), 3), min_ms=round(min(times), 3), max_ms=round(max(times), 3),
                total_cost=p["Total Cost"], planning_ms=round(last["Planning Time"], 3), buffers=buf,
                rows_out=p.get("Actual Rows"), plan_nodes=nodes(p, []), plan_text=txt)

def main():
    conn = psycopg2.connect(**DB); conn.autocommit = True; cur = conn.cursor()
    cur.execute("SET jit = off; SET max_parallel_workers_per_gather = 0; SET search_path = project_dw")
    out = []
    for e in EXPS:
        cur.execute(f"DROP INDEX IF EXISTS project_dw.{e['index']}")
        cur.execute(f"VACUUM ANALYZE project_dw.{e['table']}")
        before = measure(cur, e["sql"])
        cur.execute(e["create"]); cur.execute(f"ANALYZE project_dw.{e['table']}")
        cur.execute("SELECT pg_size_pretty(pg_relation_size(%s::regclass))", (f"project_dw.{e['index']}",)); size = cur.fetchone()[0]
        after = measure(cur, e["sql"])
        cur.execute(f"DROP INDEX project_dw.{e['index']}")  # leave warehouse as delivered
        out.append(dict(id=e["id"], title=e["title"], table=e["table"], create=e["create"], sql=e["sql"], index_size=size, before=before, after=after,
                        speedup=round(before["median_ms"]/after["median_ms"], 2), cost_ratio=round(before["total_cost"]/after["total_cost"], 2)))
        print(e["id"], before["median_ms"], "->", after["median_ms"], "ms | cost", before["total_cost"], "->", after["total_cost"], "|", after["plan_nodes"][:2])
    json.dump(out, open(os.path.join(os.path.dirname(__file__), "index_results.json"), "w"), indent=1)

if __name__ == "__main__": main()