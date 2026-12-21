import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { execFileSync } from 'node:child_process';
for (const name of ['start-linux.sh','start-macos.sh','start.ps1']) {
  test(name+' is served from the same source and uses the current technician identity',()=>{
    const script=readFileSync('public/'+name,'utf8');
    assert.equal(script,readFileSync(name,'utf8'));
    if(name.endsWith('.sh')) execFileSync('bash',['-n','public/'+name]);
    const publicKey=script.match(/ssh-ed25519 [a-zA-Z0-9+/=]+/)[0];
    const fingerprint=execFileSync('ssh-keygen',['-lf','-'],{input:publicKey+'\n',encoding:'utf8'}).split(' ')[1];
    assert.equal(fingerprint,'SHA256:UNCZ4uHe6lpOuXnZHBV7ZCYFhjoANoNwSfy5C9A9U4Y');
  });
}
