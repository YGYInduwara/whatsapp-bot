# whatsapp-bot

A self-hosted WhatsApp bot running on a 2-node kubeadm lab cluster:
**WAHA** (WhatsApp HTTP gateway) → **n8n** (workflow engine) → **PostgreSQL** (n8n backend + bot data).
Deployed with Kustomize. Secrets stay out of git.

> ⚠️ **Lab use only.** WAHA automates WhatsApp Web, which is against WhatsApp's Terms of Service. The linked number can be banned without warning. Use a spare number. Do not use this for client work or for health/personal data. For production, use the official WhatsApp Business Cloud API.

---

## Architecture

```
                 ┌──────────────────────────── namespace: wa-bot (k8s-worker) ───────────────────────────┐
WhatsApp  ⇄  WAHA (GOWS engine) ──webhook + X-Webhook-Token──▶ n8n ──▶ PostgreSQL 17
              ▲      :3000 / NodePort 30300                     │  :5678 / NodePort 30678     ├─ db n8n      (n8n internal)
              └──────────────── POST /api/sendText ◀────────────┘                             └─ db botdata  (contacts, messages, bookings)
                 └─────────────────────────────────────────────────────────────────────────────────────────┘
```

- All traffic inside the cluster uses Service DNS, so no public URL, ngrok or ingress is needed.
- WAHA opens the outbound connection to WhatsApp itself.
- The control-plane taint on the master stays in place, and every workload runs on `k8s-worker`.

## Environment

| Item | Value |
|---|---|
| Cluster | kubeadm v1.37, 1 control-plane + 1 worker, containerd, Flannel |
| Nodes | Ubuntu 26.04 VMs (VMware Workstation), 2 vCPU / 3.3 GiB RAM each |
| Worker disk | **40 GB** (20 GB was not enough, see Troubleshooting) |
| Storage | `local-path-provisioner` as the default StorageClass |

| Component | Image | Memory req / limit | Storage | Access |
|---|---|---|---|---|
| PostgreSQL | `postgres:17` (StatefulSet) | 256Mi / 512Mi | 5Gi | in-cluster only |
| WAHA | `devlikeapro/waha` (GOWS engine) | 192Mi / **1Gi** | 1Gi (sessions) | NodePort 30300 |
| n8n | `n8nio/n8n` | 300Mi / 768Mi | 2Gi | NodePort 30678 |

## Repository layout

```
whatsapp-bot/
├── k8s/
│   ├── kustomization.yaml        # namespace, resources, secretGenerator, initdb configMap
│   ├── secrets.env.example       # template; real secrets.env is gitignored
│   ├── postgres/                 # StatefulSet, Service, initdb (roles, DBs, schema)
│   ├── waha/                     # Deployment (1 replica, Recreate), PVC, NodePort Service
│   └── n8n/                      # Deployment (Postgres backend), PVC, NodePort Service
├── workflows/
│   ├── inbound-bot.json          # webhook → filter → dedup/log → reply → log
│   └── booking-confirmations.json
├── scripts/
│   ├── gen-secrets.sh            # creates k8s/secrets.env with random values
│   ├── bootstrap.sh              # StorageClass + deploy + wait
│   ├── waha-session.sh           # create session with webhook, fetch QR
│   └── psql.sh                   # psql on botdata as botuser
└── db/migrations/                # schema changes after first init
```

---

## Setup

### 1. Deploy (on k8s-master)

```bash
git clone git@github.com:YGYInduwara/whatsapp-bot.git && cd whatsapp-bot
scripts/gen-secrets.sh                       # creates k8s/secrets.env (gitignored)
cp k8s/secrets.env ~/wa-bot-secrets.backup   # back it up: losing N8N_ENCRYPTION_KEY breaks n8n credentials
scripts/bootstrap.sh
kubectl -n wa-bot get pods                   # expect 3 pods, all 1/1 Running
```

Check that Postgres initialised fully:
```bash
kubectl -n wa-bot exec postgres-0 -- psql -U postgres -c '\du' -c '\l'
# expect roles n8n + botuser, databases n8n + botdata
```

### 2. Link WhatsApp

```bash
apt-get install -y jq
scripts/waha-session.sh
```
Open the dashboard at `http://<worker-ip>:30300/dashboard`:
1. Log in as `admin`, with password `WAHA_DASHBOARD_PASSWORD`.
2. Edit the worker and set its API key to `WAHA_API_KEY`.
3. Open the `default` session and scan the QR from WhatsApp → **Linked devices** → **Link a device**. The QR expires quickly, so have the phone ready first.
4. Wait for the status to show **WORKING**.

### 3. Configure n8n

Open `http://<worker-ip>:30678` and create the owner account. Then add two credentials:

| Credential | Type | Settings |
|---|---|---|
| `WAHA webhook token` | Header Auth | Name `X-Webhook-Token`, Value = `WEBHOOK_TOKEN` (no trailing spaces) |
| `botdata (Postgres)` | Postgres | Host `postgres.wa-bot.svc.cluster.local`, port `5432`, DB `botdata`, user `botuser`, password `BOT_DB_PASSWORD`, SSL disabled |

Import `workflows/inbound-bot.json`, select the credential on each node, then click **Publish**.

### 4. Test

Send `hi` to the bot's number from an allowlisted phone, then check:
```bash
scripts/psql.sh -c "SELECT direction, chat_id, body FROM messages ORDER BY received_at DESC LIMIT 4;"
```
You should see one `in` row and one `out` row.

---

## How the inbound bot works

