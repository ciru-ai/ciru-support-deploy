#!/usr/bin/env bash
set -euo pipefail

SCRIPT_VERSION="0.1.0"
SUPPORT_BASE_URL="https://ciru-support-deploy.vercel.app"
SUPPORT_ROOT="/Library/Application Support/CiruSupport"
LOG_PATH="/Library/Logs/CiruSupport.log"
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
    echo "Please run the Ciru command with sudo from Terminal."
    exit 1
  fi
}

tailscale_bin() {
  if command -v tailscale >/dev/null 2>&1; then
    command -v tailscale
    return
  fi

  if [ -x "/Applications/Tailscale.app/Contents/MacOS/Tailscale" ]; then
    printf '%s\n' "/Applications/Tailscale.app/Contents/MacOS/Tailscale"
    return
  fi

  return 1
}

install_tailscale_if_missing() {
  if tailscale_bin >/dev/null 2>&1; then
    return
  fi

  if command -v brew >/dev/null 2>&1; then
    step "Installing Tailscale."
    sudo -u "${SUDO_USER:-$(logname)}" brew install --cask tailscale
  else
    echo "Tailscale is not installed. Install Tailscale from https://tailscale.com/download/mac, open it once, then run this command again."
    exit 1
  fi
}

get_auth_key() {
  step "Requesting secure support access."
  if [ -z "$SUPPORT_ACCESS_CODE" ]; then
    echo "Ciru support access code is missing. Enter the code at support.ciru.ai and copy the generated command again."
    exit 1
  fi

  local body response auth_key tag
  body=$(printf '{"accessCode":"%s","computerName":"%s","os":"macos","macUser":"%s","scriptVersion":"%s"}' \
    "$SUPPORT_ACCESS_CODE" \
    "$(scutil --get ComputerName | tr -cd '[:alnum:]._-')" \
    "${SUDO_USER:-unknown}" \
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
  local tailscale_path base hostname
  tailscale_path=$(tailscale_bin)
  step "Connecting this Mac to Ciru support."
  base=$(printf 'ciru-support-%s' "$(scutil --get LocalHostName 2>/dev/null || hostname)" | tr '[:upper:]' '[:lower:]' | tr -cs 'a-z0-9-' '-' | cut -c1-50 | sed 's/-$//')
  hostname="${base}-$(od -An -N3 -tx1 /dev/urandom | tr -d ' \n')"
  "$tailscale_path" up --auth-key "$auth_key" --hostname "$hostname" --advertise-tags "$CLIENT_TAG" --accept-routes=false --accept-dns=false
}

ensure_support_user() {
  step "Creating Ciru support account."
  if id "$SUPPORT_USER" >/dev/null 2>&1; then
    return
  fi

  local password
  password=$(openssl rand -base64 32 | tr -d '=+/' | cut -c1-32)
  sysadminctl -addUser "$SUPPORT_USER" -fullName "Ciru Support" -password "$password" -admin >/dev/null
  dscl . create "/Users/$SUPPORT_USER" IsHidden 1
}

configure_ssh_access() {
  step "Configuring Remote Login."
  systemsetup -setremotelogin on >/dev/null

  local home_dir ssh_dir auth_keys
  home_dir=$(dscl . -read "/Users/$SUPPORT_USER" NFSHomeDirectory | awk '{print $2}')
  ssh_dir="$home_dir/.ssh"
  auth_keys="$ssh_dir/authorized_keys"
  install -d -m 700 -o "$SUPPORT_USER" -g staff "$ssh_dir"
  touch "$auth_keys"
  if ! grep -qxF "$CIRU_SSH_PUBLIC_KEY" "$auth_keys"; then
    printf '%s\n' "$CIRU_SSH_PUBLIC_KEY" >> "$auth_keys"
  fi
  chown "$SUPPORT_USER:staff" "$auth_keys"
  chmod 600 "$auth_keys"
}

write_cleanup_script() {
  cat >"$CLEANUP_PATH" <<EOF
#!/usr/bin/env bash
set -euo pipefail
sysadminctl -deleteUser "$SUPPORT_USER" >/dev/null 2>&1 || true
tailscale logout >/dev/null 2>&1 || "/Applications/Tailscale.app/Contents/MacOS/Tailscale" logout >/dev/null 2>&1 || true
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
  install_tailscale_if_missing
  auth_key=$(get_auth_key)
  connect_tailscale "$auth_key"
  ensure_support_user
  configure_ssh_access
  write_cleanup_script

  echo
  echo "Ciru support is connected. Please keep this terminal open until Ciru confirms the repair is complete."
  echo
  echo "Computer name: $(scutil --get ComputerName)"
  "$(tailscale_bin)" ip -4 2>/dev/null | sed -n '1s/^/Tailscale IP: /p' || true
  echo "Cleanup script: $CLEANUP_PATH"
}

main "$@"
