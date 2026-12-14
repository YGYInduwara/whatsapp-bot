#!/usr/bin/env bash
# Generates k8s/secrets.env with random values. Refuses to overwrite.
set -euo pipefail
cd "$(dirname "$0")/.."
f=k8s/secrets.env
[ -e "$f" ] && { echo "$f already exists; not overwriting." >&2; exit 1; }
umask 077
{
  for k in POSTGRES_PASSWORD N8N_DB_PASSWORD BOT_DB_PASSWORD N8N_ENCRYPTION_KEY \
           WAHA_API_KEY WAHA_DASHBOARD_PASSWORD WEBHOOK_TOKEN; do
    echo "$k=$(openssl rand -hex 24)"
  done
} > "$f"
echo "Wrote $f. Back it up somewhere safe: losing N8N_ENCRYPTION_KEY makes stored n8n credentials unreadable."
