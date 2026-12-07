// Run against a disposable stock T3 server:
// node tests/http-opt-in.mjs http://127.0.0.1:PORT < TOKEN_FILE
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import net from 'node:net';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const target = new URL(process.argv[2]);
assert.equal(target.hostname, '127.0.0.1', 'Use a disposable loopback server');
const token = (await Array.fromAsync(process.stdin)).join('').trim();
assert.ok(token, 'Supply a disposable session token on stdin');

// localhost. resolves to loopback but falls outside the helper's HTTP defaults.
// Keep the proxy local and count connections to verify rejection before exchange.
const sockets = new Set();
let connections = 0;
const proxy = net.createServer((client) => {
  connections++;
  const upstream = net.connect(Number(target.port), target.hostname);
  for (const [socket, peer] of [[client, upstream], [upstream, client]]) {
    sockets.add(socket);
    socket.on('error', () => peer.destroy());
    socket.on('close', () => { sockets.delete(socket); peer.destroy(); });
  }
  client.pipe(upstream).pipe(client);
});
await new Promise((resolve, reject) => {
  proxy.once('error', reject);
  proxy.listen(0, '127.0.0.1', resolve);
});
const url = `http://localhost.:${proxy.address().port}`;
const helper = spawn(process.execPath, [fileURLToPath(new URL('../dist/helper.mjs', import.meta.url))], {
  stdio: ['pipe', 'pipe', 'inherit'],
  timeout: 35_000,
});
const lines = createInterface({ input: helper.stdout })[Symbol.asyncIterator]();
let id = 0;
async function request(method, params = {}) {
  helper.stdin.write(`${JSON.stringify({ id: ++id, method, params })}\n`);
  for (;;) {
    const { done, value } = await lines.next();
    assert.ok(!done, `Helper closed before completing ${method}`);
    const reply = JSON.parse(value);
    if (reply.id === id) return reply;
  }
}

try {
  for (const params of [{ url, token }, { url, token, allowHttp: 'true' }]) {
    assert.match((await request('connect', params)).error, /Use HTTPS/);
  }
  assert.match((await request('connect', { url: `${url}/path`, token, allowHttp: true })).error,
    /must be an HTTP\(S\) origin/);
  assert.equal(connections, 0, 'Rejected requests must not reach the server');

  const optedIn = await request('connect', { url, token, allowHttp: true });
  assert.ok(optedIn.result?.environmentId, optedIn.error);
  assert.ok(connections > 0, 'The opted-in connection must reach the server');
  assert.match((await request('connect', { url, token })).error, /Use HTTPS/);

  const loopback = await request('connect', { url: target.origin, token });
  assert.equal(loopback.result?.environmentId, optedIn.result.environmentId, loopback.error);
  console.log('HTTP requires opt-in for a non-default origin and still works by default on loopback.');
} finally {
  helper.stdin.end();
  helper.kill();
  for (const socket of sockets) socket.destroy();
  proxy.close();
}
