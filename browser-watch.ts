// Watching a thread's browser tab: T3's own stream client, its pictures written to files for Emacs.
// Reading a picture from a file costs Emacs almost no garbage; the same bytes as a string cost a lot.
import type { DeviceHubAccess } from "@t3tools/client-runtime/device/hub-access";
import {
  createPreviewStreamClient, previewStreamControlLabel, previewStreamHostSetupMessage,
  type PreviewStreamClient, type PreviewStreamControl,
} from "@t3tools/client-runtime/preview/server-browser-stream";
import { renameSync, rmdirSync, rmSync, writeFileSync } from "node:fs";
import { join } from "node:path";

/** Emacs may read a picture a little after it was named: it loads one only when it redraws. */
const KEPT_PICTURES = 4;
const MAX_REFUSALS = 3;

export interface BrowserWatchOptions {
  readonly threadId: string;
  readonly tabId: string;
  /** Private, made by Emacs for this watch alone. */
  readonly directory: string;
  readonly frameRate: number;
  readonly maxWidth: number;
  readonly maxHeight: number;
  readonly paused: boolean;
  /** Mints a fresh ticket each time. */
  readonly access: () => Promise<DeviceHubAccess>;
  readonly describe: (error: unknown) => string;
  /** False while Emacs has not read what it was sent. */
  readonly ready: () => boolean;
  readonly emit: (event: object) => void;
  /** Called when the stream says the tab is gone. */
  readonly onGone: () => void;
}

export interface BrowserWatch {
  readonly update: (next: { paused?: boolean; maxWidth?: number; maxHeight?: number }) => void;
  /** Ends the stream and leaves the pictures, so that Emacs can keep showing the last. */
  readonly end: () => void;
  readonly removeFiles: () => void;
}

/** Width and height from a JPEG's frame header, or null if this is no JPEG. */
export function jpegSize(data: Uint8Array): { width: number; height: number } | null {
  if (data[0] !== 0xff || data[1] !== 0xd8) return null;
  for (let at = 2; at + 9 <= data.length;) {
    if (data[at] !== 0xff) return null;
    const marker = data[at + 1]!;
    if (marker === 0xff) { at += 1; continue; }
    const word = (offset: number) => (data[at + offset]! << 8) | data[at + offset + 1]!;
    if (marker >= 0xc0 && marker <= 0xcf && marker !== 0xc4 && marker !== 0xc8 && marker !== 0xcc) {
      return { height: word(5), width: word(7) };
    }
    at += 2 + word(2);
  }
  return null;
}

/** HANDLERS that do nothing once CURRENT says no: a stopped stream may still call back. */
function whileCurrent<T extends Record<string, (...args: never[]) => void>>(handlers: T, current: () => boolean): T {
  return Object.fromEntries(Object.entries(handlers).map(([name, handler]) =>
    [name, (...args: never[]) => { if (current()) handler(...args); }])) as T;
}

