const alphabet = "abcdefghijklmnopqrstuvwxyz234567";

/**
 * Returns an ID for a new conversation: `conv_` followed by 16 random characters, as the daemon
 * makes them. To start the conversation, send its first message with this ID.
 */
export function newConversationId(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(10));
  let value = 0;
  let bits = 0;
  let id = "conv_";

  for (const byte of bytes) {
    value = (value << 8) | byte;
    bits += 8;

    while (bits >= 5) {
      bits -= 5;
      id += alphabet[(value >>> bits) & 31];
    }
  }

  return id;
}
