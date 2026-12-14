#!/usr/bin/env bash
# Creates (or updates) the 'default' WAHA session with the n8n webhook, starts it,
# and saves the QR code to qr.png. Scan it from WhatsApp > Linked devices.
set -euo pipefail
cd "$(dirname "$0")/.."
set -a; source k8s/secrets.env; set +a

IP=$(kubectl get node k8s-worker -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
WAHA="${WAHA_URL:-http://$IP:30300}"
HOOK="http://n8n.wa-bot.svc.cluster.local:5678/webhook/whatsapp"
H=(-H "X-Api-Key: $WAHA_API_KEY" -H "Content-Type: application/json")

config=$(jq -n --arg url "$HOOK" --arg tok "$WEBHOOK_TOKEN" '{
  webhooks: [{
    url: $url,
    events: ["message", "session.status"],
    customHeaders: [{ name: "X-Webhook-Token", value: $tok }]
  }]
}')

code=$(curl -s -o /tmp/waha-create.out -w '%{http_code}' -X POST "$WAHA/api/sessions" "${H[@]}" \
  -d "$(jq -n --argjson c "$config" '{name: "default", start: true, config: $c}')")

if [[ "$code" != 2* ]]; then
  echo "Session exists (HTTP $code); updating its config and starting it."
  curl -sf -X PUT "$WAHA/api/sessions/default" "${H[@]}" -d "$(jq -n --argjson c "$config" '{config: $c}')" >/dev/null
  curl -s  -X POST "$WAHA/api/sessions/default/start" "${H[@]}" >/dev/null || true
fi

sleep 5
curl -s "$WAHA/api/sessions/default" -H "X-Api-Key: $WAHA_API_KEY" | jq '{name, status}'
if curl -sf "$WAHA/api/default/auth/qr" -H "X-Api-Key: $WAHA_API_KEY" -H "Accept: image/png" -o qr.png; then
  echo "QR saved to qr.png (expires in ~20 s; rerun if it does). Status turns WORKING after scanning."
else
  echo "No QR returned: the session is probably already authenticated."
fi
