#!/usr/bin/env bash
# One-time cluster prep + deploy. Run on a machine with kubectl access (e.g. k8s-master).
set -euo pipefail
cd "$(dirname "$0")/.."
[ -e k8s/secrets.env ] || { echo "Run scripts/gen-secrets.sh first." >&2; exit 1; }

# 1. Storage: kubeadm ships no StorageClass. local-path stores PVs on the node's disk
#    (/opt/local-path-provisioner on k8s-worker). Fine for a lab, not HA.
if ! kubectl get storageclass local-path >/dev/null 2>&1; then
  kubectl apply -f https://raw.githubusercontent.com/rancher/local-path-provisioner/v0.0.31/deploy/local-path-storage.yaml
  kubectl -n local-path-storage rollout status deploy/local-path-provisioner --timeout=120s
fi
kubectl patch storageclass local-path \
  -p '{"metadata":{"annotations":{"storageclass.kubernetes.io/is-default-class":"true"}}}'

# 2. Deploy
kubectl apply -k k8s/
kubectl -n wa-bot rollout status statefulset/postgres --timeout=300s
kubectl -n wa-bot rollout status deploy/waha --timeout=300s
kubectl -n wa-bot rollout status deploy/n8n --timeout=300s
kubectl -n wa-bot get pods -o wide

IP=$(kubectl get node k8s-worker -o jsonpath='{.status.addresses[?(@.type=="InternalIP")].address}')
echo
echo "n8n editor:      http://$IP:30678"
echo "WAHA dashboard:  http://$IP:30300   (user: admin, password: WAHA_DASHBOARD_PASSWORD in k8s/secrets.env)"
echo "Next: scripts/waha-session.sh"
