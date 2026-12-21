import { exchange } from '../../lib/auth-key.js';

const json = (body, status) => Response.json(body, {status, headers:{'cache-control':'no-store'}});

export async function onRequestPost({ request, env }) {
  const {body, status} = await exchange(await request.json().catch(() => null), env);
  return json(body, status);
}

export function onRequestGet() {
  return json({error:'Use POST.'}, 405);
}
