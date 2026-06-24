const DEFAULT_TAG = "tag:ciru-client";
const DEFAULT_EXPIRY_SECONDS = 1200;

function normalizeAccessCode(value) {
  return String(value || "")
    .trim()
    .toUpperCase()
    .replace(/[^A-Z0-9-]/g, "");
}

function parseAccessCodes(value) {
  return String(value || "")
    .split(/[\s,]+/)
    .map(normalizeAccessCode)
    .filter(Boolean);
}

function hasValidAccessCode(providedCode, configuredCodes) {
  const normalizedCode = normalizeAccessCode(providedCode);
  return Boolean(normalizedCode) && configuredCodes.includes(normalizedCode);
}

function jsonResponse(body, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      "cache-control": "no-store",
    },
  });
}

async function readJson(request) {
  try {
    return await request.json();
  } catch {
    return {};
  }
}

export async function onRequestPost({ request, env }) {
  const payload = await readJson(request);
  const accessCodes = parseAccessCodes(env.SUPPORT_ACCESS_CODES || env.CIRU_SUPPORT_ACCESS_CODES);
  if (!accessCodes.length) {
    return jsonResponse({ error: "Support access codes are not configured." }, 503);
  }

  if (!hasValidAccessCode(payload.accessCode, accessCodes)) {
    return jsonResponse({ error: "Invalid or expired support access code." }, 403);
  }

  const clientId = env.TAILSCALE_OAUTH_CLIENT_ID;
  const clientSecret = env.TAILSCALE_OAUTH_CLIENT_SECRET;
  const tailnet = env.TAILSCALE_TAILNET || "-";
  const tag = env.TAILSCALE_CLIENT_TAG || DEFAULT_TAG;
  const expirySeconds = Number(env.TAILSCALE_AUTH_KEY_EXPIRY_SECONDS || DEFAULT_EXPIRY_SECONDS);

  if (!clientId || !clientSecret) {
    return jsonResponse({ error: "Tailscale OAuth credentials are not configured." }, 503);
  }

  const descriptionHost = String(payload.computerName || `${payload.os || "unknown"}-client`)
    .replace(/[^a-zA-Z0-9 ._-]/g, "-")
    .slice(0, 48);
  const description = `Ciru support ${descriptionHost} ${Date.now()}`;

  const tokenBody = new URLSearchParams({
    client_id: clientId,
    client_secret: clientSecret,
    scope: "auth_keys",
    tags: tag,
  });

  const tokenResponse = await fetch("https://api.tailscale.com/api/v2/oauth/token", {
    method: "POST",
    headers: { "content-type": "application/x-www-form-urlencoded" },
    body: tokenBody,
  });

  if (!tokenResponse.ok) {
    const detail = await tokenResponse.text();
    return jsonResponse({ error: "Unable to request Tailscale access token.", detail }, 502);
  }

  const token = await tokenResponse.json();
  const keyResponse = await fetch(`https://api.tailscale.com/api/v2/tailnet/${encodeURIComponent(tailnet)}/keys`, {
    method: "POST",
    headers: {
      "authorization": `Bearer ${token.access_token}`,
      "content-type": "application/json",
    },
    body: JSON.stringify({
      capabilities: {
        devices: {
          create: {
            reusable: false,
            ephemeral: false,
            preauthorized: true,
            tags: [tag],
          },
        },
      },
      expirySeconds,
      description,
    }),
  });

  if (!keyResponse.ok) {
    const detail = await keyResponse.text();
    return jsonResponse({ error: "Unable to create Tailscale auth key.", detail }, 502);
  }

  const key = await keyResponse.json();
  if (!key.key) {
    return jsonResponse({ error: "Tailscale did not return an auth key." }, 502);
  }

  return jsonResponse({
    authKey: key.key,
    tag,
    expiresInSeconds: expirySeconds,
  });
}

export async function onRequestGet() {
  return jsonResponse({ error: "Use POST." }, 405);
}
