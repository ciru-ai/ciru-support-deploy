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
# The base image has no sudo. The real rule is exercised in a virtual machine.
printf '#!/bin/bash\n[[ ! -e /tmp/sudo-broken ]]\n' >/tmp/fakes/sudo
chmod 755 /tmp/fakes/sudo
assert_clean() {
  if id cirusupport 2>/dev/null; then exit 1; fi
  test ! -L /usr/local/bin/ciru-support
  test ! -L /etc/systemd/system/ciru-support.service
  test ! -L /etc/systemd/system/ciru-support-ssh.service
  test ! -d /var/lib/ciru-support
  test ! -e /etc/ssh/sshd_config.d/90-ciru-support.conf
  test ! -d /home/cirusupport
  test ! -e /etc/sudoers.d/ciru
}
denied() {
  local status=0
  printf '%s' "$1" | timeout 8 script -qec 'bash /install.sh' /dev/null >/tmp/result 2>&1 || status=$?
  test "$status" = 1 && grep -qF "$2" /tmp/result || { cat /tmp/result; exit 1; }
}
if bash /install.sh </dev/null >/tmp/result 2>&1; then exit 1; fi
grep -qF 'An interactive terminal is required' /tmp/result
denied $'NO\n' 'Cancelled'
grep -qi 'reboot' /tmp/result
grep -q 'sudo ciru-support remove' /tmp/result
grep -q 'administrator access' /tmp/result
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
mkdir -m 700 "$work"
trap rollback EXIT
trap 'exit 130' HUP INT TERM
useradd() { /usr/sbin/useradd "$@" && kill -TERM "$$"; }
create_account
SH
rc=0
bash /tmp/interrupted.sh >/tmp/result 2>&1 || rc=$?
test "$rc" = 130 || { cat /tmp/result; exit 1; }
assert_clean
# Even a closed terminal during a failed installation must undo the install.
rc=0
bash -c 'source /tmp/lib.sh; mkdir -m 700 "$work"; trap rollback EXIT; exit 43' 2>/dev/full || rc=$?
test "$rc" = 43 || { echo "rollback lost original exit code"; exit 1; }
assert_clean
# A dead SSH server and a running network client must not count as ready.
cat >/tmp/readiness.sh <<'SH'
source /tmp/lib.sh
systemctl() { [[ "$3" != ciru-support-ssh.service ]]; }
ts() { echo 100.64.1.1; }
status
SH
if bash /tmp/readiness.sh >/tmp/result 2>&1; then exit 1; fi
grep -q 'not running or enabled' /tmp/result
# Test the installed management command independently of the installer process.
cat >/tmp/setup.sh <<'SH'
source /tmp/lib.sh
mkdir -m 700 "$work"
create_account
grant_admin
echo customer-data >"/home/$account/work"
install_manager
SH
bash /tmp/setup.sh
bash -n /usr/local/bin/ciru-support
grep -qx 'cirusupport ALL=(ALL) NOPASSWD:ALL' /etc/sudoers.d/ciru
test "$(stat -c '%a %U' /etc/sudoers.d/ciru)" = '440 root'
/usr/local/bin/ciru-support remove >/tmp/result 2>&1 || { cat /tmp/result; exit 1; }
assert_clean
grep -qx customer-data /home/ciru-support-files.*/cirusupport/work
# Setup must not finish when the administrator rule does not work.
touch /tmp/sudo-broken
if bash -c 'source /tmp/lib.sh; mkdir -m 700 "$work"; trap rollback EXIT; create_account; grant_admin' >/tmp/result 2>&1; then exit 1; fi
grep -q 'Could not enable administrator access' /tmp/result
rm /tmp/sudo-broken
assert_clean
# Missing service files are not evidence that systemd stopped the loaded unit.
bash /tmp/setup.sh
touch /var/lib/ciru-support/ciru-support.service
cat > /tmp/fakes/systemctl <<'SH'
#!/bin/bash
case "$1" in
  show) if [[ -f /tmp/service-stopped ]]; then echo inactive; else echo active; fi ;;
  is-active) [[ ! -f /tmp/service-stopped ]] ;;
  *) exit 0 ;;
esac
SH
chmod 755 /tmp/fakes/systemctl
if /usr/local/bin/ciru-support remove >/tmp/result 2>&1; then echo 'incorrect success with active service'; exit 1; fi
test -x /usr/local/bin/ciru-support
touch /tmp/service-stopped
/usr/local/bin/ciru-support remove >/tmp/result 2>&1
assert_clean
# If a service fails to stop, report the saved work and leave the command for a retry.
mkdir -p /etc/systemd/system
bash /tmp/setup.sh
echo managed > /var/lib/ciru-support/ciru-support-ssh.service
cp /var/lib/ciru-support/ciru-support-ssh.service /etc/systemd/system/
cat > /tmp/fakes/systemctl <<'SH'
#!/bin/bash
if [[ "$1" == stop && ! -f /tmp/retry ]]; then exit 1; fi
if [[ "$1" == show ]]; then echo inactive; fi
SH
if /usr/local/bin/ciru-support remove >/tmp/result 2>&1; then exit 1; fi
grep -q '/home/ciru-support-files[.]' /tmp/result
test -x /usr/local/bin/ciru-support
touch /tmp/retry
/usr/local/bin/ciru-support remove >/tmp/result 2>&1
assert_clean
test ! -e /etc/systemd/system/ciru-support-ssh.service
# Pre-existing units must block the installer without being replaced.
mkdir -p /etc/systemd/system
echo original >/etc/systemd/system/ciru-support.service
denied '' 'existing installation'
grep -qx original /etc/systemd/system/ciru-support.service
rm /etc/systemd/system/ciru-support.service
mkdir -p /etc/sudoers.d
echo original >/etc/sudoers.d/ciru
denied '' 'existing installation'
grep -qx original /etc/sudoers.d/ciru
rm /etc/sudoers.d/ciru
useradd -m cirusupport
touch /home/cirusupport/original
denied '' 'earlier Ciru installation'
test -e /home/cirusupport/original
test "$(wc -l </tmp/network)" = 1
echo 'Missing terminal, declined, missing code, invalid code, interrupted setup, administrator rule, dead service, removal, file preservation, missing or failed services, unit and account collisions passed.'
CASE