```
WAHA webhook ─▶ Filter text messages ─▶ Dedup + log inbound ─▶ Choose reply ─▶ Send via WAHA ─▶ Log outbound
 (header auth)   (1:1 text, allowlist)   (INSERT … ON CONFLICT)   (keywords)     (rate-limited)
```

| Keyword | Reply |
|---|---|
| `hi` / `hello` | greeting + menu |
| `price` | pricing message |
| `help` | command list |
| `human` | handoff acknowledgement |
| anything else | fallback |

### Allowlist and `@lid` sender IDs

WhatsApp now often identifies senders by a **privacy ID** (`226130145583275@lid`) instead of their phone number (`94XXXXXXXXX@c.us`). With the GOWS engine, the real number is also in `payload._data.Info.SenderAlt`. The filter matches the allowlist against **both** values:

```js
const ALLOW = ['94XXXXXXXXX'];   // phone numbers, digits only
const ids = [
  from.split('@')[0],
  String(p._data?.Info?.SenderAlt ?? '').split('@')[0],
].filter(Boolean);
if (!ids.some(id => ALLOW.includes(id))) continue;
```

Keep the allowlist on whenever the linked number is a personal account. Otherwise every contact who messages that number gets bot replies.

---

## Design decisions

- **Authenticated webhook.** WAHA sends `X-Webhook-Token`, and n8n rejects requests without it (403).
- **Dedup in the database.** The WAHA message ID is the primary key of `messages`, so a redelivered webhook hits `ON CONFLICT DO NOTHING` and no second reply is sent.
- **No group, channel or status replies.** `@g.us`, `@newsletter` and `status@broadcast` are dropped. `@c.us` is not used as a whitelist, because of `@lid`.
- **Claim, then send** for booking confirmations. A row moves `pending → sending` before the message goes out, so a crash can never cause a double send. A row left in `sending` needs a manual review.
- **Rate limiting.** Replies go out one at a time; bookings are capped at 5 per minute, one every 4 s.
- **Parameterised SQL** everywhere. No n8n expressions are pasted into query text.
- **Secrets** come from a gitignored `secrets.env` through the Kustomize `secretGenerator`. Changing a value rolls the pods automatically.
- **HTTP liveness probe** (`/ping`) on WAHA. A TCP probe doesn't detect a hung process whose socket is still open.

---

## Troubleshooting (issues hit during the build)

| Symptom | Root cause | Fix |
|---|---|---|
| Pods evicted, nodes show `untolerated taint(s)`, image pulls loop | Worker disk at 20 GB: pulling images went past the kubelet's ~2 GB free-space limit, causing `DiskPressure` → eviction → image GC → re-pull | Expand the VM disk to 40 GB, then `growpart /dev/sda 2 && resize2fs /dev/sda2` |
| VMware **Expand** button greyed out | VM powered on/suspended, or snapshots exist | Power off fully and delete snapshots |
| n8n: `no pg_hba.conf entry`; psql: `database "postgres" does not exist` | Postgres was evicted partway through `initdb`. Init scripts never rerun on an existing data directory | Scale Postgres to 0, delete PVC `data-postgres-0`, scale back to 1 |
| WAHA hangs, `/ping` times out, high `sy` CPU, no restarts | WAHA was stuck against its 512Mi memory limit during the large history sync, with the kernel reclaiming memory instead of killing it | Raise the limit to 1Gi; change liveness to `httpGet /ping` |
| WAHA log shows `404 webhook "POST whatsapp" is not registered` | Workflow not published | Click **Publish** in n8n |
| n8n returns 403 even with the token | Header Auth credential value didn't match (whitespace) | Re-enter the credential value exactly |
| Webhook returns 200 but there's no reply; Filter node outputs 0 items | Sender arrived as `@lid`, so the allowlist didn't match | Match on `_data.Info.SenderAlt` as well |

Useful commands:
```bash
kubectl -n wa-bot get pods,pvc
kubectl -n wa-bot logs deploy/waha -f
kubectl -n wa-bot logs deploy/waha --since=5m | grep -E '"event":"message"|status code'
kubectl describe node k8s-worker | grep -E "Taints|DiskPressure"
scripts/psql.sh
```

---
<img width="1907" height="991" alt="image" src="https://github.com/user-attachments/assets/9b9416b3-0507-46d3-8161-bfcd2804c18a" />
<img width="1905" height="982" alt="image" src="https://github.com/user-attachments/assets/ed50507e-25b5-4d10-ae8b-bd25e4a130eb" />
---

## Operations

```bash
# Backup all databases
kubectl -n wa-bot exec postgres-0 -- pg_dumpall -U postgres | gzip > backup-$(date +%F).sql.gz

# Apply a schema migration
scripts/psql.sh < db/migrations/002_example.sql

# Re-link WhatsApp after a lost session
scripts/waha-session.sh
```

- PV data lives on `k8s-worker` under `/opt/local-path-provisioner/`. Deleting a PVC deletes its data.
- After changing a workflow in n8n, export it (**⋯ → Download**) into `workflows/` and commit.
- Pin `devlikeapro/waha` and `n8nio/n8n` to specific version tags instead of `latest` for repeatable deploys.

## Roadmap

- [ ] Move to a dedicated WhatsApp number (no history-sync load, no ban risk to a personal number, no allowlist needed)
- [ ] `session.status` alerting (FAILED/STOPPED → email/Telegram)
- [ ] Booking confirmations workflow, tested with allowlisted rows only
- [ ] CloudNativePG operator for Postgres (backups, PITR)
- [ ] ArgoCD + Sealed Secrets for GitOps, once the nodes have more RAM

## Stack

Kubernetes (kubeadm) · Kustomize · containerd · Flannel · local-path-provisioner · PostgreSQL 17 · WAHA (GOWS) · n8n
