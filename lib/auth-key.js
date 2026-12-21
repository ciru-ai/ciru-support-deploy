import { configured, validInvite } from './invites.js';

function normalize(value) {
  return typeof value === 'string' ? value.trim().toUpperCase().replace(/[^A-Z0-9-]/g, '') : '';
}

const failure = (status, error) => ({ status, body: { error } });

export async function exchange(payload, env) {
  const legacy = (env.SUPPORT_ACCESS_CODES || env.CIRU_SUPPORT_ACCESS_CODES || '')
    .split(/[\s,]+/).map(normalize).filter(Boolean);
  const secret = env.SUPPORT_INVITE_SECRET;
  if (!legacy.length && !configured(secret)) return failure(503, 'Support codes are not configured.');
  const code = normalize(payload?.accessCode);
  if (!code || (!legacy.includes(code) && !await validInvite(code, secret))) {
    return failure(403, 'Invalid or expired support access code.');
  }

  const clientId = env.TAILSCALE_OAUTH_CLIENT_ID;
  const clientSecret = env.TAILSCALE_OAUTH_CLIENT_SECRET;
  const tag = env.TAILSCALE_CLIENT_TAG || 'tag:ciru-client';
  const tailnet = env.TAILSCALE_TAILNET || '-';
  const expirySeconds = Number(env.TAILSCALE_AUTH_KEY_EXPIRY_SECONDS || 1200);
  if (!clientId || !clientSecret || tag !== 'tag:ciru-client' ||
      !Number.isInteger(expirySeconds) || expirySeconds < 60 || expirySeconds > 3600) {
    return failure(503, 'Check the support key configuration.');
  }

  const tokenBody = new URLSearchParams({
    client_id: clientId, client_secret: clientSecret, scope: 'auth_keys', tags: tag
  });
  const linux = payload.os === 'linux';
  const ongoing = linux && payload.supportMode === 'ongoing';
  const description = 'Ciru support ' + (linux ? 'Linux' : 'desktop') + ' ' + Date.now();
  const base = 'https://api.tailscale.com/api/v2';
  try {
    const oauth = await fetch(base + '/oauth/token', {
      method: 'POST', signal: AbortSignal.timeout(10000),
      headers: { 'content-type': 'application/x-www-form-urlencoded' }, body: tokenBody
    });
    const token = oauth.ok && (await oauth.json())?.access_token;
    if (!token) return failure(502, 'Unable to authorize support key issuance.');
    const response = await fetch(base + '/tailnet/' + encodeURIComponent(tailnet) + '/keys', {
      method: 'POST', signal: AbortSignal.timeout(10000),
      headers: { authorization: 'Bearer ' + token, 'content-type': 'application/json' },
      body: JSON.stringify({
        capabilities: { devices: { create: {
          reusable: false, ephemeral: linux && !ongoing, preauthorized: true, tags: [tag]
        } } },
        expirySeconds, description
      })
    });
    const authKey = response.ok && (await response.json())?.key;
    if (typeof authKey !== 'string' || !authKey.startsWith('tskey-auth-')) {
      return failure(502, 'Unable to issue the support key.');
    }
    const body = { authKey, tag, expiresInSeconds: expirySeconds };
    if (ongoing) body.supportMode = 'ongoing';
    return { status: 200, body };
  } catch {
    return failure(502, 'The support key provider is unavailable.');
  }
}
