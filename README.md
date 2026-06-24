# Ciru Remote Support

This is the first deployable version of the Ciru remote support onboarding flow.

## Files

- `index.html`: public support page with OS-aware client instructions and one copyable command.
- `start.ps1`: Windows 11 bootstrap script served at `/start.ps1`.
- `start-macos.sh`: macOS bootstrap script served at `/start-macos.sh`.
- `start-linux.sh`: Linux bootstrap script served at `/start-linux.sh`.
- `functions/api/auth-key.js`: Cloudflare Pages Function that creates a single-use, short-lived Tailscale auth key.
- `api/auth-key.js`: Vercel Serverless Function for the same auth-key endpoint.
- `_headers`: Cloudflare Pages response headers for the static files and endpoint.
- `vercel.json`: Vercel response headers for the static files and endpoint.

## Before Deploying

1. Confirm the Ciru SSH public key in `start.ps1`, `start-macos.sh`, and `start-linux.sh`.
2. Confirm the tailnet policy has `tag:ciru-client` and only allows owner access to support ports.
3. Create a Tailscale OAuth client with the `auth_keys` scope and permission for `tag:ciru-client`.
4. Configure these Cloudflare Pages environment variables:

```text
TAILSCALE_OAUTH_CLIENT_ID=<oauth-client-id>
TAILSCALE_OAUTH_CLIENT_SECRET=<oauth-client-secret>
TAILSCALE_TAILNET=-                         # or the exact tailnet name
TAILSCALE_CLIENT_TAG=tag:ciru-client
TAILSCALE_AUTH_KEY_EXPIRY_SECONDS=1200
SUPPORT_ACCESS_CODES=<mixed-access-code>    # comma-separated list for rotation
```

Generate support codes with:

```bash
npm run support:code
```

Codes use three shuffled chunks: one easy word, one four-digit number, and one
two-character letter/number mix, such as `SHIP-2375-K8`,
`K7-6328-GUARD`, or `6519-7D-FINDER`. Rotate by adding a new code to
`SUPPORT_ACCESS_CODES`, deploying, then removing the old code after active
sessions finish.

## Tailscale Policy Shape

Use the exact identities for your tailnet, but the policy should keep the client tag isolated:

```json
{
  "tagOwners": {
    "tag:ciru-client": ["autogroup:owner"]
  },
  "acls": [
    {
      "action": "accept",
      "src": ["autogroup:owner"],
      "dst": ["tag:ciru-client:22,3389,5900"]
    }
  ]
}
```

Do not add rules that allow `tag:ciru-client` to initiate connections to owner devices or other clients.

## Deploying To Cloudflare Pages

1. Create a Pages project connected to this repository.
2. Use no build command.
3. Use `/` as the output directory.
4. Add the environment variables above for production.
5. Add the custom domain `support.ciru.ai`.
6. Confirm HTTPS is active before sending the command to a client.
7. Add a Cloudflare WAF or rate-limit rule for `/api/auth-key` before using this publicly. The endpoint creates single-use, short-lived keys, but it is still intentionally reachable by unauthenticated clients.

## Deploying To Vercel

Set the same Tailscale and support-code environment variables in the Vercel project, then deploy the repository root as a static project with the included `api/auth-key.js` serverless function.

The production Vercel Firewall should include a custom rule named
`Rate limit support auth key` for paths starting with `/api/auth-key`: 10
requests per 60 seconds, keyed by IP, with `deny` on excess.

## Technician Flow

After the client runs the command, the terminal window prints the Tailscale IP and computer name.

Connect with:

```powershell
ssh CiruSupport@<tailscale-ip>
```

For macOS and Linux, connect with:

```bash
ssh cirusupport@<tailscale-ip>
```

Run Windows cleanup after support is complete:

```powershell
powershell -ExecutionPolicy Bypass -File C:\ProgramData\CiruSupport\cleanup.ps1
```

Run macOS or Linux cleanup after support is complete:

```bash
sudo /usr/local/sbin/ciru-support-cleanup
```

The cleanup scripts remove the temporary support user, remove the Ciru SSH access changes, log Tailscale out, and remove the Ciru support working directory.

## Client Command

The support page chooses a command from the browser platform/user-agent and also provides manual Windows, macOS, and Linux selectors.

The Linux bootstrap supports mainstream systemd distributions and exits without
changes on NixOS. NixOS requires a separate declarative setup because users,
services, packages, and SSH settings should be managed through the NixOS system
configuration.

Windows:

```powershell
$env:CIRU_SUPPORT_CODE='SHIP-2375-K8'; irm https://support.ciru.ai/start.ps1 | iex
```

macOS:

```bash
curl -fsSL https://support.ciru.ai/start-macos.sh | sudo bash -s -- 'SHIP-2375-K8'
```

Linux:

```bash
curl -fsSL https://support.ciru.ai/start-linux.sh | sudo bash -s -- 'SHIP-2375-K8'
```
