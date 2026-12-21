# Ciru Remote Support

The Vite site at https://support.ciru.ai serves installers from `public/`. Keep the root copies identical. The Vercel handler in `api/auth-key.js` and the alternate Cloudflare Pages adapter in `functions/api/auth-key.js` use the same key exchange in `lib/`.

## Issue an invite

On Ciru, from the deployment repository, run `npm run --silent support:code`. The helper uses the operator's SOPS identity to read `~/.config/ciru-support/invites.json` and prints a 30-minute code. Send the code privately to the intended customer when ready. Anyone with it can request new device keys until it expires. An invite is retryable. Each Tailscale auth key is single-use and has a separate lifetime (20 minutes by default). Neither expiration disconnects an active session.

The signing secret is a 32-byte random value encoded as 64 hexadecimal characters. The encrypted JSON has one field named `secret`. The matching sensitive production variable is `SUPPORT_INVITE_SECRET`. Use a fresh secret and redeploy to invalidate the signed codes on the live domain. Check older deployment aliases and their access controls during rotation. Keep the signing secret, API credentials, support codes and returned keys out of source, tickets, logs and builds.

Existing `SUPPORT_ACCESS_CODES` values are also accepted. They stay valid until removed and redeployed. `npm run --silent support:legacy-code` only generates a candidate for that list. It does not activate it.

## Attended Ubuntu session

1. Ask the customer to select **Linux** at https://support.ciru.ai and copy the command into Terminal. Ubuntu needs Bash, Python 3, CA certificates, sudo, a writable home directory and outbound network access. Supported CPUs are x86-64 and ARM64. NixOS needs a separate declarative setup.
2. They enter their Ubuntu password locally if prompted, read the notice, type YES, then paste the invite when prompted. The code is hidden. They never need to disclose a password. Ask them to keep the terminal open.
3. Have them send the displayed Tailscale IPv4 address and SHA256 host fingerprint over a trusted channel. Compare the fingerprint before accepting the SSH host key. On Arche, use the dedicated technician identity. The temporary known-hosts file isolates the session from prior devices using the same address.

```bash
read -r -p 'Support IP: ' ip
known=$(mktemp)
ssh -F /dev/null -o IdentitiesOnly=yes -o StrictHostKeyChecking=ask \
  -o ServerAliveInterval=10 -o ServerAliveCountMax=2 \
  -o UserKnownHostsFile="$known" -i "$HOME/.ssh/id_ed25519_ciru_support" "cirusupport@$ip"
rm -f "$known"
```

4. This is a non-admin shell. The customer runs any separately agreed privileged operations locally. They can end access at any time with Ctrl+C. The two-hour service timers also bound the session. Verify the installer reports cleanup and the session ends. An unclean shutdown, forced kill or disk error can prevent cleanup. Inspect any remaining account, home or session directory with the owner before retrying. Never delete an unverified account.

The script uses a SHA256-pinned official Tailscale package with its own socket and in-memory state. Traffic to the temporary node on TCP 22 goes to a loopback-only SSH listener. It uses a dedicated OpenSSH configuration when available. Otherwise Ubuntu installs `dropbear-bin` and `procps` if needed, which remain installed. The existing SSH configuration, enabled services, DNS, routing preferences and Tailscale login are left alone. The script refuses to repurpose an existing support user, group, home or legacy cleanup path.

## Other clients

The Windows and macOS installers retain their earlier service and administrator setup. Check for any existing Tailscale login and support account before using those flows. Use the same dedicated technician identity and `CiruSupport` on Windows or `cirusupport` on macOS. These installers use manual cleanup. On macOS run `sudo /usr/local/sbin/ciru-support-cleanup`. On Windows use the administrator cleanup script at `C:\ProgramData\CiruSupport\cleanup.ps1`. The separate `/fix` page is the Windows Tailscale repair flow.

## Deployment and checks

Use Node 22+ and a Vite production build, output `dist/`. Configure production on the Ciru Vercel project `ciru-support-deploy`. Include the signing secret or the legacy code list, plus the following variables.

- `TAILSCALE_OAUTH_CLIENT_ID` and `TAILSCALE_OAUTH_CLIENT_SECRET` for an OAuth client scoped to `auth_keys` and `tag:ciru-client`
- `TAILSCALE_TAILNET` (default `-`)
- `TAILSCALE_CLIENT_TAG` (only `tag:ciru-client` is accepted)
- `TAILSCALE_AUTH_KEY_EXPIRY_SECONDS` (default 1200, accepted range 60–3600)

Keep clients isolated from each other and owner devices. Limit inbound support ports to approved technicians in the tailnet policy. Check the active firewall rate limit for `/api/auth-key` separately. The intended policy is 10 requests per IP per 60 seconds. The application does not enforce that limit.

Run `npm ci`, `npm test`, `bash tests/ubuntu.sh` (rootless Podman with Ubuntu 24.04), then `npm run build`. Run the site in a browser, check the Linux copy and code prompts, and use a disposable Ubuntu system for a real issuance, host-key check, login, interruption and reconnect test. Never test on an unsuspecting customer machine.
