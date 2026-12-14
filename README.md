# whatsapp-bot

Self-hosted WhatsApp bot on a 2-node kubeadm lab cluster: **WAHA** (WhatsApp gateway) → **n8n** (workflows) → **PostgreSQL** (n8n backend + bot data).

> Lab use only. WAHA automates WhatsApp Web, which is against WhatsApp's terms of service, and the number can be banned without warning. Use a spare number. Don't use this for clients or for health data.

## Architecture

```
WhatsApp ⇄ WAHA (GOWS engine) ──webhook + X-Webhook-Token──▶ n8n ──▶ Postgres
                 ▲                                            │        ├─ db n8n      (n8n internal)
                 └──────────── POST /api/sendText ◀───────────┘        └─ db botdata  (contacts, messages, bookings)
```

Everything runs in namespace `wa-bot` on `k8s-worker`. The master's control-plane taint stays in place.
Traffic inside the cluster uses Service DNS, so no public URL or ngrok is needed.

| Component | Memory request / limit | Storage | Access |
|---|---|---|---|
| postgres:17 (StatefulSet) | 256Mi / 512Mi | 5Gi | in-cluster only |
| WAHA (GOWS, no Chromium) | 192Mi / 512Mi | 1Gi sessions | NodePort 30300 |
| n8n | 300Mi / 768Mi | 2Gi | NodePort 30678 |

The worker has about 2.2 GiB free and no swap, so this fits, but with little room left over. **ArgoCD is not included for that reason**: it needs another ~1 GiB. Add it once the VMs have more RAM. It will also need Sealed Secrets, because `secrets.env` is never committed.

## Setup (run on k8s-master)

```bash
git clone <your-repo> && cd whatsapp-bot
scripts/gen-secrets.sh          # creates k8s/secrets.env (gitignored). Back it up.
scripts/bootstrap.sh            # local-path StorageClass + deploy + wait
scripts/waha-session.sh         # creates the session with the webhook, saves qr.png
```
Copy `qr.png` to your laptop (`scp`) or open the WAHA dashboard, then scan it with WhatsApp → Linked devices → Link a device.

### n8n (one-time, in the editor at http://192.168.126.128:30678)
1. Create the owner account.
2. Create two credentials:
   - **Header Auth** named `WAHA webhook token`: Name `X-Webhook-Token`, Value = `WEBHOOK_TOKEN` from `k8s/secrets.env`
   - **Postgres** named `botdata (Postgres)`: host `postgres.wa-bot.svc.cluster.local`, db `botdata`, user `botuser`, password = `BOT_DB_PASSWORD`, SSL disabled
3. Import `workflows/inbound-bot.json` and `workflows/booking-confirmations.json`. Open each node that shows a credential warning and select the credential.
4. Activate both workflows.

### Test
- Send `hi` to the bot's number from another phone. It should reply within a second or two.
- Booking confirmation:
  ```bash
  scripts/psql.sh -c "INSERT INTO bookings (customer_phone, service_name, booking_time)
                      VALUES ('9477XXXXXXX', 'Consultation', now() + interval '1 day');"
  scripts/psql.sh -c "SELECT id, confirmation_status, confirmation_sent_at FROM bookings;"
  ```

## Design choices (differences from the freeCodeCamp tutorial)

- **Authenticated webhook.** WAHA sends `X-Webhook-Token`, and n8n rejects requests without it.
- **Dedup in the database.** The primary key on the WAHA message id plus `ON CONFLICT DO NOTHING` means a redelivered event produces no second reply.
- **No group, channel or status replies.** The bot does not whitelist `@c.us`, because WhatsApp now also uses `@lid` sender ids.
- **Claim, then send** for bookings. A row moves `pending → sending` before the message goes out, so a crash can't cause a double send. A stuck row stays visible in `sending` and can be reset by hand:
  `UPDATE bookings SET confirmation_status='pending' WHERE confirmation_status='sending' AND ...;`
- **Rate limiting.** At most 5 bookings per minute, one send every 4 s. Inbound replies go out one at a time.
- **Parameterised SQL** everywhere. No `{{ }}` values are pasted into query text.
- **Secrets** come from a gitignored `secrets.env` through the kustomize `secretGenerator`. Changing a value rolls the pods automatically.

## Operations

```bash
kubectl -n wa-bot get pods,pvc
kubectl -n wa-bot logs deploy/waha -f
scripts/psql.sh                                           # interactive psql on botdata
kubectl -n wa-bot exec postgres-0 -- pg_dumpall -U postgres | gzip > backup-$(date +%F).sql.gz
```
- Schema changes go in `db/migrations/NNN_name.sql`, applied with `scripts/psql.sh < file`. `initdb/` only runs on an empty data directory.
- Session lost: rerun `scripts/waha-session.sh` and scan again.
- PV data lives on `k8s-worker` under `/opt/local-path-provisioner`. Deleting the PVC deletes it.
- Pin `devlikeapro/waha` and `n8nio/n8n` to specific version tags once everything works.

## Next steps
- Alert on `session.status` events (FAILED/STOPPED) from n8n to email or Telegram.
- Move Postgres to the CloudNativePG operator (backups, PITR) when RAM allows.
- ArgoCD + Sealed Secrets for real GitOps.
