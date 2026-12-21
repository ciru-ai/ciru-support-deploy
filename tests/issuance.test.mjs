import test from 'node:test';
import assert from 'node:assert/strict';
import { Readable } from 'node:stream';
import { execFileSync } from 'node:child_process';
import handler from '../api/auth-key.js';
import { onRequestPost } from '../functions/api/auth-key.js';

const env = {
  SUPPORT_INVITE_SECRET: 'ab'.repeat(32),
  SUPPORT_ACCESS_CODES: 'TEST-1234-Q4, TEST-4567-R5',
  TAILSCALE_OAUTH_CLIENT_ID: 'test-id', TAILSCALE_OAUTH_CLIENT_SECRET: 'fake-secret',
  TAILSCALE_AUTH_KEY_EXPIRY_SECONDS: '1200', TAILSCALE_CLIENT_TAG: 'tag:ciru-client',
  TAILSCALE_TAILNET: '-'
};
const now = Date.now;
const issue = (options = {}) => execFileSync(process.execPath, ['scripts/issue-invite.mjs'], {
  env: {...env, ...options}, encoding:'utf8', stdio:'pipe'
}).trim();
let calls;
test.beforeEach(t => {
  Object.assign(process.env, env);
  calls=[];
  t.mock.method(globalThis, 'fetch', async (url, options) => {
    calls.push({url, options});
    if (url.endsWith('/oauth/token')) return Response.json({access_token:'fixture'});
    return Response.json({key:'tskey-auth-example'});
  });
});
async function vercel(body,parsed=false) {
  const req=Object.assign(Readable.from([JSON.stringify(body)]), {method:'POST'});
  if(parsed) req.body=body;
  const headers={};
  const res={setHeader(k,v){headers[k]=v}, end(v){this.data=JSON.parse(v)}};
  await handler(req,res);
  assert.equal(headers['cache-control'],'no-store');
  return {status:res.statusCode,data:res.data};
}
async function pages(body) {
  const res=await onRequestPost({request:new Request('https://test.invalid',{method:'POST',body:JSON.stringify(body)}),env});
  assert.equal(res.headers.get('cache-control'),'no-store');
  return {status:res.status,data:await res.json()};
}
test('operator cannot request a malformed or out-of-range invite duration', () => {
  for (const days of ['0', '31', '2.5', '7days']) {
    assert.throws(() => issue({SUPPORT_INVITE_DAYS:days}), /SUPPORT_INVITE_DAYS/);
  }
});

for (const exchange of [vercel,pages]) {
  test(exchange.name+' accepts a 30-day invite through day 29 and rejects it at expiry', async t => {
    const before = Math.floor(now() / 1000);
    const accessCode = issue({SUPPORT_INVITE_DAYS:'30'});
    const expiry = Number.parseInt(accessCode.slice(0,8),16);
    assert.ok(expiry >= before + 2592000 && expiry <= Math.floor(now()/1000) + 2592000);
    const payload = {os:'linux',supportMode:'ongoing',accessCode};
    assert.equal((await exchange(payload)).status,200);
    t.mock.method(Date, 'now', () => (expiry - 1) * 1000);
    const result = await exchange(payload);
    assert.equal(result.status,200);
    assert.equal(result.data.expiresInSeconds,1200);
    assert.equal(result.data.supportMode,'ongoing');
    Date.now.mock.mockImplementation(() => expiry * 1000);
    assert.equal((await exchange(payload)).status,403);
    assert.equal(calls.length,4);
  });
  test(exchange.name+' ongoing Linux enrollment creates a durable node with a single-use key', async () => {
    const result = await exchange({os:'linux', supportMode:'ongoing', accessCode:issue()});
    assert.equal(result.status,200);
    const body = JSON.parse(calls[1].options.body);
    assert.deepEqual(body.capabilities.devices.create,{reusable:false,ephemeral:false,preauthorized:true,tags:['tag:ciru-client']});
    assert.equal(body.expirySeconds,1200);
    assert.equal(result.data.supportMode,'ongoing');
  });
  test(exchange.name+' leaves earlier Linux installers on the ephemeral one-use flow',async () => {
    const accessCode=issue();
    assert.notEqual(accessCode,issue());
    const result=await exchange({accessCode:accessCode.toLowerCase(),computerName:'my_ubuntu.example',os:'linux'});
    assert.equal(result.status,200);
    assert.equal(result.data.authKey,'tskey-auth-example');
    assert.equal(result.data.expiresInSeconds,1200);
    assert.equal(calls.length,2);
    assert.equal(calls[0].options.body.get('scope'),'auth_keys');
    assert.equal(calls[1].options.headers.authorization,'Bearer fixture');
    const body=JSON.parse(calls[1].options.body);
    assert.deepEqual(body.capabilities.devices.create,{reusable:false,ephemeral:true,preauthorized:true,tags:['tag:ciru-client']});
    assert.equal(body.expirySeconds,1200);
    assert.match(body.description,/^[a-zA-Z0-9 -]{1,50}$/);
  });
  test(exchange.name+' rejects tampered, expired, missing and malformed codes before OAuth',async t => {
    const accessCode=issue();
    for (const body of [null, {}, {accessCode:['TEST-1234-Q4']},{accessCode:accessCode.slice(0,-1)+(accessCode.endsWith('A')?'B':'A')}]) {
      assert.equal((await exchange(body)).status,403);
    }
    t.mock.method(Date,'now',()=>now()+31*60*1000);
    assert.equal((await exchange({accessCode})).status,403);
    assert.equal(calls.length,0);
  });
  test(exchange.name+' continues to accept configured codes, even with an ephemeral invite secret',async () => {
    assert.equal((await exchange({accessCode:'test-4567-r5'})).status,200);
  });
  test(exchange.name+' hides OAuth errors and handles provider outages',async () => {
    for(const error of [()=>new Response('sensitive provider detail',{status:400}),()=>{throw Error('sensitive provider detail')}]) {
      fetch.mock.mockImplementation(error);
      const result=await exchange({accessCode:'TEST-1234-Q4'});
      assert.equal(result.status,502);
      assert.doesNotMatch(JSON.stringify(result.data),/sensitive/);
    }
  });
}
test('Vercel accepts already parsed bodies even if the input stream was consumed', async () => {
  const req=Object.assign(Readable.from([]),{method:'POST',body:{accessCode:'TEST-1234-Q4'}});
  const res={setHeader(){},end(){}};
  await handler(req,res);
  assert.equal(res.statusCode,200);
});
test('fail closed on missing config and inappropriate expiry',async () => {
  process.env.TAILSCALE_AUTH_KEY_EXPIRY_SECONDS='-1';
  assert.equal((await vercel({accessCode:'TEST-1234-Q4'})).status,503);
  assert.equal(calls.length,0);
});
