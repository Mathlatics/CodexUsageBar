const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const ext = path.join(root, 'BrowserExtension/OpenAICredits');
const manifest = JSON.parse(fs.readFileSync(path.join(ext, 'manifest.json')));
const ID = fs.readFileSync(path.join(root, 'Support/credits-extension-id.txt'), 'utf8').trim();
const PAGE = 'https://platform.openai.com/settings/organization/billing/credit-grants';
const TEXT = 'Credit Grants\nUSD\n$0.01 / $194.00\nRECEIVED\nSTATE\nBALANCE\nEXPIRES\nOct 29, 2026\nAvailable\n$193.99 / $194.00\nNov 28, 2026\nPersonal\nOrganization';
function reader(url = PAGE, text = TEXT, buttons = [], busy = false) {
  let listener;
  const context = vm.createContext({ URL, location: { href: url }, document: { body: { innerText: text }, querySelectorAll: () => buttons, querySelector: () => busy ? {} : null }, chrome: { runtime: { id: ID, onMessage: { addListener: f => listener = f } } } });
  vm.runInContext(fs.readFileSync(path.join(ext, 'reader.js'), 'utf8'), context);
  return { read: () => JSON.parse(JSON.stringify(context.readCreditPage())), listener };
}
test('extension permissions and stable identity are constrained', () => {
  const crypto = require('node:crypto');
  const id = [...crypto.createHash('sha256').update(Buffer.from(manifest.key, 'base64')).digest('hex').slice(0,32)].map(x => String.fromCharCode(97 + parseInt(x,16))).join('');
  assert.equal(id, ID);
  assert.deepEqual(manifest.permissions, ['nativeMessaging','storage','alarms']);
  assert.deepEqual(manifest.content_scripts[0].matches, [PAGE + '*']);
  assert.equal(manifest.externally_connectable, undefined);
});
test('reader only reads the correct complete page and detects pagination', () => {
  const page = reader().read();
  assert.equal(page.organization, 'Personal'); assert.equal(page.text, TEXT); assert.equal(page.hasMoreRows, false);
  assert.equal(reader('https://platform.openai.com/settings/organization/api-keys').read(), null);
  assert.equal(reader('https://platform.openai.com.evil.test/settings/organization/billing/credit-grants').read(), null);
  assert.equal(reader(PAGE, 'Sign in').read(), null);
  const button = { disabled: false, getAttribute: key => key === 'aria-label' ? 'Next page' : null };
  assert.equal(reader(PAGE,TEXT,[button]).read().hasMoreRows,true);
  let called = false; reader().listener({type:'readCreditPage'},{id:'another-extension'},() => called = true); assert.equal(called,false);
});
function worker(options = {}) {
  const values = {}; const events = {}; const calls = [];
  let nativeFailure = false, now = 100000, generation = 0, polls = 0;
  let currentTab = (options.tabs ?? [{id:42,url:PAGE}])[0];
  const RealDate = Date;
  class ClockDate extends RealDate {
    constructor(...args) { super(...(args.length ? args : [now])); }
    static now() { return now; }
  }
  const timer = (callback, delay) => setImmediate(() => { now += delay; callback(); });
  const event = name => ({ addListener: f => events[name] = f, removeListener: () => delete events[name] });
  const chrome = {
    storage: { local: { get: async () => ({...values}), set: async input => Object.assign(values,input) } },
    alarms: { clear: async name => calls.push(['clear',name]), get: async () => undefined, create: async (name,config) => calls.push(['alarm',config]), onAlarm: event('alarm') },
    tabs: {
      query: async query => { calls.push(['query',query]); return options.tabs ?? [{id:42,url:PAGE}]; },
      create: async input => { generation++; calls.push(['create',input]); currentTab = {id:99,...input}; return currentTab; },
      update: async (id,input) => { generation++; calls.push(['update',id,input]); currentTab={id,...input}; return currentTab; },
      onUpdated: event('updated'),
      reload: async id => { generation++; calls.push(['reload',id]); if (!options.noCompleteEvent) setImmediate(() => events.updated?.(id,{status:'complete'})); },
      sendMessage: async () => {
        polls++;
        if (options.read) return options.read({polls, now, generation});
        return {ok:true,documentId:'document-' + generation,page:{url:PAGE,text:TEXT,organization:'Personal',hasMoreRows:false}};
      },
      get: async () => { if (options.closed) throw new Error('closed'); return {...currentTab,active:options.active ?? false,status:'complete'}; }, remove: async id => calls.push(['remove',id])
    },
    runtime: { id:ID, onMessage:event('message'),onInstalled:event('installed'),onStartup:event('startup'),sendNativeMessage:async (name, message) => {
      calls.push(['native',name,message]);
      if(nativeFailure) throw new Error('native failure');
      return {ok:'true',organization:'Personal',totalUSD:'194',remainingUSD:'193.99',expires:'2026-11-28',checkedAt:'2026-11-02T11:00:00Z'};
    } }
  };
  const context = vm.createContext({chrome,URL,Date:ClockDate,Error,Promise,setTimeout:timer,clearTimeout:clearImmediate});
  vm.runInContext(fs.readFileSync(path.join(ext,'background.js'),'utf8'),context);
  const message = data => new Promise(resolve => events.message(data,{id:ID},resolve));
  return {values,calls,events,message,get elapsed() { return now - 100000; },failNative:() => nativeFailure=true};
}
test('manual sync uses native messaging, automation is opt-in, failures keep prior data', async () => {
  const w = worker(); await new Promise(setImmediate);
  assert.equal(w.calls.some(x => x[0] === 'alarm'),false);
  assert.equal((await w.message({type:'setAuto',enabled:true})).ok,false);
  assert.equal((await w.message({type:'syncCredits'})).ok,true);
  const native = w.calls.find(x => x[0] === 'native');
  assert.equal(native[2].confirmed,true); assert.equal(native[2].page.url,PAGE);
  assert.equal(w.values.autoEnabled,undefined);
  assert.equal((await w.message({type:'setAuto',enabled:true})).ok,true);
  assert.equal(w.values.autoEnabled,true);
  await w.events.alarm({name:'officialCreditRefresh'});
  assert.equal(w.calls.filter(x => x[0] === 'native').at(-1)[2].confirmed,false);
  const previous = w.values.lastSuccess;
  w.failNative(); assert.equal((await w.message({type:'syncCredits'})).ok,false);
  assert.deepEqual(w.values.lastSuccess,previous); assert.ok(w.values.lastError);
  assert.equal((await w.message({type:'setAuto',enabled:false})).ok,true);
  assert.equal(w.values.autoEnabled,false);
});

