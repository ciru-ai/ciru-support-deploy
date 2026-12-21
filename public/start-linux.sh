#!/usr/bin/env bash
# Ciru attended remote support. The client owns the terminal and can end access.
set -euo pipefail
umask 077
readonly account=cirusupport
readonly technician='ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAII9yyCcmE/G9WHBf2z4IdtO6oenX6pBVvYczvE+YXCUk Ciru remote support'
readonly endpoint=https://support.ciru.ai/api/auth-key
readonly version=1.106.6

fail() { printf '[Ciru] %s\n' "$*" >&2; exit 1; }
step() { printf '[Ciru] %s\n' "$*" >&2; }

preflight() {
  (( EUID == 0 )) || fail 'Run this command with sudo.'
  [[ -r /etc/os-release && ! -e /etc/NIXOS ]] || fail 'Please contact Ciru for a distribution-specific setup.'
  . /etc/os-release
  [[ ${ID:-} != nixos ]] || fail 'NixOS requires a declarative setup.'
  case "$(uname -m)" in
    x86_64) arch=amd64; digest=c5913f5e0ffe507759df6bdc318c6668b808dd798dd48ccdb085403c3b702eb7 ;;
    aarch64|arm64) arch=arm64; digest=76acc25127c51ea02241030e996e986144d8b9e1097140bba84bd37853ed0c28 ;;
    *) fail 'Contact Ciru for support on this processor.' ;;
  esac
  if id "$account" >/dev/null 2>&1 || getent group "$account" >/dev/null ||
     [[ -e /home/$account || -L /home/$account || -e /usr/local/sbin/ciru-support-cleanup ]]; then
    fail 'An existing account or earlier Ciru installation needs review. Nothing changed.'
  fi
  for cmd in python3 tar sha256sum useradd userdel timeout; do
    command -v "$cmd" >/dev/null || fail "Please install $cmd first."
  done
  backend=openssh
  if ! command -v sshd >/dev/null || ! command -v ssh-keygen >/dev/null; then
    backend=dropbear
    if ! command -v dropbear >/dev/null && ! command -v apt-get >/dev/null; then
      fail 'Please install OpenSSH Server or Dropbear before continuing.'
    fi
  fi
  if [[ "$backend" == dropbear ]] && ! command -v dropbear >/dev/null; then
    step 'Ubuntu will install the dropbear-bin SSH tools and procps. These packages will remain after the session.'
  fi
  step 'Ciru requests a temporary, non-admin SSH account over a private Tailscale connection.'
  step 'Keep this terminal open. Press Ctrl+C to stop access. The session ends after two hours.'
  local answer
  read -r -p 'Allow Ciru remote support? Type YES to continue: ' answer </dev/tty || fail 'An interactive terminal is required.'
  [[ "$answer" == YES ]] || fail 'Cancelled. Nothing changed.'
}

request_key() {
  local code="${1:-}" status
  if [[ -z "$code" ]]; then
    read -rs -p 'Paste your Ciru access code and press Enter: ' code </dev/tty
    echo
  fi
  code=${code^^}
  [[ "$code" =~ ^[A-Z0-9-]{1,64}$ ]] || fail 'Check the Ciru access code.'
  step 'Checking the code with support.ciru.ai.'
  status=$(printf '{"accessCode":"%s","os":"linux","scriptVersion":"0.2.0"}' "$code" |
    python3 -c '
import sys, urllib.request, urllib.error, json
request = urllib.request.Request(sys.argv[1], data=sys.stdin.buffer.read(), headers={"Content-Type":"application/json"})
try:
    with urllib.request.urlopen(request, timeout=30) as r:
        if r.geturl() != sys.argv[1]: sys.exit("Unexpected support endpoint.")
        data=json.load(r)
        key=data.get("authKey","")
        if data.get("tag") != "tag:ciru-client" or not key.startswith("tskey-auth-"):
            sys.exit("Unexpected support response.")
        with open(sys.argv[2],"x") as f: f.write(key)
        print(r.status)
except urllib.error.HTTPError as e:
    print(e.code)
except Exception:
    sys.exit("Could not reach Ciru support. Check the network and system clock.")
' "$endpoint" "$work/key") || fail 'Could not validate support access.'
  unset code
  case "$status" in
    200) ;;
    403) fail 'Invalid or expired code. Ask Ciru for a new one.' ;;
    429) fail 'Too many attempts. Wait a minute and try again.' ;;
    *) fail "Support key service unavailable (HTTP $status). Contact Ciru." ;;
  esac
}

