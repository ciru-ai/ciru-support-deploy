#!/usr/bin/env bash
set -euo pipefail

SCRIPT_VERSION="0.1.0"
SUPPORT_BASE_URL="https://ciru-support-deploy.vercel.app"
SUPPORT_ROOT="/var/lib/ciru-support"
LOG_PATH="/var/log/ciru-support.log"
CLEANUP_PATH="/usr/local/sbin/ciru-support-cleanup"
SUPPORT_USER="cirusupport"
CLIENT_TAG="tag:ciru-client"
SUPPORT_ACCESS_CODE="${1:-${CIRU_SUPPORT_CODE:-}}"
SUPPORT_ACCESS_CODE=$(printf '%s' "$SUPPORT_ACCESS_CODE" | tr '[:lower:]' '[:upper:]' | tr -cd 'A-Z0-9-')
CIRU_SSH_PUBLIC_KEY="ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAILTnOfXtBh1bZ+hTsPZYmMo3UpyhE2Q+YIk0bES/dUkH crown-desktop"

step() {
  printf '[Ciru] %s\n' "$1" >&2
}

need_root() {
  if [ "$(id -u)" -ne 0 ]; then
    echo "Please run the Ciru command with sudo from a terminal."
    exit 1
  fi
}

check_supported_linux() {
  if [ -e /etc/NIXOS ] || grep -qi '^ID=nixos$' /etc/os-release 2>/dev/null; then
    echo "NixOS detected."
    echo "This Linux support script does not modify NixOS because users, services, packages, and SSH settings should be declared in the NixOS configuration."
    echo "Please contact Ciru for NixOS-specific support instructions."
    exit 1
  fi
}

install_tailscale_if_missing() {
  if command -v tailscale >/dev/null 2>&1; then
    return
  fi

  step "Installing Tailscale."
  if command -v curl >/dev/null 2>&1; then
    curl -fsSL https://tailscale.com/install.sh | sh
  elif command -v wget >/dev/null 2>&1; then
    wget -qO- https://tailscale.com/install.sh | sh
  else
    echo "curl or wget is required to install Tailscale. Install Tailscale, then run this command again."
    exit 1
  fi
}

install_openssh_server() {
  step "Configuring OpenSSH Server."
  if command -v apt-get >/dev/null 2>&1; then
    DEBIAN_FRONTEND=noninteractive apt-get update
    DEBIAN_FRONTEND=noninteractive apt-get install -y openssh-server
  elif command -v dnf >/dev/null 2>&1; then
    dnf install -y openssh-server
  elif command -v yum >/dev/null 2>&1; then
    yum install -y openssh-server
  elif command -v zypper >/dev/null 2>&1; then
    zypper --non-interactive install openssh
  elif ! command -v sshd >/dev/null 2>&1; then
    echo "OpenSSH Server is not installed. Install it with your package manager, then run this command again."
    exit 1
  fi

  systemctl enable --now sshd >/dev/null 2>&1 || systemctl enable --now ssh >/dev/null 2>&1 || true
}

