#!/bin/bash
# Runs once, on first start with an empty data directory.
set -eo pipefail

psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" \
  -v n8n_pw="$N8N_DB_PASSWORD" -v bot_pw="$BOT_DB_PASSWORD" <<'EOSQL'
CREATE ROLE n8n LOGIN PASSWORD :'n8n_pw';
CREATE DATABASE n8n OWNER n8n;
CREATE ROLE botuser LOGIN PASSWORD :'bot_pw';
CREATE DATABASE botdata OWNER botuser;
REVOKE CONNECT ON DATABASE n8n FROM PUBLIC;
REVOKE CONNECT ON DATABASE botdata FROM PUBLIC;
EOSQL

# .psql extension so the entrypoint doesn't run it against the default DB itself.
psql -v ON_ERROR_STOP=1 --username botuser --dbname botdata \
  -f /docker-entrypoint-initdb.d/botdata-schema.psql
