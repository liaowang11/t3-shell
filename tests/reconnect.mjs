// Integration test: run against a disposable stock T3 v0.1.11 environment.
import assert from 'node:assert/strict';
import { spawn } from 'node:child_process';
import { randomUUID } from 'node:crypto';
import net from 'node:net';
import { createInterface } from 'node:readline';
import { fileURLToPath } from 'node:url';

const [origin, threadId] = process.argv.slice(2);
const token = (await Array.fromAsync(process.stdin)).join('').trim();
if (!origin || !threadId || !token) throw new Error('Usage: node tests/reconnect.mjs http://127.0.0.1:PORT THREAD_ID < TOKEN_FILE');
const target = new URL(origin);
assert.equal(target.hostname, '127.0.0.1', 'Use a disposable loopback instance');

// The proxy lets us cut the TCP connection without a graceful detach or a T3 restart.
const sockets = new Set();
function disconnect() { for (const socket of sockets) socket.destroy(); }
const proxy = net.createServer((client) => {
  const upstream = net.connect(Number(target.port), target.hostname);
  for (const [socket, peer] of [[client, upstream], [upstream, client]]) {
    sockets.add(socket);
    socket.on('error', () => peer.destroy());
    socket.on('close', () => { sockets.delete(socket); peer.destroy(); });
  }
  client.pipe(upstream).pipe(client);
});
await new Promise((resolve, reject) => { proxy.once('error', reject); proxy.listen(0, '127.0.0.1', resolve); });
const clientOrigin = `http://127.0.0.1:${proxy.address().port}`;
const helper = spawn(process.execPath, [fileURLToPath(new URL('../dist/helper.mjs', import.meta.url))], {
  stdio: ['pipe', 'pipe', 'inherit'],
});
const pending = new Map();
const events = new Set();
let sequence = 0;
let projection;
let state;
function withDeadline(register, label) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => { cleanup(); reject(new Error(`Timed out: ${label}`)); }, 12_000);
    const cleanup = register((err, value) => {
      clearTimeout(timer);
      if (err) reject(err); else resolve(value);
    });
  });
}
for (const stream of [helper.stdin, helper.stdout]) stream.on('error', error => {
  for (const complete of pending.values()) complete(error);
  pending.clear();
});
createInterface({ input: helper.stdout }).on('line', (line) => {
  const message = JSON.parse(line);
  if (message.event === 'connection') state = message.state;
  if (message.event === 'thread') projection = message.projection;
  if (message.event) for (const check of events) check();
  const complete = pending.get(message.id);
  if (!complete) return;
  pending.delete(message.id);
  complete(message.error ? new Error(message.error) : null, message.result);
});
function request(method, params = {}) {
  const id = ++sequence;
  return withDeadline((complete) => {
    pending.set(id, complete);
    helper.stdin.write(`${JSON.stringify({ id, method, params })}\n`);
    return () => pending.delete(id);
  }, method);
}
function until(predicate, label) {
  if (predicate()) return Promise.resolve();
  return withDeadline((complete) => {
    const check = () => { if (predicate()) { events.delete(check); complete(); } };
    events.add(check);
    return () => events.delete(check);
  }, label);
}

let peer;
async function openPeer() {
  const response = await fetch(`${origin}/api/auth/websocket-ticket/rpc`, {
    method: 'POST', headers: { Authorization: `Bearer ${token}` }, signal: AbortSignal.timeout(5_000),
  });
  assert.equal(response.status, 200);
  const { ticket } = await response.json();
  const url = new URL('/ws', origin);
  url.protocol = 'ws:';
  url.search = new URLSearchParams({ orchestrationProtocol: '2', wsTicket: ticket });
  peer = new WebSocket(url);
  await withDeadline((complete) => {
    peer.addEventListener('open', () => complete(), { once: true });
    peer.addEventListener('error', () => complete(new Error('Second client failed to connect')), { once: true });
    return () => peer.close();
  }, 'second client socket');
}
async function rename(title) {
  const id = `${++sequence}`;
  await withDeadline((complete) => {
    const onMessage = ({ data }) => {
      const frame = JSON.parse(data);
      if (frame._tag !== 'Exit' || frame.requestId !== id) return;
      peer.removeEventListener('message', onMessage);
      complete(frame.exit._tag === 'Success' ? null : new Error('Second client rename failed'));
    };
    peer.addEventListener('message', onMessage);
    peer.send(JSON.stringify({ _tag: 'Request', id, tag: 'orchestration.dispatchCommand', headers: [],
      payload: { type: 'thread.metadata.update', commandId: randomUUID(), threadId, title } }));
    return () => peer.removeEventListener('message', onMessage);
  }, 'second client rename');
}

try {
  await openPeer();
  await request('connect', { url: clientOrigin, token });
  // As T3 Shell opens every thread.
  await request('open', { threadId, keep: true });
  await until(() => projection?.thread.id === threadId, 'initial snapshot');

  disconnect();
  await until(() => state === 'disconnected', 'TCP loss');
  const replayTitle = `Peer edit (replay) ${randomUUID()}`;
  await rename(replayTitle);
  assert.equal((await request('connect', { url: clientOrigin, token })).sync, 'replay');
  await until(() => projection?.thread.title === replayTitle, 'replayed peer edit');
  console.log('Replayed a second client edit after an ungraceful TCP loss.');

  disconnect();
  await until(() => state === 'disconnected', 'second TCP loss');
  const prefix = randomUUID();
  // The stock server replaces snapshots when the missed stream exceeds 128 events.
  for (let i = 0; i <= 128; i++) await rename(`Peer edit ${prefix} ${i}`);
  assert.equal((await request('connect', { url: clientOrigin, token })).sync, 'snapshot');
  await until(() => projection?.thread.title === `Peer edit ${prefix} 128`, 'replacement snapshot');
  console.log('Recovered from a server-selected replacement snapshot after exceeding the replay budget.');
} finally {
  peer?.close();
  disconnect();
  proxy.close();
  helper.stdin.end();
  helper.kill();
}