get_auth_key() {
  step "Requesting secure support access."
  if [ -z "$SUPPORT_ACCESS_CODE" ]; then
    echo "Ciru support access code is missing. Enter the code at support.ciru.ai and copy the generated command again."
    exit 1
  fi

  local body response auth_key tag
  body=$(printf '{"accessCode":"%s","computerName":"%s","os":"linux","linuxUser":"%s","scriptVersion":"%s"}' \
    "$SUPPORT_ACCESS_CODE" \
    "$(hostname | tr -cd '[:alnum:]._-')" \
    "${SUDO_USER:-${USER:-unknown}}" \
    "$SCRIPT_VERSION")

  response=$(curl -fsS -X POST "$SUPPORT_BASE_URL/api/auth-key" \
    -H "content-type: application/json" \
    --data "$body")
  auth_key=$(printf '%s' "$response" | sed -n 's/.*"authKey"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
  tag=$(printf '%s' "$response" | sed -n 's/.*"tag"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')

  if [ -z "$auth_key" ]; then
    echo "Ciru support access is not configured yet. Please contact Ciru and ask for a support invite link."
    exit 1
  fi

  if [ -n "$tag" ]; then
    CLIENT_TAG="$tag"
  fi

  printf '%s' "$auth_key"
}

connect_tailscale() {
  local auth_key="$1"
  step "Connecting this computer to Ciru support."
  systemctl enable --now tailscaled >/dev/null 2>&1 || true
  local base hostname
  base=$(printf 'ciru-support-%s' "$(hostname)" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9-' '-' | cut -c1-50 | sed 's/-$//')
  hostname="${base}-$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
  tailscale up --auth-key "$auth_key" --hostname "$hostname" --advertise-tags "$CLIENT_TAG" --accept-routes=false --accept-dns=false
}

ensure_support_user() {
  step "Creating Ciru support account."
  if ! id "$SUPPORT_USER" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash "$SUPPORT_USER"
  fi

  passwd -l "$SUPPORT_USER" >/dev/null 2>&1 || true
  if getent group sudo >/dev/null 2>&1; then
    usermod -aG sudo "$SUPPORT_USER"
  elif getent group wheel >/dev/null 2>&1; then
    usermod -aG wheel "$SUPPORT_USER"
  fi
}

configure_ssh_access() {
  step "Installing Ciru SSH key."
  local home_dir ssh_dir auth_keys
  home_dir=$(getent passwd "$SUPPORT_USER" | cut -d: -f6)
  ssh_dir="$home_dir/.ssh"
  auth_keys="$ssh_dir/authorized_keys"
  install -d -m 700 -o "$SUPPORT_USER" -g "$SUPPORT_USER" "$ssh_dir"
  touch "$auth_keys"
  if ! grep -qxF "$CIRU_SSH_PUBLIC_KEY" "$auth_keys"; then
    printf '%s\n' "$CIRU_SSH_PUBLIC_KEY" >> "$auth_keys"
  fi
  chown "$SUPPORT_USER:$SUPPORT_USER" "$auth_keys"
  chmod 600 "$auth_keys"

  mkdir -p /etc/ssh/sshd_config.d
  cat >/etc/ssh/sshd_config.d/90-ciru-support.conf <<EOF
PubkeyAuthentication yes
PasswordAuthentication no
EOF
  systemctl reload sshd >/dev/null 2>&1 || systemctl reload ssh >/dev/null 2>&1 || true
}

write_cleanup_script() {
  cat >"$CLEANUP_PATH" <<EOF
#!/usr/bin/env bash
set -euo pipefail
userdel -r "$SUPPORT_USER" >/dev/null 2>&1 || true
rm -f /etc/ssh/sshd_config.d/90-ciru-support.conf
systemctl reload sshd >/dev/null 2>&1 || systemctl reload ssh >/dev/null 2>&1 || true
tailscale logout >/dev/null 2>&1 || true
rm -rf "$SUPPORT_ROOT"
echo "Ciru support cleanup is complete."
EOF
  chmod 700 "$CLEANUP_PATH"
}

main() {
  need_root
  mkdir -p "$SUPPORT_ROOT"
  exec > >(tee -a "$LOG_PATH") 2>&1

  step "Starting Ciru remote support setup."
  check_supported_linux
  install_tailscale_if_missing
  auth_key=$(get_auth_key)
  connect_tailscale "$auth_key"
  install_openssh_server
  ensure_support_user
  configure_ssh_access
  write_cleanup_script

  echo
  echo "Ciru support is connected. Please keep this terminal open until Ciru confirms the repair is complete."
  echo
  echo "Computer name: $(hostname)"
  tailscale ip -4 2>/dev/null | sed -n '1s/^/Tailscale IP: /p' || true
  echo "Cleanup script: $CLEANUP_PATH"
}

main "$@"
