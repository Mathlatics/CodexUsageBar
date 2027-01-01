const $ = id => document.getElementById(id);
const money = value => new Intl.NumberFormat('en-US', { style: 'currency', currency: 'USD', maximumFractionDigits: 4 }).format(Number(value));
async function render() {
  const { lastSuccess, lastError = '', autoEnabled = false, syncProgress } = await chrome.storage.local.get(['lastSuccess', 'lastError', 'autoEnabled', 'syncProgress']);
  const busy = syncProgress && Date.now() - syncProgress.updatedAt < 210000;
  $('sync').disabled = Boolean(busy);
  $('auto').checked = autoEnabled;
  if (lastSuccess) {
    $('summary').hidden = false;
    $('organization').textContent = '账单组织：' + lastSuccess.organization;
    $('total').textContent = money(lastSuccess.totalUSD);
    $('remaining').textContent = money(lastSuccess.remainingUSD);
    $('expires').textContent = lastSuccess.expires || '无可用批次的到期日';
    $('updated').textContent = '上次同步：' + new Date(lastSuccess.checkedAt).toLocaleString();
  }
  $('status').textContent = (busy ? syncProgress.message : lastError) || (lastSuccess ? '已同步到本机用量 App。' : '尚未同步，请先确认 Chromium 已登录。');
  $('status').className = !busy && lastError ? 'error' : '';
}
$('sync').addEventListener('click', async () => {
  $('sync').disabled = true; $('status').textContent = '正在读取官方账单…';
  try {
    const result = await chrome.runtime.sendMessage({ type: 'syncCredits' });
    await render();
    if (!result?.ok) { $('status').textContent = result?.error || '同步失败'; $('status').className = 'error'; }
  } catch { $('status').textContent = '扩展暂未响应，请重新打开后重试。'; }
  finally { $('sync').disabled = false; }
});
$('auto').addEventListener('change', async () => {
  const enabled = $('auto').checked;
  try {
    const result = await chrome.runtime.sendMessage({ type: 'setAuto', enabled });
    if (!result?.ok) { $('auto').checked = !enabled; $('status').textContent = result?.error || '设置未保存'; return; }
    await render();
  } catch { $('auto').checked = !enabled; $('status').textContent = '设置未保存，请重试。'; }
});
render();

chrome.storage.onChanged.addListener((changes, area) => {
  if (area === 'local' && ['syncProgress', 'lastSuccess', 'lastError', 'autoEnabled'].some(key => key in changes)) render();
});
