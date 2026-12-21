// Keep the format compatible with the support page and all three installers.
const defaultLifetime = 30 * 60;
const day = 24 * 60 * 60;
const maxDays = 30;
const hex = bytes => Array.from(bytes, b => b.toString(16).padStart(2, '0')).join('').toUpperCase();
const encode = text => new TextEncoder().encode(text);
const now = () => Math.floor(Date.now() / 1000);
export const configured = secret => typeof secret === 'string' && /^[0-9a-f]{64}$/i.test(secret);

async function signature(prefix, secret) {
  const key = await crypto.subtle.importKey('raw', encode(secret), { name:'HMAC', hash:'SHA-256' }, false, ['sign']);
  const mac = await crypto.subtle.sign('HMAC', key, encode('ciru-invite-v1:' + prefix));
  return hex(new Uint8Array(mac).slice(0, 12));
}

export async function issue(secret, days) {
  if (!configured(secret)) throw new Error('Missing or invalid SUPPORT_INVITE_SECRET');
  if (days !== undefined && (!Number.isInteger(days) || days < 1 || days > maxDays)) {
    throw new Error('SUPPORT_INVITE_DAYS must be a whole number from 1 to ' + maxDays);
  }
  const lifetime = days === undefined ? defaultLifetime : days * day;
  const expiry = (now() + lifetime).toString(16).toUpperCase();
  const prefix = expiry + '-' + hex(crypto.getRandomValues(new Uint8Array(4)));
  return prefix + '-' + await signature(prefix, secret);
}

export async function validInvite(code, secret) {
  if (!configured(secret) || !/^[A-F0-9]{8}-[A-F0-9]{8}-[A-F0-9]{24}$/.test(code)) return false;
  const remaining = Number.parseInt(code.slice(0, 8), 16) - now();
  if (remaining <= 0 || remaining > maxDays * day + 60) return false;
  const expected = await signature(code.slice(0, 17), secret);
  const supplied = code.slice(18);
  let diff = 0;
  for (let i = 0; i < expected.length; i++) diff |= expected.charCodeAt(i) ^ supplied.charCodeAt(i);
  return diff === 0;
}