test('reader does not submit headers, partial expiry, busy pages or a partially loaded second row', () => {
  const headers = TEXT.slice(0, TEXT.indexOf('Oct 29')) + 'Personal\nOrganization';
  assert.equal(reader(PAGE, headers).read(), null);
  assert.equal(reader(PAGE, TEXT, [], true).read(), null);
  assert.equal(reader(PAGE, TEXT.replace('Nov 28, 2026', '')).read(), null);
  assert.equal(reader(PAGE, TEXT + '\nNov 1, 2026\nAvailable\n$20.00 / $20.00').read(), null);
  assert.equal(reader(PAGE, TEXT.replace('$193.99', '$200.00')).read(), null);
  const normalized = reader(PAGE, TEXT.replaceAll('$', 'US$')).read();
  assert.equal(normalized.text, TEXT);
});
const READY = {ok:true,documentId:'document-1',page:{url:PAGE,text:TEXT,organization:'Personal',hasMoreRows:false}};
test('a page taking over 30 seconds to render still synchronizes without a load-complete event', async () => {
  const w = worker({noCompleteEvent:true,read:({polls}) => polls < 50 ? {ok:false,state:'loading',documentId:'document-1'} : READY});
  const result = await w.message({type:'syncCredits'});
  assert.equal(result.ok,true);
  assert.ok(w.elapsed >= 50000);
  assert.equal(w.calls.filter(c => c[0] === 'native').length,1);
  assert.equal(w.values.syncProgress,null);
});
test('content must stabilize after changing amounts before native messaging', async () => {
  const w = worker({read:({polls}) => polls < 3 ? {...READY,page:{...READY.page,text:TEXT.replace('193.99','194.00')}} : READY});
  assert.equal((await w.message({type:'syncCredits'})).ok,true);
  assert.equal(w.calls.find(c => c[0] === 'native')[2].page.text,TEXT);
});
test('existing credit tab is read directly with no reload, navigation, new tab or close', async () => {
  const w = worker();
  assert.equal((await w.message({type:'syncCredits'})).ok,true);
  assert.equal(w.calls.some(c => ['reload','update','create','remove'].includes(c[0])),false);
});
test('slow-page timeout keeps the previous balance and gives a loading-specific message', async () => {
  const w = worker({read:() => ({ok:false,state:'loading',documentId:'document-1'})});
  const previous = {remainingUSD:'55'}; w.values.lastSuccess = previous;
  const result = await w.message({type:'syncCredits'});
  assert.equal(result.ok,false); assert.match(result.error,/3 分钟/);
  assert.deepEqual(w.values.lastSuccess,previous);
  assert.equal(w.calls.some(c => c[0] === 'native'),false);
  assert.equal(w.values.syncProgress,null);
});
test('login and persistent format failures are distinguishable', async () => {
  const login = worker({read:() => ({ok:false,state:'login',documentId:'document-1'})});
  assert.match((await login.message({type:'syncCredits'})).error,/登录已失效/);
  assert.ok(login.elapsed < 180000);
  const format = worker({read:() => ({ok:false,state:'format',documentId:'document-1'})});
  assert.match((await format.message({type:'syncCredits'})).error,/表格格式/);
});
test('simultaneous sync requests share one refresh and one native message', async () => {
  const w = worker();
  const results = await Promise.all([w.message({type:'syncCredits'}),w.message({type:'syncCredits'})]);
  assert.ok(results.every(r => r.ok));
  assert.equal(w.calls.filter(c => c[0] === 'reload').length,0);
  assert.equal(w.calls.filter(c => c[0] === 'native').length,1);
});

