#!/usr/bin/env bash
# Opens psql on botdata as botuser:  scripts/psql.sh   or   scripts/psql.sh -c "select ..."
# Apply a migration:                  scripts/psql.sh < db/migrations/002_x.sql
set -euo pipefail
tty=-t; [ -t 0 ] || tty=
kubectl -n wa-bot exec -i $tty postgres-0 -- psql -U botuser -d botdata "$@"
