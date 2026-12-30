const BRAND_NAME = 'LakcheLink';

const brandText = text =>
  text
    // Our own server, so the help center examples show the address customers use.
    .replace(/app\.chatwoot\.com|chatwoot\.help/g, window.location.host)
    .replace(/window\.chatwootSettings/g, 'window.lakchelinkSettings')
    // X-Chatwoot-* headers and names like latestChatwootVersion are code, not brand text.
    .replace(/(X-|[A-Za-z0-9_])?Chat[Ww]oot/g, (match, prefix) =>
      prefix ? match : BRAND_NAME
    );

/**
 * Swaps the Chatwoot name for ours in every translation when the app starts,
 * so the locale files stay identical to upstream and updates merge cleanly.
 */
export const brandMessages = messages => {
  if (typeof messages === 'string') return brandText(messages);
  if (Array.isArray(messages)) return messages.map(brandMessages);
  if (messages && typeof messages === 'object') {
    return Object.fromEntries(
      Object.entries(messages).map(([key, value]) => [
        key,
        brandMessages(value),
      ])
    );
  }
  return messages;
};
