"""Runs the Phase 3 SQL files against the warehouse and prints a verification summary.
Usage (from the repo root, venv active; connection settings come from config.py):
    python phase3/run_phase3.py            # create the 8 reporting views + check KPIs
    python phase3/run_phase3.py --all      # also execute 01_Analytical_Queries.sql and 02_OLAP_Queries.sql (error check only)
"""
import os, sys, time, psycopg2

HERE = os.path.dirname(os.path.abspath(__file__))
SQL_DIR = os.path.join(HERE, "sql") if os.path.isdir(os.path.join(HERE, "sql")) else HERE
# use the same connection settings as the Phase 2 pipeline (config.py in the repo root)
sys.path.insert(0, os.path.dirname(HERE))
from config import DB

def run(conn, name):
    path = os.path.join(SQL_DIR, name)
    t = time.time()
    with conn.cursor() as cur:
        cur.execute(open(path, encoding="utf-8").read())
    conn.commit()
    print(f"  OK  {name}  ({time.time() - t:.1f}s)")

def main():
    conn = psycopg2.connect(**DB)
    print("Creating views")
    run(conn, "03_Reporting_Views.sql")
    run(conn, "04_Dashboard_Extra_Views.sql")
    if "--all" in sys.argv:
        print("Executing analytical and OLAP queries (checking for errors)")
        run(conn, "01_Analytical_Queries.sql")
        run(conn, "02_OLAP_Queries.sql")
    cur = conn.cursor()
    print("\nView row counts")
    cur.execute("""SELECT table_name FROM information_schema.views WHERE table_schema='project_reporting' AND table_name LIKE 'vw\\_%' ORDER BY 1""")
    for (v,) in cur.fetchall():
        cur.execute(f"SELECT count(*) FROM project_reporting.{v}"); print(f"  {v:34s}{cur.fetchone()[0]:>8,}")
    cur.execute("SELECT SUM(revenue), SUM(orders_placed) FROM project_reporting.vw_regional_sales")
    rev, orders = cur.fetchone()
    print(f"\nCheck values (guide expects revenue 23,984,803.75 and orders placed 48,857)\n  revenue = {rev:,.2f}\n  orders placed = {orders:,}")
    conn.close()

if __name__ == "__main__":
    main()