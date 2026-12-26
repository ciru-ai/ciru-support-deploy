# Ciru Remote Support

The Vite site at https://support.ciru.ai serves installers from `public/`. Keep the root copies identical. The Vercel handler in `api/auth-key.js` and the alternate Cloudflare Pages adapter in `functions/api/auth-key.js` use the same key exchange in `lib/`.

## Issue an invite

On Ciru, from the deployment repository, run `npm run --silent support:code`. The helper uses the operator's SOPS identity to read `~/.config/ciru-support/invites.json` and prints a 30-minute code by default. For a longer invitation, run `SUPPORT_INVITE_DAYS=30 npm run --silent support:code` with a value from 1 to 30 days. Each invitation keeps its original expiration time. Send the code privately to the intended customer when ready. Anyone with it can request new device keys until it expires. An invite is retryable. Each Tailscale auth key is single-use and has a separate lifetime (20 minutes by default). Neither expiration disconnects an active session.

The signing secret is a 32-byte random value encoded as 64 hexadecimal characters. The encrypted JSON has one field named `secret`. The matching sensitive production variable is `SUPPORT_INVITE_SECRET`. Use a fresh secret and redeploy to invalidate the signed codes on the live domain. Check older deployment aliases and their access controls during rotation. Keep the signing secret, API credentials, support codes and returned keys out of source, tickets, logs and builds.

Existing `SUPPORT_ACCESS_CODES` values are also accepted. They stay valid until removed and redeployed. `npm run --silent support:legacy-code` only generates a candidate for that list. It does not activate it.

## Ongoing Ubuntu access

1. Ask the customer to select **Linux** at https://support.ciru.ai and copy the command into Terminal. Ubuntu needs systemd, Bash, Python 3, CA certificates, sudo, a writable home directory and outbound network access. Supported CPUs are x86-64 and ARM64. NixOS needs a separate declarative setup.
2. They enter their Ubuntu password locally if prompted. Before accepting, they should understand that Ciru gets administrator access to the whole computer and can reconnect without another prompt after Terminal closes and across reboots. If they agree, they type YES and paste the invite at the hidden prompt. They can close Terminal once setup finishes.
3. Have them send the displayed Tailscale IPv4 address and SHA256 host fingerprint over a trusted channel. Compare the fingerprint before accepting the SSH host key. On Arche, use the dedicated technician identity. Keep a dedicated known-hosts entry for this computer. A reboot should retain the IP and host fingerprint. Stop and confirm with the owner if either changes.

```bash
read -r -p 'Support IP: ' ip
known="$HOME/.ssh/ciru-support-known-hosts"
ssh -F /dev/null -o IdentitiesOnly=yes -o StrictHostKeyChecking=ask \
  -o ServerAliveInterval=10 -o ServerAliveCountMax=2 \
  -o UserKnownHostsFile="$known" -i "$HOME/.ssh/id_ed25519_ciru_support" "cirusupport@$ip"
```

4. The account is an administrator. Run privileged commands with `sudo`, which does not ask for a password. Use `sudo ciru-support status` on their computer to check access and recover the IP and fingerprint.
5. The customer can revoke access at any time by running `sudo ciru-support remove`. This closes active connections, stops and disables the support services, attempts to log out the support node, removes the administrator rule and the account, and deletes Ciru's private service files and management command. The home folder is preserved under a root-only `/home/ciru-support-files.*` directory. Any tools installed with apt stay installed. If the network was offline, check for a stale device record in the tailnet. Do not delete an unrelated device.

### How it works

Administrator access comes from one rule in `/etc/sudoers.d/ciru`. The account has no password, so adding it to the `sudo` group would not be enough. The installer runs a `sudo` command as the support account and undoes the setup if that fails. Keep this access level unless JC asks to change it.

Installations made from December 21 to 26, 2026 (installer 0.3.0) have no administrator rule. The owner can add it with one command.

```bash
echo 'cirusupport ALL=(ALL) NOPASSWD:ALL' | sudo tee /etc/sudoers.d/ciru
```

The older `sudo ciru-support remove` still ends all access but leaves this inactive rule file behind.

The Ubuntu installer requests `supportMode=ongoing` only after the customer accepts the notice. It requires confirmation of that mode in the response. Previous Linux installers retain their temporary behavior. Existing installations are never silently converted. A fresh installation refuses to repurpose an existing user, group, home, support command or service.

The systemd units are `ciru-support.service` and `ciru-support-ssh.service`. The first runs the pinned Tailscale client with separate local device state, a private socket and no DNS or route changes. Enrollment uses a one-time key that is deleted after use. The client keeps the tagged device identity across restarts, with no Ciru session timeout. Tailnet administrators can still revoke the node or change device policy. See [Tailscale key expiry](https://tailscale.com/docs/features/access-control/key-expiry) and [Serve after restart](https://tailscale.com/docs/reference/tailscale-cli/serve).

The second service runs a private loopback SSH listener for the support account. A read-only mount supplies the technician key only in this service. The existing system SSH configuration and Tailscale login are left alone. If OpenSSH Server is unavailable, Ubuntu installs `dropbear-bin` and `procps` as needed. After an interrupted install, inspect any remaining Ciru services and account with the owner before retrying.

## Other clients

The Windows and macOS installers retain their earlier service and administrator setup. Check for any existing Tailscale login and support account before using those flows. Use the same dedicated technician identity and `CiruSupport` on Windows or `cirusupport` on macOS. These installers use manual cleanup. On macOS run `sudo /usr/local/sbin/ciru-support-cleanup`. On Windows use the administrator cleanup script at `C:\ProgramData\CiruSupport\cleanup.ps1`. The separate `/fix` page is the Windows Tailscale repair flow.

## Deployment and checks

Use Node 22+ and a Vite production build, output `dist/`. Configure production on the Ciru Vercel project `ciru-support-deploy`. Include the signing secret or the legacy code list, plus the following variables.

- `TAILSCALE_OAUTH_CLIENT_ID` and `TAILSCALE_OAUTH_CLIENT_SECRET` for an OAuth client scoped to `auth_keys` and `tag:ciru-client`
- `TAILSCALE_TAILNET` (default `-`)
- `TAILSCALE_CLIENT_TAG` (only `tag:ciru-client` is accepted)
- `TAILSCALE_AUTH_KEY_EXPIRY_SECONDS` (default 1200, accepted range 60–3600)

Keep clients isolated from each other and owner devices. Limit inbound support ports to approved technicians in the tailnet policy. Check the active firewall rate limit for `/api/auth-key` separately. The intended policy is 10 requests per IP per 60 seconds. The application does not enforce that limit.

Run `npm ci`, `npm test`, `bash tests/ubuntu.sh` (rootless Podman with Ubuntu 24.04), then `npm run build`. Run the site in a browser, check the Linux copy and code prompts, and use a disposable Ubuntu system for a real issuance, host-key check, login, reboot, repeat login and removal test. Run `sudo -n id -un` over the support connection and expect `root`. Confirm an active session ends and reconnection fails. Never test on an unsuspecting customer machine.
