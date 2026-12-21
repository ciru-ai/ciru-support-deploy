#!/usr/bin/env bash
# Run on Ciru. Only the short-lived invitation goes to the operator's terminal.
set -euo pipefail
cd "$(dirname "$0")/.."
export SOPS_AGE_KEY_FILE="${SOPS_AGE_KEY_FILE:-$HOME/.config/sops/age/keys.txt}"
SUPPORT_INVITE_SECRET=$(sops -d --extract '["secret"]' "$HOME/.config/ciru-support/invites.json")
export SUPPORT_INVITE_SECRET
exec node scripts/issue-invite.mjs
