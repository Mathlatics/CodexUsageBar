const PAGE = 'https://platform.openai.com/settings/organization/billing/credit-grants';
const HOST = 'com.leocyan.codexusagebar.credits';
const ALARM = 'officialCreditRefresh';
const MAX_WAIT_MS = 180000;
const POLL_MS = 1000;
const STABLE_MS = 1500;
let running = null;
const sleep = ms => new Promise(resolve => setTimeout(resolve, ms));
function bounded(promise, milliseconds = 4000) {
  return new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      const error = new Error('浏览器响应较慢'); error.slowRead = true; reject(error);
    }, milliseconds);
    Promise.resolve(promise).then(value => { clearTimeout(timer); resolve(value); }, error => { clearTimeout(timer); reject(error); });
  });
}
async function ensureAlarm() {
  const { autoEnabled = false } = await chrome.storage.local.get('autoEnabled');
  if (!autoEnabled) { await chrome.alarms.clear(ALARM); return; }
  if (!await chrome.alarms.get(ALARM)) await chrome.alarms.create(ALARM, { periodInMinutes: 30 });
}
function isPlatformTab(tab) {
  try { return new URL(tab.url).origin === 'https://platform.openai.com'; } catch { return false; }
}
function isCreditTab(tab) {
  if (!isPlatformTab(tab)) return false;
  return new URL(tab.url).pathname.replace(/\/$/, '') === '/settings/organization/billing/credit-grants';
}
function preferredTab(tabs) {
  return [...tabs].sort((a, b) => Number(Boolean(a.discarded)) - Number(Boolean(b.discarded)) || Number(Boolean(b.active)) - Number(Boolean(a.active)) || (b.lastAccessed ?? 0) - (a.lastAccessed ?? 0))[0];
}
async function waitForCreditPage(tab, progress) {
  const deadline = Date.now() + MAX_WAIT_MS;
  let signature = '', stableSince = 0, lastState = 'loading', disconnected = 0;
  while (Date.now() < deadline) {
    let latest;
    try { latest = await bounded(chrome.tabs.get(tab.id)); }
    catch (error) {
      if (!error.slowRead) throw new Error('账单标签页已关闭，已保留上次记录。');
      await progress('浏览器响应较慢，正在继续等待官方账单…');
      await sleep(POLL_MS); continue;
    }
    if (latest.url && /^https:\/\/(?:auth\.openai\.com|auth0\.openai\.com)\//.test(latest.url)) throw new Error('OpenAI 登录已失效，请在浏览器完成登录后重新同步。');
    let reply;
    try {
      reply = await bounded(chrome.tabs.sendMessage(tab.id, { type: 'readCreditPage' }), Math.min(4000, Math.max(1, deadline - Date.now())));
      disconnected = 0;
    } catch (error) {
      // An extension upgrade disconnects content scripts in an already loaded tab.
      // Ask for a one-off manual refresh instead of refreshing it on every sync.
      if (latest.status === 'complete' && /Receiving end does not exist|Could not establish connection|Extension context invalidated/i.test(error.message)) disconnected++;
      else disconnected = 0;
      if (disconnected >= 3) throw new Error('当前额度页尚未连接到新版扩展，请手动刷新这个标签页一次；以后同步会直接读取，不再刷新。');
    }
    lastState = reply?.state ?? (reply?.ok ? 'ready' : 'loading');
    if (lastState === 'login') throw new Error('OpenAI 登录已失效，请在浏览器完成登录后重新同步。');
    if (reply?.ok && reply.page) {
      if (reply.page.hasMoreRows) throw new Error('额度记录有多页，暂不导入不完整余额；上次记录保留。');
      const current = JSON.stringify(reply.page);
      if (current !== signature) { signature = current; stableSince = Date.now(); }
      else if (Date.now() - stableSince >= STABLE_MS) return reply.page;
      await progress('已读取当前页额度，正在确认表格加载完整…');
    } else {
      signature = ''; stableSince = 0;
      await progress('正在等待已打开的额度表完整加载（最长 3 分钟）…');
    }
    await sleep(POLL_MS);
  }
  if (lastState === 'format') throw new Error('额度页面已打开，但表格格式暂不能识别；请确认是英文 Credit grants 页面。上次记录保留。');
  throw new Error('等待 3 分钟后额度表仍未完整加载，已保留上次记录。请在已打开的账单页确认网络和登录后重新同步。');
}
async function doSync(manual) {
  let created = false, tab, lastProgress = '', lastProgressAt = 0;
  const progress = async message => {
    if (message === lastProgress && Date.now() - lastProgressAt < 10000) return;
    lastProgress = message; lastProgressAt = Date.now();
    await chrome.storage.local.set({ syncProgress: { message, updatedAt: Date.now() } });
  };
  try {
    await progress('正在查找已打开的 API 平台页面…');
    const tabs = (await chrome.tabs.query({ url: ['https://platform.openai.com/*'] })).filter(isPlatformTab);
    tab = preferredTab(tabs.filter(isCreditTab));
    if (tab && !tab.discarded) {
      await progress('直接读取已打开的额度页，不刷新网页…');
    } else {
      tab = tab ?? preferredTab(tabs);
      if (tab) {
        await progress('正在使用已打开的 API 平台标签页进入额度页…');
        tab = await chrome.tabs.update(tab.id, { url: PAGE });
      } else {
        tab = await chrome.tabs.create({ url: PAGE, active: manual }); created = true;
      }
    }
    const page = await waitForCreditPage(tab, progress);
    await progress('额度表已加载完整，正在同步至本机用量 App…');
    let result;
    try { result = await chrome.runtime.sendNativeMessage(HOST, { operation: 'sync', page, confirmed: manual }); }
    catch { throw new Error('无法连接本机用量 App，请先安装配套的本机连接程序。'); }
    if (result?.ok !== 'true') throw new Error(result?.error || '额度记录未更新。');
    await chrome.storage.local.set({ lastSuccess: result, lastError: '', lastAttempt: new Date().toISOString() });
    return { ok: true, result };
  } catch (error) {
    const message = error instanceof Error ? error.message : '读取失败，已保留上次记录。';
    await chrome.storage.local.set({ lastError: message, lastAttempt: new Date().toISOString() });
    return { ok: false, error: message };
  } finally {
    await chrome.storage.local.set({ syncProgress: null });
    if (created && !manual && tab) {
      try { const latest = await chrome.tabs.get(tab.id); if (!latest.active) await chrome.tabs.remove(tab.id); } catch {}
    }
  }
}
function sync(manual) {
  if (running) return running;
  running = doSync(manual).finally(() => { running = null; });
  return running;
}
chrome.runtime.onMessage.addListener((message, sender, respond) => {
  if (sender.id !== chrome.runtime.id) return;
  if (message?.type === 'syncCredits') { sync(true).then(respond); return true; }
  if (message?.type === 'setAuto') {
    (async () => {
      const { lastSuccess } = await chrome.storage.local.get('lastSuccess');
      if (message.enabled && !lastSuccess) return { ok: false, error: '请先手动同步一次，确认账单组织。' };
      await chrome.storage.local.set({ autoEnabled: message.enabled === true });
      await ensureAlarm(); return { ok: true };
    })().then(respond);
    return true;
  }
});
chrome.alarms.onAlarm.addListener(async alarm => {
  if (alarm.name !== ALARM) return;
  const { autoEnabled } = await chrome.storage.local.get('autoEnabled');
  if (autoEnabled) await sync(false);
});
chrome.runtime.onInstalled.addListener(ensureAlarm);
chrome.runtime.onStartup.addListener(ensureAlarm);
ensureAlarm();
