#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")"
ns=${NAMESPACE:-shipping}
k() { kubectl -n "$ns" "$@"; }
tmp=$(mktemp -d)
trap 'rm -f "$tmp/nginx.conf" "$tmp/servers"; rmdir "$tmp"' EXIT
while true; do
  ips=$(k get endpointslices -l kubernetes.io/service-name=shipping \
    -o jsonpath='{range .items[?(@.addressType=="IPv4")].endpoints[?(@.conditions.ready==true)]}{.addresses[0]}{"\n"}{end}' | sort -u)
  if [[ -n "$ips" ]]; then
    awk 'NF {printf "        server %s:8086 weight=%d max_fails=1 fail_timeout=5s;\n",$1,2+((NR-1)%3)}' <<<"$ips" > "$tmp/servers"
    sed -e "/# READY_PODS/r $tmp/servers" -e '/# READY_PODS/d' nginx.conf > "$tmp/nginx.conf"
    sum=$(sha256sum "$tmp/nginx.conf" | cut -d' ' -f1)
    old=$(k get deployment shipping-nginx --ignore-not-found -o jsonpath='{.spec.template.metadata.annotations.pool}')
    if [[ "$sum" != "$old" ]]; then
      cat "$tmp/servers"
      k create configmap shipping-nginx --from-file="$tmp/nginx.conf" --dry-run=client -o yaml | k apply -f -
      k apply -f nginx.yaml
      k patch deployment shipping-nginx --type merge -p "{\"spec\":{\"template\":{\"metadata\":{\"annotations\":{\"pool\":\"$sum\"}}}}}"
      k rollout status deployment/shipping-nginx --timeout=150s
    fi
  elif [[ ${1:-} != --watch ]]; then
    echo 'No ready Shipping endpoints' >&2
    exit 1
  fi
  [[ ${1:-} == --watch ]] || break
  sleep 10
done
