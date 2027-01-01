/* Reads only visible billing text. No cookies, tokens, requests or form fields. */
const creditDocumentId = globalThis.crypto?.randomUUID?.() ?? String(globalThis.performance?.timeOrigin ?? Date.now());
function inspectCreditPage() {
  const url = new URL(location.href);
  const failure = state => ({ ok: false, state, documentId: creditDocumentId });
  if (url.origin !== 'https://platform.openai.com' || url.pathname.replace(/\/$/, '') !== '/settings/organization/billing/credit-grants') return failure('wrongPage');
  const visible = document.body?.innerText ?? '';
  if (visible.length > 100000) return failure('format');
  // The native parser expects a dollar sign; US$ is the same visible USD amount.
  const text = visible.replace(/\bUS\s*\$(?=\s*\d)/gi, '$');
  const header = /RECEIVED\s+STATE\s+BALANCE\s+EXPIRES/i.exec(text);
  if (!header) {
    if (/\b(sign in|log in|log into|session expired)\b|登录以继续|重新登录/.test(visible.toLowerCase())) return failure('login');
    return failure(document.readyState === 'complete' && /credit grants/i.test(text) ? 'format' : 'loading');
  }
  const lines = visible.split('\n').map(x => x.trim()).filter(Boolean);
  let organization = '';
  for (let i = lines.length - 1; i >= 1; --i) {
    if (lines[i] === 'Organization') { organization = lines[i - 1]; break; }
    if (lines[i].endsWith(' Organization')) { organization = lines[i].slice(0, -13); break; }
  }
  if (!organization || organization.length > 150) return failure('loading');
  if (document.querySelector?.('[aria-busy="true"], [role="progressbar"]')) return failure('loading');
  const table = text.slice(header.index + header[0].length);
  const day = '(?:[A-Za-z]{3,9}\\s+\\d{1,2},\\s*\\d{4}|\\d{4}-\\d{2}-\\d{2})';
  const amount = '\\$\\s*([0-9]+(?:,[0-9]{3})*(?:\\.[0-9]{1,8})?)';
  const row = new RegExp('(' + day + ')\\s+(Available|Expired|Exhausted|Used|Pending|Inactive)\\s+' + amount + '\\s*/\\s*' + amount + '\\s+(' + day + '|Never|Does not expire|—|-)', 'gi');
  const rows = [...table.matchAll(row)];
  const balances = [...table.matchAll(new RegExp(amount + '\\s*/\\s*' + amount, 'g'))];
  const states = [...table.matchAll(/\b(Available|Expired|Exhausted|Used|Pending|Inactive)\b/gi)];
  // A header, an unfinished last row or a pending expiry is not a complete table.
  if (!rows.length || rows.length !== balances.length || rows.length !== states.length) return failure('loading');
  if (rows.some(match => {
    const remaining = Number(match[3].replaceAll(',', ''));
    const total = Number(match[4].replaceAll(',', ''));
    return !Number.isFinite(remaining) || !Number.isFinite(total) || remaining > total;
  })) return failure('format');
  const hasMoreRows = Array.from(document.querySelectorAll('button,[role="button"]')).some(b =>
    !b.disabled && b.getAttribute('aria-disabled') !== 'true' &&
    /^(next(?: page)?|load more)$/i.test((b.getAttribute('aria-label') || b.innerText || '').trim()));
  return { ok: true, documentId: creditDocumentId, page: { url: url.href, text, organization, hasMoreRows } };
}
function readCreditPage() { return inspectCreditPage().page ?? null; }
chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (sender.id !== chrome.runtime.id || message?.type !== 'readCreditPage') return;
  respond(inspectCreditPage());
});
