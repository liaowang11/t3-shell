// Reference screenshots of the stock T3 web client, taken from the same disposable server a
// scenario drives, at the same moments as its Emacs snapshots.
//
//   node tests/stock/web-screens.mjs URL PAIRING_FILE OUT_DIR REQUEST_FILE
//
// PAIRING_FILE holds `t3 auth pairing create --json` output (mode 600); the credential goes to
// the page as a URL fragment, never to argv or logs. The scenario asks for a shot by writing
// {"name": ..., "path": "/ENV/THREAD", "fill": [LABEL, TEXT], "clickText": [...], "waitText": ...} to REQUEST_FILE
// (see `t3-stock-web-snap'); this saves OUT_DIR/NAME.t3.png and deletes the request file as the
// acknowledgement. Uses Playwright's cached headless Chromium (npm ci --prefix tests/stock/web;
// npx playwright-core@1.57.0 install chromium-headless-shell). Stock v0.1.11 web client, not
// Electron: the desktop app renders this same client.
// "paste": [TEXT, HTML] pastes into the composer after any clicks, as a browser paste would: a
// ClipboardEvent whose DataTransfer holds TEXT as text/plain and, unless HTML is empty, HTML as
// text/html; the composer is emptied first. "pasteResolved": true/false then fails the shot
// unless the pasted context chips are all resolved / some are unresolved.
// Opt-in: "addEnvironmentHost": URL with "addEnvironmentPairingFile": FILE (pairing JSON, as for
// PAIRING_FILE) first saves a second server in this browser through stock's Settings ›
// Connections › Add environment dialog (Remote link: host and pairing code), so later shots see
// both environments. The page and its storage persist across shots, so one request suffices.
import fs from "node:fs";
import path from "node:path";
import { createRequire } from "node:module";

const require = createRequire(new URL("./web/package.json", import.meta.url));
const { chromium } = require("playwright-core");
const [url, pairingFile, outDir, requestFile] = process.argv.slice(2);
const credential = JSON.parse(fs.readFileSync(pairingFile, "utf8")).credential;
fs.mkdirSync(outDir, { recursive: true });

const browser = await chromium.launch();
const context = await browser.newContext({ viewport: { width: 1400, height: 900 }, colorScheme: "light" });
const page = await context.newPage();
await page.goto(`${url}/pair#token=${encodeURIComponent(credential)}`);
await page.waitForURL((u) => !u.pathname.startsWith("/pair"), { timeout: 30000 });
await page.waitForTimeout(1500);
fs.writeFileSync(`${requestFile}.ready`, "");

async function addEnvironment(host, pairingFile) {
  const code = JSON.parse(fs.readFileSync(pairingFile, "utf8")).credential;
  await page.goto(`${url}/settings/connections`);
  await page.waitForLoadState("networkidle").catch(() => {});
  await page.getByRole("button", { name: "Add environment" }).first().click({ timeout: 10000 });
  const dialog = page.getByRole("dialog");
  await dialog.getByPlaceholder("backend.example.com").fill(host);
  await dialog.getByPlaceholder("PAIRCODE").fill(code);
  // The submit button inside the modal, not the trigger behind it.
  await dialog.getByRole("button", { name: "Add environment" }).click({ timeout: 10000 });
  // Success shows stock's "Backend added" toast; headless, the closing dialog can linger, and the
  // next shot's navigation reloads the page anyway (the saved environment is in browser storage).
  await page.getByText("Backend added").first().waitFor({ timeout: 30000 }).catch(async () => {
    const shown = await dialog.locator(".text-destructive").first().textContent({ timeout: 1000 }).catch(() => null);
    throw new Error(`Add environment did not finish${shown ? `: ${shown}` : ""}`);
  });
  await page.waitForTimeout(2000);
}

async function shoot(request) {
  if (request.addEnvironmentHost !== undefined) {
    await addEnvironment(request.addEnvironmentHost, request.addEnvironmentPairingFile);
  }
  if (request.path !== undefined) {
    await page.goto(`${url}${request.path}`);
  }
  await page.waitForLoadState("networkidle").catch(() => {});
  await page.waitForTimeout(request.settle ?? 1500);
  if (request.fill) {
    // [LABEL, TEXT]: type TEXT into the field labelled LABEL, such as the sidebar's "Search threads".
    await page.getByLabel(request.fill[0], { exact: true }).first().fill(request.fill[1]);
    await page.waitForTimeout(800);
  }
  for (const text of request.clickText ?? []) {
    await page.getByText(text, { exact: true }).first().click({ timeout: 10000 });
    await page.waitForTimeout(800);
  }
  if (request.paste) {
    const [text, html] = request.paste;
    const editor = page.locator(".ProseMirror").first();
    await editor.click();
    await page.keyboard.press("ControlOrMeta+a");
    await page.keyboard.press("Backspace");
    await editor.evaluate((element, [text, html]) => {
      const data = new DataTransfer();
      data.setData("text/plain", text);
      if (html) data.setData("text/html", html);
      element.dispatchEvent(new ClipboardEvent("paste", { clipboardData: data, bubbles: true, cancelable: true }));
    }, [text, html ?? ""]);
    await page.waitForTimeout(800);
    if (request.pasteResolved !== undefined) {
      // The pasted references must be chips, resolved (records imported) or not, as requested.
      const chips = await editor.locator('[data-slot="context-chip-label"]').count();
      const unresolved = await editor.locator('[data-context-unresolved="true"]').count();
      if (chips === 0 || (unresolved === 0) !== request.pasteResolved) {
        throw new Error(`paste gave ${chips} chips, ${unresolved} unresolved; expected ${request.pasteResolved ? "all resolved" : "unresolved"}`);
      }
    }
  }
  if (request.waitText) {
    await page.getByText(request.waitText).first().waitFor({ timeout: 20000 });
  }
  await page.screenshot({ path: path.join(outDir, `${request.name}.t3.png`) });
}

const stop = () => browser.close().finally(() => process.exit(0));
process.on("SIGTERM", stop);
process.on("SIGINT", stop);
for (;;) {
  if (fs.existsSync(requestFile)) {
    let request;
    try {
      request = JSON.parse(fs.readFileSync(requestFile, "utf8"));
      await shoot(request);
    } catch (error) {
      console.error(`web snapshot ${request?.name ?? "?"} failed: ${error.message}`);
      fs.writeFileSync(`${requestFile}.error`, String(error.message));
    }
    fs.rmSync(requestFile, { force: true });
  }
  await new Promise((resolve) => setTimeout(resolve, 100));
}
