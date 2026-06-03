# Ciru Remote Support

This is the first deployable version of the Ciru remote support onboarding flow.

## Files

- `index.html`: public support page with short client instructions and one copyable command.
- `start.ps1`: Windows 11 bootstrap script served at `/start.ps1`.
- `functions/api/auth-key.js`: Cloudflare Pages Function that creates a single-use, short-lived Tailscale auth key.
- `api/auth-key.js`: Vercel Serverless Function for the same auth-key endpoint.
- `_headers`: Cloudflare Pages response headers for the static files and endpoint.
- `vercel.json`: Vercel response headers for the static files and endpoint.

## Before Deploying

1. Replace `REPLACE_WITH_CIRU_PUBLIC_SSH_KEY` in `start.ps1` with Ciru's real SSH public key.
2. Confirm the tailnet policy has `tag:ciru-client` and only allows owner access to support ports.
3. Create a Tailscale OAuth client with the `auth_keys` scope and permission for `tag:ciru-client`.
4. Configure these Cloudflare Pages environment variables:

```text
TAILSCALE_OAUTH_CLIENT_ID=<oauth-client-id>
TAILSCALE_OAUTH_CLIENT_SECRET=<oauth-client-secret>
TAILSCALE_TAILNET=-                         # or the exact tailnet name
TAILSCALE_CLIENT_TAG=tag:ciru-client
TAILSCALE_AUTH_KEY_EXPIRY_SECONDS=1200
```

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

Set the same Tailscale environment variables in the Vercel project, then deploy the repository root as a static project with the included `api/auth-key.js` serverless function.

## Technician Flow

After the client runs the command, the PowerShell window prints the Tailscale IP and Windows computer name.

Connect with:

```powershell
ssh CiruSupport@<tailscale-ip>
```

Run cleanup after support is complete:

```powershell
powershell -ExecutionPolicy Bypass -File C:\ProgramData\CiruSupport\cleanup.ps1
```

The cleanup script removes the `CiruSupport` user, removes the Ciru SSH key entry, removes the Ciru SSH firewall rule, logs Tailscale out, and removes `C:\ProgramData\CiruSupport`.

## Client Command

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -Command "irm https://support.ciru.ai/start.ps1 | iex"
```
