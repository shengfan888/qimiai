// Only the user's own submitted draft and opaque references are kept here.
// Server messages, downloaded files, credentials and terminal data never enter it.
export type MessageAttempt = {
  payload: {
    body: string;
    references: Record<string, unknown>[];
    client_message_id: string;
  };
  key: string;
};
const memory = new Map<string, MessageAttempt>();
export const attemptKey = (
  actor: string,
  surface: string,
  conversation: string,
) => `fde:message:v1:${surface}:${actor}:${conversation}`;
export function readAttempt(key: string): MessageAttempt | undefined {
  if (memory.has(key)) return memory.get(key);
  try {
    const value = JSON.parse(sessionStorage.getItem(key) || "null");
    if (
      value &&
      typeof value.key === "string" &&
      typeof value.payload?.body === "string" &&
      typeof value.payload?.client_message_id === "string" &&
      Array.isArray(value.payload?.references)
    ) {
      memory.set(key, value);
      return value;
    }
  } catch {
    /* Memory still preserves the operation across permission remounts. */
  }
}
export function saveAttempt(key: string, value: MessageAttempt) {
  memory.set(key, value);
  try {
    sessionStorage.setItem(key, JSON.stringify(value));
  } catch {
    /* as above */
  }
}
export function removeAttempt(key: string) {
  memory.delete(key);
  try {
    sessionStorage.removeItem(key);
  } catch {
    /* as above */
  }
}
export function clearAttempts(actor: string, surface: string) {
  const prefix = `fde:message:v1:${surface}:${actor}:`;
  for (const key of memory.keys())
    if (key.startsWith(prefix)) memory.delete(key);
  try {
    for (const key of Object.keys(sessionStorage))
      if (key.startsWith(prefix)) sessionStorage.removeItem(key);
  } catch {
    /* unavailable storage */
  }
}
