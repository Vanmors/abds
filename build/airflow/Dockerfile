FROM apache/airflow:3.1.0

RUN pip install --no-cache-dir "clickhouse-connect==0.8.8"

COPY --chmod=755 entrypoint.sh /entrypoint.sh

# The entrypoint needs root only to chown the bind mount, then it switches to the airflow user.
# Python finds the airflow package through HOME, so docker compose exec (root) needs it too.
USER root
ENV HOME=/home/airflow
ENTRYPOINT ["/entrypoint.sh"]
