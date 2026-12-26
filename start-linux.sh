#!/usr/bin/env bash
# Ciru ongoing support with administrator access. Installation requires local consent. Run sudo ciru-support remove to revoke.
set -euo pipefail
umask 077
readonly account=cirusupport
readonly work=/var/lib/ciru-support
readonly manager=/usr/local/bin/ciru-support
readonly units=/etc/systemd/system
readonly sudoers=/etc/sudoers.d/ciru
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
  for path in "$work" "$manager" "$sudoers" "$units/ciru-support.service" "$units/ciru-support-ssh.service"; do
    if [[ -e "$path" || -L "$path" ]]; then
      fail "Found an existing installation at $path. Run sudo ciru-support status or contact Ciru. Nothing changed."
    fi
  done
  for cmd in python3 tar sha256sum useradd userdel timeout cmp sudo runuser; do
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
    step 'Ubuntu will install the dropbear-bin SSH tools and procps. These packages will remain after removal.'
  fi
  step 'Ciru requests ongoing administrator access over a private Tailscale connection.'
  step 'Ciru can install software, change settings and open any file on this computer.'
  step 'Ciru can connect without another prompt, even after you close Terminal or reboot.'
  step 'Two system services will run until you remove support. There is no automatic cutoff.'
  step 'To disconnect and remove access at any time, run: sudo ciru-support remove'
  local answer
  read -r -p 'Allow ongoing Ciru administrator support? Type YES to continue: ' answer </dev/tty || fail 'An interactive terminal is required.'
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
  status=$(printf '{"accessCode":"%s","os":"linux","scriptVersion":"0.4.0","supportMode":"ongoing"}' "$code" |
    python3 -c '
import sys, urllib.request, urllib.error, json
request = urllib.request.Request(sys.argv[1], data=sys.stdin.buffer.read(), headers={"Content-Type":"application/json"})
try:
    with urllib.request.urlopen(request, timeout=30) as r:
        if r.geturl() != sys.argv[1]: sys.exit("Unexpected support endpoint.")
        data=json.load(r)
        key=data.get("authKey","")
        if data.get("supportMode") != "ongoing" or data.get("tag") != "tag:ciru-client" or not key.startswith("tskey-auth-"):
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
  step 'Downloading and verifying the separate Tailscale client.'
  local archive="tailscale_${version}_${arch}"
  python3 -c '
import urllib.request, shutil, sys
with urllib.request.urlopen(sys.argv[1], timeout=60) as r, open(sys.argv[2],"xb") as f:
    shutil.copyfileobj(r, f)
' "https://pkgs.tailscale.com/stable/$archive.tgz" "$work/ts.tgz"
  printf '%s  %s\n' "$digest" "$work/ts.tgz" | sha256sum -c --status || fail 'Tailscale download failed verification.'
  tar -xzf "$work/ts.tgz" -C "$work" --strip-components=1 "$archive/tailscale" "$archive/tailscaled"
  rm -- "$work/ts.tgz"
  if [[ "$backend" == dropbear ]] && ! command -v dropbear >/dev/null; then
    DEBIAN_FRONTEND=noninteractive apt-get -q update </dev/null
    DEBIAN_FRONTEND=noninteractive apt-get -qy install --no-install-recommends dropbear-bin procps </dev/null
  fi
  command -v pkill >/dev/null || fail 'Please install procps.'
}

create_account() {
  local cancelled=no
  trap 'cancelled=yes' HUP INT TERM
  if useradd -m -d "/home/$account" -U -s /bin/bash -c 'Ciru remote support' "$account"; then
    id -u "$account" >"$work/uid"
  else
    fail 'Could not create the support account. Check for an existing account before retrying.'
  fi
  trap 'exit 130' HUP INT TERM
  [[ "$cancelled" == no ]] || exit 130
}

