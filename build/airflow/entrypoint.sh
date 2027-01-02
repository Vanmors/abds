#!/bin/bash
# Prepares Airflow and runs its three processes in one container.
set -euo pipefail

if [ "$(id -u)" = "0" ]; then
    # On Linux docker creates the ./volume bind mount owned by root, and the airflow user cannot write it.
    chown airflow:root /opt/airflow/logs
    exec setpriv --reuid=airflow --regid=0 --init-groups "$0" "$@"
fi

# SimpleAuthManager opens the passwords file for writing, so it gets a copy of the read-only mount.
cp /etc/airflow/passwords.json "$AIRFLOW__CORE__SIMPLE_AUTH_MANAGER_PASSWORDS_FILE"

# Fills ${CLICKHOUSE_*} in the connection template.
python -c 'import os, sys; sys.stdout.write(os.path.expandvars(sys.stdin.read()))' \
    < /etc/airflow/connections.json.tmpl > /tmp/connections.json

airflow db migrate
airflow connections import --overwrite /tmp/connections.json

airflow dag-processor &
airflow scheduler &
airflow api-server --host 0.0.0.0 --port "$AIRFLOW_PORT" &

# If any process dies, the container exits and docker restarts it, instead of staying half alive.
trap 'kill $(jobs -p) 2>/dev/null; wait; exit 0' TERM INT
wait -n || true
echo "one of the Airflow processes exited" >&2
exit 1
