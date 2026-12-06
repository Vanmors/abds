"""Puts SQL from configs/grafana/queries into rawSql of the ClickHouse panels of the provisioned dashboard.

The dashboard JSON is the source of the dashboard (layout, panel types, Prometheus panels), not a build output:
this script only replaces rawSql of the panels listed in PANEL_QUERIES. Do not delete the JSON.
"""
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
DASHBOARD = ROOT / "configs/grafana/dashboards/energosbyt.json"
QUERIES = ROOT / "configs/grafana/queries"

PANEL_QUERIES = {
    31: "consumption_by_month.sql",
    32: "collection_by_month.sql",
    33: "readings_by_shard.sql",
    34: "top_realty.sql",
    35: "collection_rate.sql",
    36: "stream_rows.sql",
}

if not DASHBOARD.exists():
    sys.exit(f"{DASHBOARD.relative_to(ROOT)} not found: it is the dashboard source, the script only updates its SQL. "
             f"Restore it from git: git checkout -- {DASHBOARD.relative_to(ROOT)}")

dashboard = json.loads(DASHBOARD.read_text())
for panel in dashboard["panels"]:
    if panel["id"] in PANEL_QUERIES:
        panel["targets"][0]["rawSql"] = (QUERIES / PANEL_QUERIES[panel["id"]]).read_text().strip()
DASHBOARD.write_text(json.dumps(dashboard, ensure_ascii=False, indent=2) + "\n")
