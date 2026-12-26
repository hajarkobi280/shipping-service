#!/usr/bin/env bash
# Run only against the ephemeral GitHub Actions kind cluster.
set -euo pipefail
cd "$(dirname "$0")"
[[ "$(kubectl config current-context)" == kind-shipping-ci ]]
export NAMESPACE=shipping-ci
k() { kubectl -n "$NAMESPACE" "$@"; }
kubectl create namespace "$NAMESPACE"
k create secret generic shipping-secret --from-literal=DB_PASSWORD="$(openssl rand -hex 24)"
k create configmap shipping-config --from-literal=SHIPPING_SECURITY_ISSUER=https://issuer.invalid \
  --from-literal=SHIPPING_SECURITY_JWKS=https://issuer.invalid/keys
k apply -f postgres.yaml
k rollout status deploy/shipping-pg --timeout=180s
k apply -f service.yaml
# Bootstrap schema once. Keep JWT enabled. This test does not run the lab brokers.
kubectl set env --local -f deployment.yaml SPRING_PROFILES_ACTIVE=cluster -o yaml | \
  sed 's/replicas: 3/replicas: 1/' | k apply -f -
k rollout status deployment/shipping --timeout=240s
k scale deployment/shipping --replicas=3
k rollout status deployment/shipping --timeout=240s
k get pods -o wide
bash refresh.sh
k run probe --image=busybox:1.37 --restart=Never -- sleep 1200
k wait --for=condition=Ready pod/probe --timeout=150s
probe() {
  # A deployment may be ready before kube-proxy has updated the service route.
  for attempt in {1..12}; do
    if k exec probe -- sh -ec '
      for i in $(seq 1 90); do
        wget -T 4 -S -O /dev/null http://shipping-nginx/health/ready 2>&1 | grep -i x-shipping-upstream
      done' | awk '{print $2}' | sort | uniq -c > "$RUNNER_TEMP/counts"; then
      cat "$RUNNER_TEMP/counts"
      if [[ "$(awk '{print $1}' "$RUNNER_TEMP/counts" | sort -n | xargs)" == '20 30 40' ]]; then
        return 0
      fi
    fi
    echo "Waiting for the new NGINX service endpoint (attempt $attempt)"
    sleep 3
  done
  return 1
}
probe
k delete pod "$(k get pod -l app=shipping -o jsonpath='{.items[0].metadata.name}')"
k rollout status deployment/shipping --timeout=240s
k get pods -o wide
bash refresh.sh
probe
response=$(k exec probe -- sh -c 'wget -S -O /dev/null http://shipping-nginx/api/shipments 2>&1 || true')
grep 401 <<< "$response"
# Local kind nodes only, never use insecure kubelet connections in production.
kubectl apply -f https://github.com/kubernetes-sigs/metrics-server/releases/download/v0.7.2/components.yaml
kubectl -n kube-system patch deployment metrics-server --type=json \
  -p='[{"op":"add","path":"/spec/template/spec/containers/0/args/-","value":"--kubelet-insecure-tls"}]'
kubectl -n kube-system rollout status deployment/metrics-server --timeout=180s
for i in {1..15}; do
  if k top pods -l app=shipping | grep shipping; then break; fi
  sleep 5
done
k top pods -l app=shipping
k apply -f hpa.yaml
bash refresh.sh --watch &
watcher=$!
trap 'kill "$watcher" 2>/dev/null || true' EXIT
sleep 45
k get hpa
k get pods -l app=shipping
k exec probe -- sh -c 'for i in 1 2 3 4 5 6 7 8; do
  (while true; do wget -qO /dev/null http://shipping:8086/health/live; done) &
done; wait' >/dev/null 2>&1 &
for i in {1..6}; do
  sleep 15
  k top pods -l app=shipping
  k get hpa
done
k delete pod probe --grace-period=1
k get pods -l app=shipping
