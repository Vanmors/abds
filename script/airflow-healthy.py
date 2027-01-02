"""Reads the Airflow /api/v2/monitor/health response from stdin, exits with 0 if all required components are healthy."""
import json
import sys

COMPONENTS = ("metadatabase", "scheduler", "dag_processor")

try:
    health = json.load(sys.stdin)
except ValueError:
    sys.exit(1)

sys.exit(any((health.get(name) or {}).get("status") != "healthy" for name in COMPONENTS))
