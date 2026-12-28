// Dictation that the server transcribes. Emacs records; this sends the recording as the web client does.
import { readFile } from "node:fs/promises";
import { ProjectId } from "@t3tools/contracts";
import { DEFAULT_SPEECH_TRANSCRIPTION_OPTIONS, EnvironmentSpeechStatus, EnvironmentSpeechTranscriptionResult } from "@t3tools/contracts/speech";
import { encodeSpeechPcmRequest, speechPcm16ToFloat32 } from "@t3tools/shared/speech";
import * as Schema from "effect/Schema";
import type { AdminAccess, AdminMethods } from "./server-admin.ts";

const TRANSCRIBE_TIMEOUT_MS = 600_000;
const REFUSALS: Readonly<Record<string, string>> = {
  speech_busy: "The server is busy with another recording. Try again in a moment.",
  speech_unavailable: "This server cannot transcribe speech.",
  invalid_audio: "The server could not read the recording.",
};

/** Asks for PATH and reads the answer as SCHEMA; FAILURE says what did not work. */
async function ask<A>(access: AdminAccess, path: string, schema: Schema.Codec<A, unknown>, failure: string, init?: RequestInit, timeout?: number) {
  let response: Response;
  try {
    response = await access.fetch(path, init, timeout);
    if (response.ok) return Schema.decodeUnknownSync(Schema.toCodecJson(schema))(await response.json());
  } catch {
    throw access.error(failure);
  }
  if (response.status === 403) throw access.error("This session lacks permission for this.");
  const { reason } = await response.json().catch(() => ({})) as { reason?: unknown };
  throw access.error(typeof reason === "string" && Object.hasOwn(REFUSALS, reason) ? REFUSALS[reason]! : failure);
}

export const VOICE_METHODS: AdminMethods = {
  /** Why the server cannot transcribe now, or null when it can: worth knowing before anyone speaks. */
  "voice-ready": async (access) => {
    const status = await ask(access, "/api/voice/status", EnvironmentSpeechStatus, "The server could not say whether it transcribes speech.");
    return !status.supported ? REFUSALS.speech_unavailable!
      : status.state === "missing-model" ? "This server has no speech model yet. Download one in T3 Code under Settings, Voice." : null;
  },
  /** The text of the recording in PATH: raw 16-bit little-endian mono samples at 16 kHz. */
  "voice-transcribe": async (access, { path, projectId }) => {
    const { settings } = await access.config();
    const project = typeof projectId === "string" ? settings.projectSettingsOverrides[ProjectId.make(projectId)] : undefined;
    const s16le = await readFile(String(path)).catch(() => { throw access.error("The recording could not be read."); });
    // An odd last byte is half a sample.
    const samples = s16le.subarray(0, s16le.length - s16le.length % 2);
    const body = encodeSpeechPcmRequest(access.server.capabilities.voicePcm16 === true ? { s16le: samples } : speechPcm16ToFloat32(samples),
      { ...DEFAULT_SPEECH_TRANSCRIPTION_OPTIONS, speechCustomWords: project?.speechProjectCustomWords ?? settings.speechProjectCustomWords });
    const { text } = await ask(access, "/api/voice/transcribe", EnvironmentSpeechTranscriptionResult, "The server could not transcribe the recording.",
      { method: "POST", headers: { "Content-Type": "application/octet-stream" }, body }, TRANSCRIBE_TIMEOUT_MS);
    return text.trim();
  },
};
