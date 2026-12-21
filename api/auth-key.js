import { exchange } from '../lib/auth-key.js';

async function readJson(request) {
  try {
    let body = request.body;
    if (body === undefined) {
      body = '';
      for await (const part of request) {
        body += part;
        if (body.length > 4096) return null;
      }
    }
    return typeof body === 'string' || Buffer.isBuffer(body) ? JSON.parse(body) : body;
  } catch {
    return null;
  }
}

export default async function handler(request, response) {
  const {status, body} = request.method === 'POST'
    ? await exchange(await readJson(request), process.env)
    : {status:405, body:{error:'Use POST.'}};
  response.statusCode = status;
  response.setHeader('content-type', 'application/json; charset=utf-8');
  response.setHeader('cache-control', 'no-store');
  response.end(JSON.stringify(body));
}