grant_admin() {
  # The account has no password, so sudo group membership alone would never let it in.
  mkdir -p "${sudoers%/*}"
  (set -C; umask 0337; printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$account" >"$sudoers")
  runuser -u "$account" -- sudo -n true </dev/null || fail 'Could not enable administrator access.'
}

configure_ssh() {
  local port=$1 command
  # Only the private SSH service sees the technician key at the account's standard path.
  install -d -m 755 "$work/keys" "/home/$account/.ssh"
  printf '%s\n' "$technician" >"$work/keys/authorized_keys"
  chmod 644 "$work/keys/authorized_keys"
  if [[ "$backend" == openssh ]]; then
    ssh-keygen -q -t ed25519 -N '' -f "$work/host"
    ssh-keygen -lf "$work/host.pub" | cut -d' ' -f2 >"$work/fingerprint"
    cat >"$work/sshd_config" <<CONFIG
ListenAddress 127.0.0.1:$port
PidFile $work/ssh.pid
HostKey $work/host
AllowUsers $account
PermitRootLogin no
UsePAM yes
AuthenticationMethods publickey
AuthorizedKeysFile .ssh/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
DisableForwarding yes
Subsystem sftp internal-sftp
CONFIG
    command="$(command -v sshd) -D -e -f $work/sshd_config"
  else
    # Ubuntu 22.04 Dropbear prints a legacy fingerprint. Match OpenSSH on all versions.
    dropbearkey -t ed25519 -f "$work/host" | python3 -c '
import base64, hashlib, sys
blob = next(line.split()[1] for line in sys.stdin if line.startswith("ssh-ed25519 "))
digest = hashlib.sha256(base64.b64decode(blob, validate=True)).digest()
print("SHA256:" + base64.b64encode(digest).decode().rstrip("="))
' >"$work/fingerprint"
    command="$(command -v dropbear) -FE -s -w -j -k -G $account -r $work/host -P $work/ssh.pid -p 127.0.0.1:$port"
  fi
  grep -Eq '^SHA256:[A-Za-z0-9+/]{43}$' "$work/fingerprint" || fail 'Could not verify the SSH host fingerprint.'
  cat >"$work/ciru-support-ssh.service" <<UNIT
[Unit]
Description=Ciru remote support (private SSH)
PartOf=ciru-support.service
After=ciru-support.service

[Service]
Type=exec
ExecStartPre=/usr/bin/mkdir -p /run/sshd
BindReadOnlyPaths=$work/keys:/home/$account/.ssh
ExecStart=$command
Restart=on-failure
RestartSec=5
TimeoutStopSec=10
UNIT
}

ts() { "$work/tailscale" --socket="$work/ts.sock" "$@"; }

install_services() {
  cat >"$work/ciru-support.service" <<UNIT
[Unit]
Description=Ciru remote support (private Tailscale connection)
After=network-online.target
Wants=network-online.target ciru-support-ssh.service

[Service]
Type=exec
UMask=0077
ExecStart=$work/tailscaled --tun=userspace-networking --statedir=$work/state --state=$work/state/tailscaled.state --socket=$work/ts.sock
Restart=on-failure
RestartSec=5
TimeoutStopSec=15

[Install]
WantedBy=multi-user.target
UNIT
  chmod 644 "$work"/*.service
  # Keep normal unit files so a manual "disable" leaves them available for removal.
  local name
  for name in ciru-support-ssh ciru-support; do
    (set -C; umask 022; cat "$work/$name.service" >"$units/$name.service")
  done
  systemctl daemon-reload
  systemctl start ciru-support.service
}

enroll() {
  local port=$1
  step 'Connecting the separate Ciru support service.'
  for _ in {1..100}; do
    [[ -S "$work/ts.sock" && -s "$work/ssh.pid" ]] && break
    sleep 0.1
  done
  [[ -S "$work/ts.sock" && -s "$work/ssh.pid" ]] || fail 'Support services did not start.'
  ts up --timeout=60s --auth-key="file:$work/key" --accept-routes=false --accept-dns=false \
    --hostname="ciru-support-$(od -An -N5 -tx1 /dev/urandom | tr -d ' \n')" </dev/null
  rm -- "$work/key"
  ts serve --bg --yes --tcp=22 "tcp://127.0.0.1:$port" </dev/null
  [[ -s "$work/state/tailscaled.state" ]] || fail 'Could not save the support device identity.'
  systemctl enable ciru-support.service
}

status() {
  local ip
  step 'To disconnect and remove Ciru support, run: sudo ciru-support remove'
  if ! systemctl is-active --quiet ciru-support.service ||
     ! systemctl is-active --quiet ciru-support-ssh.service ||
     ! systemctl is-enabled --quiet ciru-support.service; then
    fail 'Support services are not running or enabled.'
  fi
  ip=$(ts ip -4)
  [[ "$ip" == 100.* ]] || fail 'No support network address.'
  if [[ -f "$sudoers" ]]; then
    step 'Ongoing support is enabled with administrator access.'
  else
    step 'Ongoing support is enabled without administrator access.'
  fi
  step 'Share these two lines with your Ciru technician:'
  printf 'Tailscale IP: %s\nSSH fingerprint: %s\n' "$ip" "$(<"$work/fingerprint")"
}

owns_unit() {
  [[ -f "$units/$1.service" && ! -L "$units/$1.service" ]] &&
    cmp -s "$units/$1.service" "$work/$1.service"
}

remove_support() {
  # Revoke access first, even if the network is down. Never adopt another user's account.
  local uid='' backup='' name state linked=no failed=no
  trap '' HUP INT TERM
  if owns_unit ciru-support-ssh; then
    linked=yes
    systemctl stop ciru-support-ssh.service || failed=yes
  fi
  rm -f -- "$sudoers" || failed=yes
  if [[ -s "$work/uid" ]]; then uid=$(<"$work/uid"); fi
  if id "$account" >/dev/null 2>&1; then
    if [[ "$uid" =~ ^[1-9][0-9]*$ && $(id -u "$account") == "$uid" &&
          $(getent passwd "$account" | cut -d: -f6) == "/home/$account" ]]; then
      # Login sessions can hold root processes started with sudo. End those too.
      loginctl terminate-user "$account" >/dev/null 2>&1 || true
      pkill -TERM -u "$uid" 2>/dev/null || true
      sleep 1
      loginctl kill-user --signal=KILL "$account" >/dev/null 2>&1 || true
      pkill -KILL -u "$uid" 2>/dev/null || true
      if [[ -d /home/$account && ! -L /home/$account ]]; then
        if backup=$(mktemp -d /home/ciru-support-files.XXXXXXXX) &&
           mv -- "/home/$account" "$backup/"; then
          step "Support home files saved for the computer owner in $backup."
        else
          failed=yes
        fi
      fi
      if [[ "$failed" == no ]]; then userdel "$account" || failed=yes; fi
    else
      step 'The support account could not be verified. It was left untouched.'
      failed=yes
    fi
  fi
  if owns_unit ciru-support; then
    linked=yes
    if [[ -S "$work/ts.sock" ]]; then
      timeout -k 2 8 "$work/tailscale" --socket="$work/ts.sock" logout >/dev/null 2>&1 ||
        step 'Network logout could not be confirmed. Contact Ciru to check the device record.'
    fi
    systemctl stop ciru-support.service || failed=yes
    systemctl disable ciru-support.service || failed=yes
  fi
  for name in ciru-support-ssh ciru-support; do
    [[ -f "$work/$name.service" ]] || continue
    state=$(systemctl show -p ActiveState --value "$name.service" 2>/dev/null) || state=unknown
    if [[ "$state" != inactive && "$state" != failed ]]; then
      step "Could not confirm that $name stopped. The removal command is still available."
      failed=yes
    fi
    if [[ -e "$units/$name.service" || -L "$units/$name.service" ]] && ! owns_unit "$name"; then
      step "The $name unit changed. Ask Ciru to check it before retrying."
      failed=yes
    fi
  done
  if [[ "$failed" != no ]]; then
    step 'Removal needs review. Please contact Ciru before reinstalling.'
    return 1
  fi
  for name in ciru-support-ssh ciru-support; do
    if owns_unit "$name"; then rm -- "$units/$name.service" || return 1; fi
  done
  if [[ "$linked" == yes ]]; then systemctl daemon-reload || return 1; fi
  if [[ $(readlink "$manager") == "$work/manage" ]]; then rm -- "$manager" || return 1; fi
  rm -r -- "$work" || return 1
}

install_manager() {
  {
    printf '%s\n' '#!/usr/bin/env bash' 'set -euo pipefail' 'umask 077'
    declare -p account work manager units sudoers
    declare -f step fail ts owns_unit status remove_support
    cat <<'COMMAND'
(( EUID == 0 )) || fail 'Please run sudo ciru-support status or sudo ciru-support remove.'
case "${1:-status}" in
  status) status ;;
  remove)
    remove_support || fail 'Could not finish removal. Please contact Ciru.'
    step 'Ciru remote access removed. The support services will not start again.'
    ;;
  *) fail 'Use sudo ciru-support status or sudo ciru-support remove.' ;;
esac
COMMAND
  } >"$work/manage"
  chmod 700 "$work/manage"
  ln -s "$work/manage" "$manager"
}

rollback() {
  local result=$?
  trap '' HUP INT TERM PIPE
  trap - EXIT
  set +e
  step 'Setup did not finish. Undoing the support installation.'
  remove_support || step 'Please check the support services and account with Ciru.'
  exit "$result"
}

main() {
  preflight
  mkdir -m 700 "$work"
  trap rollback EXIT
  trap 'exit 130' HUP INT TERM
  request_key "${1:-}"
  if [[ ! -d /run/systemd/system ]] || ! command -v systemctl >/dev/null; then
    fail 'Ubuntu with systemd is required.'
  fi
  prepare_tools
  create_account
  grant_admin
  local port
  port=$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')
  configure_ssh "$port"
  install_manager
  install_services
  enroll "$port"
  status
  trap - EXIT HUP INT TERM
  step 'You can close Terminal. Access continues after reboot until you remove it.'
  step 'Check access: sudo ciru-support status'
  step 'Remove access: sudo ciru-support remove'
}

main "$@"