prepare_tools() {
  step 'Downloading and verifying the temporary Tailscale client.'
  local archive="tailscale_${version}_${arch}"
  python3 -c '
import urllib.request, shutil, sys
with urllib.request.urlopen(sys.argv[1], timeout=60) as r, open(sys.argv[2],"xb") as f:
    shutil.copyfileobj(r, f)
' "https://pkgs.tailscale.com/stable/$archive.tgz" "$work/ts.tgz"
  printf '%s  %s\n' "$digest" "$work/ts.tgz" | sha256sum -c --status || fail 'Tailscale download failed verification.'
  tar -xzf "$work/ts.tgz" -C "$work" --strip-components=1 "$archive/tailscale" "$archive/tailscaled"
  if [[ "$backend" == dropbear ]] && ! command -v dropbear >/dev/null; then
    DEBIAN_FRONTEND=noninteractive apt-get -q update </dev/null
    DEBIAN_FRONTEND=noninteractive apt-get -qy install --no-install-recommends dropbear-bin procps </dev/null
  fi
  command -v pkill >/dev/null || fail 'Please install procps.'
}

start_ssh() {
  local port=$1
  # A signal can arrive after useradd commits and before the shell sees success.
  local cancelled=no
  trap 'cancelled=yes' HUP INT TERM
  if useradd -m -d "/home/$account" -U -s /bin/bash "$account"; then
    created=yes
    uid=$(id -u "$account")
  else
    if id "$account" >/dev/null 2>&1 || [[ -e /home/$account ]] || getent group "$account" >/dev/null; then
      created=unverified
    fi
    fail 'Could not create the temporary support account.'
  fi
  trap 'exit 130' HUP INT TERM
  [[ "$cancelled" == no ]] || exit 130
  if [[ "$backend" == openssh ]]; then
    ssh-keygen -q -t ed25519 -N '' -f "$work/host"
    fingerprint=$(ssh-keygen -lf "$work/host.pub" | cut -d' ' -f2)
    # Use a separate, loopback-only instance. No changes to the system SSH service.
    install -d -m 700 -o "$account" -g "$account" "/home/$account/.ssh"
    printf '%s\n' "$technician" > "/home/$account/.ssh/ciru-session"
    chown "$account:$account" "/home/$account/.ssh/ciru-session"
    [[ -d /run/sshd ]] || install -d -m 755 /run/sshd
    cat >"$work/sshd_config" <<CONFIG
ListenAddress 127.0.0.1:$port
PidFile $work/ssh.pid
HostKey $work/host
AllowUsers $account
PermitRootLogin no
UsePAM yes
AuthenticationMethods publickey
AuthorizedKeysFile .ssh/ciru-session
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
Subsystem sftp internal-sftp
CONFIG
    "$(command -v sshd)" -t -f "$work/sshd_config"
    timeout -k 5s 2h "$(command -v sshd)" -D -e -f "$work/sshd_config" </dev/null &
  else
    # Dropbear on Ubuntu 22.04 prints a legacy fingerprint. Match OpenSSH on all versions.
    fingerprint=$(dropbearkey -t ed25519 -f "$work/host" | python3 -c '
import base64, hashlib, sys
blob = next(line.split()[1] for line in sys.stdin if line.startswith("ssh-ed25519 "))
digest = hashlib.sha256(base64.b64decode(blob, validate=True)).digest()
print("SHA256:" + base64.b64encode(digest).decode().rstrip("="))
')
    install -d -m 700 -o "$account" -g "$account" "/home/$account/.ssh"
    printf '%s\n' "$technician" > "/home/$account/.ssh/authorized_keys"
    chown "$account:$account" "/home/$account/.ssh/authorized_keys"
    timeout -k 5s 2h dropbear -FE -s -w -j -k -G "$account" -r "$work/host" \
      -P "$work/ssh.pid" -p "127.0.0.1:$port" </dev/null &
  fi
  ssh_pid=$!
  [[ "$fingerprint" == SHA256:* ]] || fail 'Unable to verify the temporary SSH host key.'
  for _ in {1..50}; do
    [[ -s "$work/ssh.pid" ]] && break
    sleep 0.1
  done
  if [[ ! -s "$work/ssh.pid" ]] || ! kill -0 "$ssh_pid"; then
    fail "The temporary SSH server failed to start."
  fi
}

ts() { "$work/tailscale" --socket="$work/ts.sock" "$@"; }

connect() {
  local port=$1
  step 'Connecting a separate, temporary support session.'
  timeout -k 5s 2h "$work/tailscaled" --tun=userspace-networking --state=mem: \
    --statedir="$work/state" --socket="$work/ts.sock" </dev/null >"$work/daemon.log" 2>&1 &
  ts_pid=$!
  for _ in {1..100}; do
    [[ -S "$work/ts.sock" ]] && break
    sleep 0.1
  done
  [[ -S "$work/ts.sock" ]] || fail 'Temporary Tailscale client did not start.'
  ts up --timeout=60s --auth-key="file:$work/key" --accept-routes=false --accept-dns=false \
    --hostname="ciru-support-$(od -An -N5 -tx1 /dev/urandom | tr -d ' \n')" </dev/null
  rm -f "$work/key"
  ip=$(ts ip -4)
  [[ "$ip" == 100.* ]] || fail 'No support network address.'
  ts serve --bg --yes --tcp=22 "tcp://127.0.0.1:$port" </dev/null
}

cleanup() {
  local result=$? failed=no
  trap - EXIT
  trap '' HUP INT TERM
  set +e
  # Close SSH while the private route can still carry the disconnect.
  if [[ -n ${ssh_pid:-} ]]; then
    kill "$ssh_pid" 2>/dev/null
    wait "$ssh_pid" 2>/dev/null
  fi
  if [[ ${created:-} == yes ]]; then
    if [[ -n ${uid:-} && $(id -u "$account") == "$uid" ]]; then
      pkill -TERM -u "$uid" 2>/dev/null
      sleep 1
      pkill -KILL -u "$uid" 2>/dev/null
      userdel -r "$account" || failed=yes
    else
      failed=yes
    fi
  fi
  if [[ ${created:-} == unverified ]]; then failed=yes; fi
  if [[ -n ${ts_pid:-} ]]; then
    timeout 5 "$work/tailscale" --socket="$work/ts.sock" logout >/dev/null 2>&1
    kill "$ts_pid" 2>/dev/null
    wait "$ts_pid" 2>/dev/null
  fi
  rm -rf -- "$work" || failed=yes
  [[ "$failed" == no ]] || fail 'Cleanup needs attention. Ask Ciru to check the temporary account.'
  step 'Support stopped. Temporary session files removed.'
  exit "$result"
}

main() {
  preflight
  work=$(mktemp -d /var/lib/ciru-session.XXXXXXXX)
  trap cleanup EXIT
  trap 'exit 130' HUP INT TERM
  request_key "${1:-}"
  prepare_tools
  local port
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  start_ssh "$port"
  connect "$port"
  if ! kill -0 "$ssh_pid" || ! kill -0 "$ts_pid"; then
    fail 'Support services did not start.'
  fi
  step 'Support is ready. Share these two lines with your Ciru technician:'
  printf 'Tailscale IP: %s\nSSH fingerprint: %s\n' "$ip" "$fingerprint"
  step 'Keep this terminal open. Press Ctrl+C to disconnect now. Maximum session length is two hours.'
  wait -n "$ts_pid" "$ssh_pid" || exit "$?"
}

main "$@"
