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

function sendJson(response, status, body) {
  response.statusCode = status;
  response.setHeader("content-type", "application/json; charset=utf-8");
  response.setHeader("cache-control", "no-store");
  response.end(JSON.stringify(body));
}

function readBody(request) {
  return new Promise((resolve) => {
    let body = "";
    request.on("data", (chunk) => {
      body += chunk;
    });
    request.on("end", () => {
      if (!body) {
        resolve({});
        return;
      }

      try {
        resolve(JSON.parse(body));
      } catch {
        resolve({});
      }
    });
  });
}

export default async function handler(request, response) {
  if (request.method !== "POST") {
    sendJson(response, 405, { error: "Use POST." });
    return;
  }

  const payload = await readBody(request);
  const accessCodes = parseAccessCodes(process.env.SUPPORT_ACCESS_CODES || process.env.CIRU_SUPPORT_ACCESS_CODES);
  if (!accessCodes.length) {
    sendJson(response, 503, { error: "Support access codes are not configured." });
    return;
  }

  if (!hasValidAccessCode(payload.accessCode, accessCodes)) {
    sendJson(response, 403, { error: "Invalid or expired support access code." });
    return;
  }

  const clientId = process.env.TAILSCALE_OAUTH_CLIENT_ID;
  const clientSecret = process.env.TAILSCALE_OAUTH_CLIENT_SECRET;
  const tailnet = process.env.TAILSCALE_TAILNET || "-";
  const tag = process.env.TAILSCALE_CLIENT_TAG || DEFAULT_TAG;
  const expirySeconds = Number(process.env.TAILSCALE_AUTH_KEY_EXPIRY_SECONDS || DEFAULT_EXPIRY_SECONDS);

  if (!clientId || !clientSecret) {
    sendJson(response, 503, { error: "Tailscale OAuth credentials are not configured." });
    return;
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
    sendJson(response, 502, { error: "Unable to request Tailscale access token.", detail });
    return;
  }

  const token = await tokenResponse.json();
  const keyResponse = await fetch(`https://api.tailscale.com/api/v2/tailnet/${encodeURIComponent(tailnet)}/keys`, {
    method: "POST",
    headers: {
      authorization: `Bearer ${token.access_token}`,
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
    sendJson(response, 502, { error: "Unable to create Tailscale auth key.", detail });
    return;
  }

  const key = await keyResponse.json();
  if (!key.key) {
    sendJson(response, 502, { error: "Tailscale did not return an auth key." });
    return;
  }

  sendJson(response, 200, {
    authKey: key.key,
    tag,
    expiresInSeconds: expirySeconds,
  });
}
