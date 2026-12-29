#!/usr/bin/env bash
# Fresh dedicated Linux node only. Run from reviewed local release sources.
# Do not start the delivery worker here: the operator first verifies the phone.
set -euo pipefail
umask 077
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
unset PYTHONPATH PYTHONHOME
if [[ $EUID != 0 || ($# != 9 && $# != 10) || ${1-} != '--install-new' ]]; then
  echo >&2 'Usage as root: bash install-services.sh --install-new NETWORK SERVICES PROVIDER_PEM APPLE_ROOTS REVIEWER_PUB TLS_CHAIN TLS_KEY WORKER_BINARY [ERASURE_JSON]'
  exit 64
fi
shift
network=$1 services=$2 provider=$3 roots=$4 reviewer=$5 chain=$6 key=$7 worker=$8
trust=/etc/ssl/certs/ca-certificates.crt
code=/usr/local/lib/spyder
mail=/var/lib/spyder-mailbox/mailbox.sqlite
db=/var/lib/spyder-subscriptions
push=/var/lib/spyder-push
cases=/var/lib/spyder-cases
erase=/var/lib/spyder-erasure
bin=/usr/local/bin/spyder-push
conf=/etc/nginx/conf.d/spyder-messenger.conf
here=$(cd -- "$(dirname -- "$0")" && pwd -P)
for cmd in nginx systemctl runuser install flock openssl python3; do command -v "$cmd" >/dev/null; done
systemctl is-active --quiet nginx.service
systemctl is-active --quiet spyder-mailbox.service
test -d /etc/nginx/conf.d
test -r "$trust"
test -x "$worker"
test -f "$mail"
test ! -L "$mail"
test "$(stat -c %U:%a "$mail")" = 'spyder-mailbox:600'
test "$(stat -c %U:%a "$(dirname "$mail")")" = 'spyder-mailbox:700'
test "$(id -gn spyder-mailbox)" = spyder-mailbox
test "$(id -gn spyder-cases)" = spyder-cases
test "$(id -u spyder-cases)" != "$(id -u spyder-mailbox)"
for file in "$network" "$services" "$provider" "$roots" "$reviewer" "$chain" "$key" "$worker"; do
  [[ "$file" == /* && -f "$file" ]] || { echo >&2 'Expected absolute local file paths.'; exit 1; }
done
units=(spyder-cases.service spyder-subscriptions.service spyder-push.service)
stage_args=()
case_args=()
extra_units=()
if [[ $# == 9 ]]; then
  test -f "$9" && [[ "$9" == /* ]] || exit 64
  stage_args=(--erasure "$9")
  case_args=(--immediate)
  extra_units=(spyder-erasure.service)
  units+=("${extra_units[@]}")
fi
for dest in "$erase" "$db" "$push" "$cases" "$bin" "$conf" "$code" "${units[@]/#//etc/systemd/system/}"; do
  [[ ! -e "$dest" && ! -L "$dest" ]] || { echo >&2 'Existing installation detected. Refusing overwrite.'; exit 1; }
done
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
python3 -I -B "$here/activate.py" stage "$network" "$services" "$provider" "$roots" "$reviewer" "$chain" "$key" "$trust" "$stage/files" "${stage_args[@]}"
nginx -t
install -d -o root -g root -m 0755 "$code"
for file in activate.py remove_push.py erase_mailbox.py erase_account.py cases.py subscriptions.py subscriptions.sql; do
  install -o root -g root -m 0644 "$here/$file" "$code/$file"
done
install -o root -g root -m 0755 "$worker" "$bin"
install -d -o spyder-mailbox -g spyder-mailbox -m 0700 "$db" "$push"
install -d -o spyder-cases -g spyder-cases -m 0700 "$cases"
install -o spyder-cases -g spyder-cases -m 0600 "$stage/files/reviewer.pem" "$cases/reviewer.pem"
install -o spyder-mailbox -g spyder-mailbox -m 0600 "$provider" "$push/provider.pem"
install -o spyder-mailbox -g spyder-mailbox -m 0600 "$roots" "$push/apple-trust.pem"
install -o spyder-mailbox -g spyder-mailbox -m 0600 "$stage/files/"{policy,worker}.json "$push/"
if [[ -e "$stage/files/erasure.json" ]]; then
  install -d -o spyder-mailbox -g spyder-mailbox -m 0700 "$erase"
  install -o spyder-mailbox -g spyder-mailbox -m 0600 "$stage/files/erasure.json" "$erase/"
  runuser -u spyder-mailbox -- python3 -I -B "$code/erase_account.py" check "$erase/erasure.json"
fi
runuser -u spyder-cases -- python3 -I -B "$code/cases.py" init "$cases/cases.sqlite" "$(cat "$stage/files/cases.origin")" "$cases/reviewer.pem" "${case_args[@]}"
runuser -u spyder-mailbox -- python3 -I -B "$code/subscriptions.py" init "$db/grants.sqlite" "$mail" "$(cat "$stage/files/push.origin")" "$(cat "$stage/files/push.environment")"
runuser -u spyder-mailbox -- python3 -I -B "$code/activate.py" check-worker "$push/worker.json" "$push/apple-trust.pem" "$bin"
for unit in "${units[@]}"; do
  install -m 0644 -o root -g root "$here/systemd/$unit" "/etc/systemd/system/$unit"
done
install -m 0644 -o root -g root "$stage/files/spyder-messenger.conf" "$conf"
if ! nginx -t; then
  rm -- "$conf"
  echo >&2 'Nginx validation failed. New location removed, inspect the unstarted installation.'
  exit 1
fi
systemctl daemon-reload
systemctl enable --now spyder-cases.service spyder-subscriptions.service "${extra_units[@]}"
systemctl reload nginx
# Type=simple and Nginx reload can return before the new listeners are ready.
for attempt in {1..10}; do
  if python3 -I -B "$code/activate.py" check-tls "$network" "$services" "$trust"; then
    break
  fi
  if [[ "$attempt" == 10 ]]; then
    echo >&2 'Local TLS probe failed. Keep public ingress closed and inspect the new services.'
    exit 1
  fi
  sleep 1
done
if [[ -e "$stage/files/erasure.json" ]]; then
  echo 'Keep public ingress closed. Bind and seal the mailboxes, then run the erasure readiness check.'
fi
echo 'Local TLS routes checked. APNs delivery remains stopped until explicit operator activation.'
