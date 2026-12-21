#!/usr/bin/env bash
# Offline checks inside an expendable Ubuntu container. Never run the installer on the host.
set -euo pipefail
cd "$(dirname "$0")/.."
image="${1:-docker.io/library/ubuntu:24.04}"
podman run --network=none --rm -i -v "$PWD/public/start-linux.sh:/install.sh:ro" "$image" bash -eu <<'CASE'
mkdir /tmp/fakes
export PATH=/tmp/fakes:$PATH
cat > /tmp/fakes/python3 <<'END'
#!/bin/bash
echo called >>/tmp/network
[[ "$2" == *"application/json"* ]] || exit 2
cat >/dev/null
echo 403
END
chmod 755 /tmp/fakes/python3
assert_clean() {
  if compgen -G '/var/lib/ciru-session.*' || id cirusupport 2>/dev/null; then exit 1; fi
  test ! -d /var/lib/ciru-support
  test ! -e /etc/ssh/sshd_config.d/90-ciru-support.conf
  test ! -d /home/cirusupport
}
denied() {
  local status=0
  printf '%s' "$1" | timeout 8 script -qec 'bash /install.sh' /dev/null >/tmp/result 2>&1 || status=$?
  test "$status" = 1 && grep -qF "$2" /tmp/result || { cat /tmp/result; exit 1; }
}
if bash /install.sh </dev/null >/tmp/result 2>&1; then exit 1; fi
grep -qF 'An interactive terminal is required' /tmp/result
denied $'NO\n' 'Cancelled'
denied $'YES\n\n' 'Check the Ciru access code'
test ! -e /tmp/network
assert_clean
denied $'YES\nTEST-0000-A5\n' 'Invalid or expired code'
test "$(wc -l </tmp/network)" = 1
assert_clean
# Exercise interruption exactly after the account tool commits, before it returns.
sed '$d' /install.sh >/tmp/lib.sh
cat >/tmp/interrupted.sh <<'SH'
source /tmp/lib.sh
work=$(mktemp -d /var/lib/ciru-session.XXXXXXXX)
trap cleanup EXIT
trap 'exit 130' HUP INT TERM
useradd() { /usr/sbin/useradd "$@" && kill -TERM "$$"; }
start_ssh 22222
SH
rc=0
bash /tmp/interrupted.sh >/tmp/result 2>&1 || rc=$?
test "$rc" = 130 || { cat /tmp/result; exit 1; }
assert_clean
# A dead SSH server and a running network client must not count as ready.
cat >/tmp/readiness.sh <<'SH'
source /tmp/lib.sh
preflight() { :; }
request_key() { :; }
prepare_tools() { :; }
python3() { echo 22222; }
start_ssh() { ssh_pid=2147483647; fingerprint=fake; }
connect() { ts_pid=$$; ip=100.64.1.1; }
cleanup() { rm -rf "$work"; }
main
SH
if bash /tmp/readiness.sh >/tmp/result 2>&1; then exit 1; fi
if grep -q 'Support is ready' /tmp/result; then exit 1; fi
grep -q 'Support services did not start' /tmp/result
useradd -m cirusupport
touch /home/cirusupport/original
denied '' 'earlier Ciru installation'
test -e /home/cirusupport/original
test "$(wc -l </tmp/network)" = 1
echo 'Missing terminal, declined, missing code, invalid code, interrupted setup, dead service and account collision passed.'
CASE