export function watchBrowserTab(options: BrowserWatchOptions): BrowserWatch {
  const { directory, emit } = options;
  let { paused, maxWidth, maxHeight } = options;
  let ended = false;

  // Pictures: only the newest waits, and it goes out when its turn comes.
  const interval = 1000 / options.frameRate;
  const kept: string[] = [];
  let count = 0;
  let waiting: Uint8Array | undefined;
  let timer: ReturnType<typeof setTimeout> | undefined;
  let nextAt = 0;
  const schedule = () => {
    if (ended || paused || timer !== undefined || waiting === undefined) return;
    timer = setTimeout(() => {
      timer = undefined;
      nextAt = Date.now() + interval;
      if (options.ready()) write();
      schedule();
    }, Math.max(0, nextAt - Date.now()));
  };
  const write = () => {
    const picture = waiting!;
    waiting = undefined;
    const size = jpegSize(picture);
    if (size === null) return;
    const path = join(directory, `${count += 1}.jpg`);
    try {
      // Renamed into place, so Emacs never reads half a picture.
      writeFileSync(`${path}.part`, picture, { mode: 0o600 });
      renameSync(`${path}.part`, path);
    } catch {
      fail(`Could not write the browser's picture to ${directory}.`);
      return;
    }
    kept.push(path);
    while (kept.length > KEPT_PICTURES) rmSync(kept.shift()!, { force: true });
    emit({ type: "frame", path, ...size });
  };

  // The stream.
  let client: PreviewStreamClient | undefined;
  let attempt = 0;
  let refusals = 0;
  let retry: ReturnType<typeof setTimeout> | undefined;
  let lastControl = "";
  const settled = () => { refusals = 0; };
  const stopClient = () => {
    attempt += 1;
    clearTimeout(retry);
    client?.stop();
    client = undefined;
  };
  const end = () => {
    ended = true;
    clearTimeout(timer);
    waiting = undefined;
    stopClient();
  };
  const fail = (message: string) => {
    if (ended) return;
    end();
    emit({ type: "failed", message });
  };
  const refused = (message: string) => {
    if (ended) return;
    stopClient();
    if ((refusals += 1) > MAX_REFUSALS) return fail(message);
    emit({ type: "status", status: "reconnecting" });
    retry = setTimeout(() => void start(), 500 * (refusals - 1));
  };
  const start = async () => {
    stopClient();
    const mine = attempt;
    let access: DeviceHubAccess;
    try {
      access = await options.access();
    } catch (error) {
      if (mine === attempt) refused(options.describe(error));
      return;
    }
    if (ended || mine !== attempt) return;
    const target = { access, threadId: options.threadId, tabId: options.tabId, maxWidth, maxHeight, paused, interactive: false };
    const events = {
      onFrame: (jpeg: ArrayBuffer) => {
        settled();
        // Before v0.1.14 the client passed on the empty messages that time the link.
        if (jpeg.byteLength === 0) return;
        waiting = new Uint8Array(jpeg);
        schedule();
      },
      onViewport: ({ width, height }: { width: number; height: number }) => {
        settled();
        emit({ type: "viewport", width, height });
      },
      onControl: (control: PreviewStreamControl) => {
        // A passive viewer may never operate the tab; say who does instead of "Read-only".
        const next = { type: "control", control: previewStreamControlLabel({ ...control, canOperate: true }),
          dialog: control.dialog === null ? null : control.dialog.message || control.dialog.type };
        const text = JSON.stringify(next);
        if (text !== lastControl) emit(next);
        lastControl = text;
      },
      onConnectedChange: (connected: boolean) => {
        lastControl = "";
        if (!ended) emit({ type: "status", status: connected ? "live" : "reconnecting" });
      },
      onUnauthorized: () => refused("T3 did not accept the browser stream."),
      onGone: () => { end(); options.onGone(); },
      onHostSetup: (setup: Parameters<typeof previewStreamHostSetupMessage>[0]) =>
        fail(`${previewStreamHostSetupMessage(setup)} ${setup.command}`),
      onUnavailable: (reason: string) => fail(reason || "T3's headless browser is not available."),
    };
    client = createPreviewStreamClient(target, whileCurrent(events, () => !ended && mine === attempt));
  };
  void start();

  return {
    update(next) {
      if (ended) return;
      // Older T3 Code versions lack these; there a pause ends the stream and a new size starts another.
      const now = client as (Pick<PreviewStreamClient, "stop"> & {
        setPaused?: (paused: boolean) => void;
        setFrameCap?: (width: number, height: number) => boolean;
      }) | undefined;
      const resized = (next.maxWidth !== undefined && next.maxWidth !== maxWidth) ||
        (next.maxHeight !== undefined && next.maxHeight !== maxHeight);
      maxWidth = next.maxWidth ?? maxWidth;
      maxHeight = next.maxHeight ?? maxHeight;
      let again = resized && now?.setFrameCap?.(maxWidth, maxHeight) !== true;
      if (next.paused !== undefined && next.paused !== paused) {
        paused = next.paused;
        if (paused) {
          clearTimeout(timer);
          timer = undefined;
          waiting = undefined;
        }
        if (now?.setPaused) now.setPaused(paused);
        else if (paused) stopClient();
        else again = true;
      }
      if (again && (!paused || now?.setPaused)) void start();
    },
    end,
    removeFiles() {
      for (const path of kept.splice(0)) rmSync(path, { force: true });
      // Emacs may have removed it first.
      try { rmdirSync(directory); } catch { /* gone, or not ours to empty */ }
    },
  };
}
