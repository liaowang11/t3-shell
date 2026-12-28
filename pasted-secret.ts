// A key kept out of chat: T3 stores it in a file, and the prompt names the file.
import { detectPastedSecret, pastedSecretNameProblem, pastedSecretReference, pastedSecretReferenceFiles, uniquePastedSecretName } from "@t3tools/client-runtime/secret-request";

/** The name T3 would give the key TEXT consists of, or null when TEXT is no key it knows. */
export const pastedSecretName = (text: string) => detectPastedSecret(text)?.name ?? null;

/** The value to store and its name, apart from the keys PROMPT names already; or what is wrong. */
export function pastedSecret(name: string, typed: string, prompt: string):
  { readonly error: string } | { readonly value: string; readonly name: string } {
  if (pastedSecretNameProblem(name, [])) return { error: "Use letters, digits and underscores for the name, starting with a letter or underscore." };
  // A pasted NAME=value line saves only the key.
  const value = detectPastedSecret(typed)?.value ?? typed.trim();
  if (value.length > 4096) return { error: "This secret is too long for T3; it takes 4096 characters." };
  return { value, name: uniquePastedSecretName(name, new Set(pastedSecretReferenceFiles(prompt).map((reference) => reference.name))) };
}

export { pastedSecretReference };