test('an unresponsive page message cannot strand the sync beyond its deadline', async () => {
  const w = worker({read:() => new Promise(() => {})});
  const result = await w.message({type:'syncCredits'});
  assert.equal(result.ok,false); assert.match(result.error,/3 分钟/);
  assert.ok(w.elapsed <= 185000);
  assert.equal(w.calls.some(c => c[0] === 'native'),false);
});

test('an existing non-credit platform tab is reused instead of creating another one', async () => {
  const w = worker({tabs:[{id:42,url:'https://platform.openai.com/settings/organization/billing/overview'}]});
  assert.equal((await w.message({type:'syncCredits'})).ok,true);
  const navigation = w.calls.filter(c => c[0] === 'update');
  assert.equal(navigation.length,1); assert.equal(navigation[0][1],42); assert.equal(navigation[0][2].url,PAGE);
  assert.equal(w.calls.some(c => ['create','remove','reload'].includes(c[0])),false);
});
test('credit pages take priority over other platform tabs and the active credit page is preferred', async () => {
  const w = worker({tabs:[{id:1,url:'https://platform.openai.com/docs',active:true},{id:2,url:PAGE},{id:3,url:PAGE+'?view=credits',active:true}]});
  assert.equal((await w.message({type:'syncCredits'})).ok,true);
  assert.equal(w.calls.some(c => ['create','update','reload'].includes(c[0])),false);
});
test('no platform tab creates one; background cleanup only closes a tab created by this job', async () => {
  const w = worker({tabs:[]});
  assert.equal((await w.message({type:'syncCredits'})).ok,true);
  assert.equal(w.calls.filter(c => c[0] === 'create').length,1);
  assert.equal(w.calls.some(c => c[0] === 'remove'),false);
  w.values.autoEnabled=true;
  await w.events.alarm({name:'officialCreditRefresh'});
  assert.equal(w.calls.filter(c => c[0] === 'remove').length,1);
});
test('a disconnected pre-upgrade page asks for a one-off refresh instead of forcing a reload', async () => {
  const w = worker({read:() => { throw new Error('Could not establish connection. Receiving end does not exist.'); }});
  const result = await w.message({type:'syncCredits'});
  assert.equal(result.ok,false); assert.match(result.error,/手动刷新这个标签页一次/);
  assert.equal(w.calls.some(c => ['create','update','reload','native'].includes(c[0])),false);
});

test('the visible renewal table with Inactive and dash expiry is complete, not loading', () => {
  const text = 'Credit Grants USD\nUS$194.00 / US$394.00\nReceived\nState\nBalance\nExpires\nNov 28, 2026\nAvailable\nUS$200.00 / US$200.00\nDec 28, 2026\nOct 29, 2026\nInactive\nUS$0.00 / US$194.00\n-\nPersonal\nOrganization';
  const page = reader(PAGE,text).read();
  assert.ok(page);
  assert.equal(page.organization,'Personal');
  assert.match(page.text,/Inactive/);
  assert.match(page.text,/\$200.00/);
  assert.equal(reader(PAGE,text.replace('Dec 28, 2026','')).read(),null);
  assert.equal(reader(PAGE,text.replace('Inactive','Unknown status')).read(),null);
});
