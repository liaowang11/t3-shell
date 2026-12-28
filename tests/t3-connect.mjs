// The T3 Connect account through the built helper, against a fake sign-in server and relay.
import assert from "node:assert/strict";
import { createHash, generateKeyPairSync } from "node:crypto";
import { chmod, mkdtemp, readdir, readFile, rm, stat, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { startHelper } from "./fixture-server.mjs";
import { startFakeConnect } from "./fake-t3-connect.mjs";

const MACHINES = [{ id: "env-desk", label: "Desk", url: "https://desk.example.invalid/" },
  { id: "env-lab", label: "Lab", url: "https://lab.example.invalid" }, { id: "env-odd", label: "Odd", url: "http://odd.example.invalid" }];

// Run BODY with a fake T3 Connect set up with OPTIONS, a helper and an empty credential directory.
async function scenario(name, options, body) {
  const fake = await startFakeConnect({ machines: MACHINES, ...options });
  const authDir = join(await mkdtemp(join(tmpdir(), "t3-connect-test-")), "auth");
  const file = join(authDir, "t3-connect.json");
  const helpers = [];
  const said = [];
  let child;
  const open = () => {
    const helper = startHelper();
    child = helper.child;
    helpers.push(helper);
    helper.child.stdout.on("data", (chunk) => said.push(String(chunk)));
    return (method, params = {}) => helper.request(`t3-connect-${method}`, { ...fake.settings, authDir, ...params });
  };
  const ask = open();
  const signIn = async (request = ask) => {
    const start = await request("sign-in");
    assert.equal(start.error, undefined, start.error);
    return { start: start.result, end: await request("wait") };
  };
  try {
    await body({ fake, ask, child, open, signIn, authDir, file, saved: async () => JSON.parse(await readFile(file, "utf8")),
      signedIn: () => stat(file).then(() => true, () => false) });
    for (const secret of fake.secrets) assert.ok(!said.join("").includes(secret), "no token or device code reaches Emacs");
    assert.ok(!said.join("").includes("PRIVATE"), "no raw server text reaches Emacs");
    assert.ok(!fake.calls.some((call) => !["GET /v1/environments", "POST /oauth/token", "POST /oauth/device_authorization"].includes(call)),
      `only sign-in and list are called: ${fake.calls}`);
    console.log(name);
  } finally {
    for (const helper of helpers) helper.stop();
    await fake.stop();
    await rm(join(authDir, ".."), { recursive: true });
  }
}

const until = async (test) => { for (let i = 0; i < 200 && !test(); i++) await new Promise((resolve) => setTimeout(resolve, 20)); assert.ok(test()); };
// Hold the next request of KIND at the server until `release` is called.
const holding = (fake, kind) => {
  let release, reached = false;
  const gate = new Promise((resolve) => { release = resolve; });
  fake.hold = async (what) => { if (what === kind) { reached = true; await gate; } };
  return { release: () => { fake.hold = undefined; release(); }, reached: () => until(() => reached) };
};

// This one and the next wait out T3's five seconds, so the others run meanwhile.
const slow = [scenario("Sign in with a code, list the machines, sign out.", { answers: ["authorization_pending", 503, "approved"], interval: 0.05 },
  async ({ fake, ask, signIn, authDir, file, saved, signedIn }) => {
    assert.equal((await ask("machines")).errorCode, "signed-out");
    assert.deepEqual(fake.calls, [], "nothing is asked while signed out");
    const { start, end } = await signIn();
    assert.equal(start.userCode, "WDJB-MJHT");
    assert.equal(start.page, `${fake.issuer}/activate`);
    assert.equal(start.link, `${fake.issuer}/activate?user_code=WDJB-MJHT`);
    assert.equal(start.expiresIn, 600);
    assert.deepEqual(end.result, { identity: "ana@example.invalid", signIn: (await saved()).signIn });
    assert.equal((await stat(file)).mode & 0o777, 0o600);
    assert.equal((await stat(authDir)).mode & 0o777, 0o700);
    assert.deepEqual((await readdir(authDir)).filter((name) => name.endsWith(".tmp")), []);
    assert.ok(fake.secrets.includes((await saved()).accessToken));

    const { result } = await ask("machines");
    assert.equal(result.identity, "ana@example.invalid");
    assert.equal(result.signIn, end.result.signIn);
    assert.deepEqual(result.machines, [
      { id: "env-desk", label: "Desk", url: "https://desk.example.invalid", paired: false, server: null },
      { id: "env-lab", label: "Lab", url: "https://lab.example.invalid", paired: false, server: null },
      // A pairing code must not travel over plain HTTP, whatever the relay says.
      { id: "env-odd", label: "Odd", url: null, paired: false, server: null }]);
    assert.deepEqual((await ask("sign-out")).result, { signedOut: true });
    assert.equal(await signedIn(), false);
    assert.equal((await ask("machines")).errorCode, "signed-out");
    assert.deepEqual((await ask("sign-out")).result, { signedOut: false });
  }),
  scenario("slow_down makes the polls five seconds slower.", { answers: ["slow_down", "approved"] }, async ({ fake, signIn }) => {
    assert.equal((await signIn()).end.error, undefined);
    assert.equal(fake.polls.length, 2);
    assert.ok(fake.polls[1] - fake.polls[0] >= 5_000, `${fake.polls[1] - fake.polls[0]} ms`);
  })];

await scenario("The relay refuses this sign-in where T3's own clients go on, so nothing asks it.", {}, async ({ fake, signIn, saved }) => {
  await signIn();
  const token = (await saved()).accessToken;
  const list = await fetch(`${fake.relay}/v1/environments`, { headers: { authorization: `Bearer ${token}` } });
  assert.equal(list.status, 200);
  const exchange = await fetch(`${fake.relay}/v1/client/dpop-token`, { method: "POST", body: new URLSearchParams({ subject_token: token }) });
  assert.equal(exchange.status, 401);
  fake.calls.length = 0;
});

for (const [answer, code, text] of [["access_denied", "denied", /refused in the browser/], ["expired_token", "expired", /ran out/],
  ["invalid_client", undefined, /did not accept.*invalid_client/]]) {
  await scenario(`A sign-in that ends in ${answer} says so.`, { answers: ["authorization_pending", answer] }, async ({ signIn, signedIn }) => {
    const { end } = await signIn();
    assert.match(end.error, text);
    assert.equal(end.errorCode, code);
    assert.equal(await signedIn(), false);
  });
}

await scenario("A code nobody enters runs out by itself.", { answers: ["authorization_pending"], expiresIn: 0.4 }, async ({ signIn }) => {
  assert.equal((await signIn()).end.errorCode, "expired");
});

await scenario("A cancelled sign-in stores nothing, also when the approval was on its way.", { answers: ["authorization_pending"] },
  async ({ fake, ask, signedIn }) => {
    await ask("sign-in");
    const waiting = ask("wait");
    await until(() => fake.polls.length > 0);
    fake.answers = ["approved"];
    await ask("cancel");
    assert.equal((await waiting).errorCode, "cancelled");
    const polls = fake.polls.length;
    await new Promise((resolve) => setTimeout(resolve, 200));
    assert.ok(fake.polls.length <= polls + 1, "it stops asking");
    assert.equal(await signedIn(), false);
    assert.match((await ask("wait")).error, /No sign-in/);
  });

for (const [what, next] of [["cancelled", "cancel"], ["ended by a sign-out", "sign-out"], ["replaced", undefined]]) {
  await scenario(`A sign-in ${what} before its code is there leaves the next one alone.`, {}, async ({ fake, ask, signIn, signedIn }) => {
    let release;
    const gate = new Promise((resolve) => { release = resolve; });
    let first = true, reached = false;
    fake.hold = async (kind) => { if (kind === "device" && first) { first = false; reached = true; await gate; } };
    const slowOne = ask("sign-in");
    await until(() => reached);
    if (next) assert.equal((await ask(next)).error, undefined);
    const start = await ask("sign-in");
    assert.equal(start.error, undefined);
    release();
    assert.equal((await slowOne).errorCode, "cancelled");
    assert.equal((await ask("wait")).error, undefined);
    assert.ok(await signedIn());
  });
}

await scenario("A sign-in under way does not keep the helper of an Emacs that is gone.", { answers: ["authorization_pending"] }, async ({ fake, ask, child }) => {
  await ask("sign-in");
  void ask("wait").catch(() => {});
  await until(() => fake.polls.length > 0);
  child.stdin.end();
  await until(() => child.exitCode === 0);
});

await scenario("A machine whose address is more than an origin gets no pairing code.",
  { machines: ["https://relay.example.invalid/env/1", "https://ana:pw@desk.example.invalid/", "https://desk.example.invalid/?a=1", "https://desk.example.invalid/"]
    .map((url, index) => ({ id: `env-${index}`, label: "Desk", url })) },
  async ({ ask, signIn }) => {
    await signIn();
    assert.deepEqual((await ask("machines")).result.machines.map(({ url }) => url), [null, null, null, "https://desk.example.invalid"]);
  });

await scenario("Settings are checked before anything is asked.", {}, async ({ fake, ask, signIn }) => {
  assert.match((await ask("sign-in", { clientId: " " })).error, /client id.*discussions\/67603/);
  assert.match((await ask("sign-in", { issuer: "http://sign-in.example.invalid" })).error, /HTTPS/);
  assert.match((await ask("sign-in", { relayUrl: "http://relay.example.invalid" })).error, /HTTPS/);
  assert.match((await ask("sign-in", { relayUrl: "https://relay.example.invalid/path" })).error, /origin|address/);
  assert.deepEqual(fake.calls, []);
  await signIn();
  // What the settings no longer name is no old list to keep.
  assert.equal((await ask("machines", { clientId: "" })).errorCode, "other-settings");
  assert.match((await ask("sign-in", { clientId: "someone-else" })).error, /did not accept.*invalid_client/);
});

await scenario("A sign-in is never sent to another server than the one it was made with.", {}, async ({ fake, ask, signIn, signedIn }) => {
  await signIn();
  fake.calls.length = 0;
  for (const other of [{ relayUrl: "http://127.0.0.1:9" }, { issuer: "http://127.0.0.1:9" }, { clientId: "other" }]) {
    const { error, errorCode } = await ask("machines", other);
    assert.match(error, /settings.*Sign in again/);
    assert.equal(errorCode, "other-settings");
  }
  assert.deepEqual(fake.calls, []);
  assert.equal(await signedIn(), true, "going back to the old settings needs no new sign-in");
});

await scenario("A sign-in that is about to end is renewed, with the new refresh token each time.", { tokenLife: 60 }, async ({ fake, ask, signIn, saved, file }) => {
  await signIn();
  const first = await saved();
  assert.equal((await ask("machines")).result.machines.length, 3);
  const second = await saved();
  assert.notEqual(second.refreshToken, first.refreshToken);
  assert.equal(second.identity, "ana@example.invalid");
  assert.equal((await stat(file)).mode & 0o777, 0o600);
  assert.equal((await ask("machines")).error, undefined);
  // An access token that the relay no longer takes is renewed at once.
  fake.tokenLife = 3600;
  await ask("machines");
  fake.revoke();
  assert.equal((await ask("machines")).error, undefined);
});

await scenario("Two Emacs sessions that renew at once do not end each other's sign-in.", { tokenLife: 60 }, async ({ fake, ask, open, signIn }) => {
  await signIn();
  fake.tokenLife = 3600;
  fake.calls.length = 0;
  const replies = await Promise.all([ask("machines"), open()("machines"), open()("machines")]);
  assert.deepEqual(replies.map(({ error }) => error), [undefined, undefined, undefined]);
  assert.equal(fake.calls.filter((call) => call === "POST /oauth/token").length, 1);
});

await scenario("A refused renewal signs out and says so; one that did not get through does not.", { tokenLife: 60 }, async ({ fake, ask, signIn, signedIn }) => {
  await signIn();
  fake.refresh = "down";
  const down = await ask("machines");
  assert.match(down.error, /could not be reached/i);
  assert.equal(down.errorCode, undefined);
  assert.equal(await signedIn(), true);
  fake.refresh = "refuse";
  const refused = await ask("machines");
  assert.match(refused.error, /ended this sign-in/);
  assert.equal(refused.errorCode, "signed-out");
  assert.equal(await signedIn(), false);
});

await scenario("A relay that is down or refuses is no reason to sign out.", {}, async ({ fake, ask, signIn, signedIn }) => {
  await signIn();
  fake.status = 500;
  assert.match((await ask("machines")).error, /HTTP 500/);
  fake.status = 401;
  assert.match((await ask("machines")).error, /does not accept this sign-in/);
  await fake.relayDown();
  const { error, errorCode } = await ask("machines");
  assert.match(error, /could not be reached/i);
  assert.equal(errorCode, undefined);
  assert.equal(await signedIn(), true);
});

for (const kind of ["list", "refresh"]) {
  await scenario(`Signing out during a ${kind} ends it, and its answer changes nothing.`, { tokenLife: kind === "refresh" ? 60 : 3600 },
    async ({ fake, ask, signIn, signedIn }) => {
      await signIn();
      const held = holding(fake, kind);
      const list = ask("machines");
      await held.reached();
      assert.deepEqual((await ask("sign-out")).result, { signedOut: true });
      assert.equal((await list).errorCode, "signed-out");
      held.release();
      await new Promise((resolve) => setTimeout(resolve, 200));
      assert.equal(await signedIn(), false);
    });
}

await scenario("A sign-out in another Emacs also drops the answer on its way.", {}, async ({ fake, ask, open, signIn, signedIn }) => {
  await signIn();
  const held = holding(fake, "list");
  const list = ask("machines");
  await held.reached();
  await open()("sign-out");
  held.release();
  const { result, errorCode } = await list;
  assert.equal(result, undefined);
  assert.equal(errorCode, "signed-out");
  assert.equal(await signedIn(), false);
});

for (const elsewhere of [false, true]) {
  await scenario(`A list from before a new sign-in ${elsewhere ? "in another Emacs " : ""}is asked for again.`, {}, async ({ fake, ask, open, signIn, saved }) => {
    await signIn();
    const held = holding(fake, "list");
    const list = ask("machines");
    await held.reached();
    fake.hold = undefined;
    const before = (await saved()).signIn;
    await signIn(elsewhere ? open() : ask);
    assert.notEqual((await saved()).signIn, before);
    fake.calls.length = 0;
    held.release();
    assert.equal((await list).result.machines.length, 3);
    assert.deepEqual(fake.calls, ["GET /v1/environments"]);
  });
}

await scenario("A sign-out is for the sign-in that was on the page.", {}, async ({ ask, open, signIn, signedIn, file }) => {
  const { signIn: shown } = (await signIn()).end.result;
  const { signIn: other } = (await signIn(open())).end.result;
  const { error, errorCode } = await ask("sign-out", { signIn: shown });
  assert.match(error, /Another T3 Connect sign-in/);
  assert.equal(errorCode, "other-account");
  assert.equal(await signedIn(), true);
  assert.deepEqual((await ask("sign-out", { signIn: other })).result, { signedOut: true });
  // A damaged file belongs to no sign-in that could be kept.
  await signIn();
  await writeFile(file, "{");
  assert.deepEqual((await ask("sign-out", { signIn: shown })).result, { signedOut: true });
  assert.deepEqual((await ask("sign-out", { signIn: shown })).result, { signedOut: false });
});

await scenario("A damaged file asks for a new sign-in.", {}, async ({ ask, signIn, file }) => {
  await signIn();
  await writeFile(file, "{");
  await chmod(file, 0o600);
  assert.match((await ask("machines")).error, /damaged.*Sign in again/);
  assert.equal((await signIn()).end.error, undefined);
  assert.equal((await ask("machines")).error, undefined);
});

await scenario("A machine you paired is told apart, also when it is a server under another address.", {}, async ({ ask, signIn, authDir }) => {
  await signIn();
  const pair = async (origin, environmentId) => {
    const { privateKey, publicKey } = generateKeyPairSync("ec", { namedCurve: "P-256" });
    const { kty, crv, x, y } = publicKey.export({ format: "jwk" });
    const sha = (value) => createHash("sha256").update(value).digest();
    await writeFile(join(authDir, `env-${sha(origin).toString("hex").slice(0, 24)}.json`), JSON.stringify({ version: 1, origin, environmentId,
      thumbprint: sha(JSON.stringify({ crv, kty, x, y })).toString("base64url"), privateKeyPem: privateKey.export({ type: "pkcs8", format: "pem" }),
      publicJwk: { kty, crv, x, y }, accessToken: "fixture", expiresAtEpochMs: 1, pairedAt: "x", lastRenewedAt: "x" }), { mode: 0o600 });
  };
  await pair("https://desk.example.invalid", "env-desk");
  await pair("http://127.0.0.1:4773", "env-lab");
  const { result } = await ask("machines", { servers: ["http://127.0.0.1:4773", "https://other.example.invalid"] });
  assert.deepEqual(result.machines.map(({ id, paired, server }) => [id, paired, server]),
    [["env-desk", true, null], ["env-lab", false, "http://127.0.0.1:4773"], ["env-odd", false, null]]);
  // A machine set up anew at the same address needs a new code.
  await pair("https://desk.example.invalid", "env-before");
  assert.equal((await ask("machines")).result.machines[0].paired, false);
});

await Promise.all(slow);
