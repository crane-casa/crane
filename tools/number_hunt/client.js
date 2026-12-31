// Each command of the DevTools protocol that has a number in its parameters, with each number, to a page, a worker and the browser (tools/number_hunt.zig). This page is the client: the crane that is asked is another
// one, at the address that the page is given, and PROTOCOL is its protocol's own description, so that a new command is asked with no line written for it. A command is sent with the parameters that it must have, and with
// all of them; what it names (a node, a frame, a script, a stream) is there.
'use strict';
// As they stand in the message, for JSON has more than a script's numbers: past every double, and past every integer.
const SENT = '1e999 -1e999 1.7976931348623157e308 1e300 3.5e38 1e38 3e9 -1e300 5e-324 1e-300 1e-7 -0.0 0 0.5 -0.5 -1 30000 65535 65536 2147483647 2147483648 -2147483648 4294967295 4294967296 9007199254740991 9007199254740992 9223372036854775808 -9223372036854775808 18446744073709551616 1e18 8.64e15 "nan"'.split(' ');
// What would end the crane or take away what is asked, and one that makes it slow, which is what it is for.
const LEFT = new Set(['Browser.close', 'Browser.crash', 'Browser.crashGpuProcess', 'Page.crash', 'Page.close', 'Target.closeTarget', 'Target.disposeBrowserContext', 'Emulation.setCPUThrottlingRate']);
const DOMAINS = Object.fromEntries(PROTOCOL.map((d) => [d.domain, d])), at = location.origin;

// ---- the parameters ----
const typeOf = (domain, spec) => {
  while (spec.$ref) { const name = spec.$ref.split('.'); if (name.length > 1) domain = name[0]; spec = DOMAINS[domain].types.find((t) => t.id === name.at(-1)); }
  return [domain, spec];
};
const isNumber = (type) => type === 'integer' || type === 'number';
const places = (domain, props, path = [], out = []) => {
  if (path.length > 5) return out;
  for (const p of props) {
    let here = [...path, p.name], [d, s] = typeOf(domain, p);
    while (s.type === 'array') { here = [...here, '[]']; [d, s] = typeOf(d, s.items); }
    if (isNumber(s.type)) out.push(here);
    if (s.type === 'object') places(d, s.properties ?? [], here, out);
  }
  return out;
};
// `path` is where the number goes: empty for this value itself, null where it is not on the way.
const value = (domain, spec, name, path, form, depth) => {
  const [d, s] = typeOf(domain, spec);
  if (path?.length === 0) return form.number;
  if (path === null && name in known) return JSON.stringify(known[name]);
  if (s.type === 'object') return depth > 5 ? '{}' : object(d, s.properties ?? [], path, form, depth + 1);
  if (s.type === 'array') return path === null ? '[]' : '[' + value(d, s.items, '', path.slice(1), form, depth) + ']';
  if (s.type === 'boolean') return 'true';
  if (isNumber(s.type) || s.type === 'any') return '1';
  return JSON.stringify(s.enum ? s.enum[name === 'type' ? form.turn % s.enum.length : 0] : 'x');
};
// Those that cannot stand beside others, or name what is not there.
const alone = new Set(['uniqueContextId', 'browserContextId', 'executionContextName', 'partitionKey', 'cmtgKeys', 'activeCmtgKeyIndex', 'generateCmtgKeyOnNextOperation']);
const object = (domain, props, path, form, depth = 0) => '{' + props.filter((p) => {
  const on = path?.length > 0 && path[0] === p.name;
  if (!p.optional || on || p.name === 'rpId' || ((domain === 'Network' || domain === 'Storage') && p.name === 'domain')) return true;
  return form.every && depth < 2 && !alone.has(p.name);
}).map((p) => JSON.stringify(p.name) + ': ' + value(domain, p, p.name, path?.length > 0 && path[0] === p.name ? path.slice(1) : null, form, depth)).join(', ') + '}';

// ---- the crane that is asked ----
let socket, last = 0, key, page, worker, target, known = {}, told = {};
const waiting = new Map(), heard = new Map();
const connect = () => new Promise((open, no) => {
  socket = new WebSocket(asked.get('at'));
  socket.onopen = open;
  socket.onerror = no;
  socket.onmessage = (e) => {
    const m = JSON.parse(e.data);
    // (A number past every double makes the whole message an error, without the command's number.)
    if (m.method) return heard.get(m.method)?.(m.params, m.sessionId);
    const n = m.id ?? last;
    waiting.get(n)?.(m);
    waiting.delete(n);
  };
});
// (One that has no answer keeps the page waiting, and the tool gives the crane up.)
const send = (method, params = '{}', session) => new Promise((r) => {
  waiting.set(++last, r);
  socket.send(`{"id": ${last}, "method": "${method}", "params": ${typeof params === 'string' ? params : JSON.stringify(params)}${session ? `, "sessionId": "${session}"` : ''}}`);
});
const result = async (...command) => (await send(...command)).result ?? {};
// An event of `session`, or nothing after two seconds.
const event = (name, session) => Promise.race([new Promise((r) => heard.set(name, (p, s) => { if (session === undefined || s === session) { heard.delete(name); r(p); } })), rest(2000)]);
const evaluate = (expression, session = page) => send('Runtime.evaluate', { expression, returnByValue: true }, session);

// What the numbers work on, laid out and watched.
const PAGE = `document.body.innerHTML = '<div id=box style="overflow:auto;width:50px;height:50px"><p style="width:900px;height:900px">text</p></div><style>p{color:red}</style><canvas id=c></canvas><div id=v style="width:50vw;height:calc(10vh + 1vmin);font-size:2vmax;padding:1%;position:sticky;container-type:inline-size"><i style="width:50cqw;display:block">v</i></div><img id=im sizes="50vw" srcset="data:,a 100w, data:,b 9000w"><svg id=s><path d="M0 0L9 9"/></svg>'; document.body.style.height = '5000px'; window.seen = []; new IntersectionObserver((e) => seen.push(e[0].intersectionRatio), { rootMargin: '10%' }).observe(document.querySelector('#v')); new ResizeObserver((e) => seen.push(e[0].contentRect.width)).observe(document.querySelector('#v')); 1`;
// What a number may have changed is read behind it.
const LOOK = `(() => { const box = document.querySelector('#box') ?? document.documentElement; matchMedia('(min-width: 10px) and (min-resolution: 2dppx) and (min-device-aspect-ratio: 1/2)').matches; for (const n of ['wheel', 'pointermove', 'mousemove', 'touchstart', 'touchmove', 'keydown', 'scroll']) window['on' + n] ??= (e) => { window.heard = [e.clientX, e.pageX, e.deltaX, e.width, e.touches?.[0]?.radiusX, e.timeStamp, e.getCoalescedEvents?.().length]; }; const v = document.querySelector('#v') ?? box, vs = getComputedStyle(v); try { navigator.geolocation.getCurrentPosition((p) => seen.push(JSON.stringify(p.coords), p.timestamp), () => {}); } catch {} fetch('/w.js').then((r) => r.text()).then((t) => seen.push(t.length), () => {}); document.cookie; scrollBy(0, 1); return [vs.width, vs.height, vs.fontSize, vs.paddingLeft, v.getBoundingClientRect().height, document.querySelector('#im')?.currentSrc, navigator.hardwareConcurrency, navigator.maxTouchPoints, screen.width, screen.availHeight, screen.orientation?.angle, innerWidth, innerHeight, outerWidth, devicePixelRatio, visualViewport.width, visualViewport.scale, scrollX, scrollY, box.offsetWidth, box.scrollTop, Date.now(), performance.now(), new Date().getTimezoneOffset(), document.elementFromPoint(5, 5)?.id].join(); })()`;

const start = async () => {
  await connect();
  const pair = await crypto.subtle.generateKey({ name: 'ECDSA', namedCurve: 'P-256' }, true, ['sign']);
  key = btoa(String.fromCharCode(...new Uint8Array(await crypto.subtle.exportKey('pkcs8', pair.privateKey))));
  target = (await result('Target.createTarget', { url: at + '/asked' })).targetId;
  page = (await result('Target.attachToTarget', { targetId: target, flatten: true })).sessionId;
  await rest(300);
  const begun = event('Target.attachedToTarget');
  await send('Target.setAutoAttach', { autoAttach: true, waitForDebuggerOnStart: false, flatten: true }, page);
  await evaluate("window.w = new Worker('/w.js'); 0");
  worker = (await begun)?.sessionId;
  if (!worker) throw new Error('the asked page has no worker');
  const keep = (name, key, of) => heard.set(name, (p, s) => { if (s === page) told[key] = of(p); });
  keep('Runtime.executionContextCreated', 'contextId', (p) => p.context.id);
  keep('CSS.styleSheetAdded', 'styleSheetId', (p) => p.header.styleSheetId);
  keep('Debugger.scriptParsed', 'scriptId', (p) => p.scriptId);
  await send('Browser.grantPermissions', { permissions: ['geolocation'] });
  told.windowId = (await result('Browser.getWindowForTarget', { targetId: target })).windowId ?? 1;
  for (const d of 'Page Runtime DOM CSS Log Network Debugger Overlay Animation Accessibility DOMStorage IndexedDB Audits WebAuthn HeapProfiler Profiler Security'.split(' ')) await send(d + '.enable', '{}', page);
  for (const d of 'Runtime Log Network Debugger HeapProfiler Profiler'.split(' ')) await send(d + '.enable', '{}', worker);
  told.authenticatorId = (await result('WebAuthn.addVirtualAuthenticator', { options: { protocol: 'ctap2', transport: 'internal', hasResidentKey: true } }, page)).authenticatorId ?? 'x';
};
// The page as it was at the start, and the names of what is in it.
const fresh = async () => {
  if ((await evaluate('location.href')).result?.result?.value !== at + '/asked') { await send('Page.navigate', { url: at + '/asked' }, page); await rest(200); }
  await evaluate(PAGE);
  await send('DOM.getDocument', { depth: -1 }, page);
  const box = (await send('Runtime.evaluate', { expression: "document.querySelector('#box')" }, page)).result?.result?.objectId;
  known = { frameId: target, targetId: target, origin: at, expression: '1', functionDeclaration: '() => 1', url: at + '/asked', urlPattern: '*://*/*', domain: '127.0.0.1', path: '/', sameSite: 'Lax', sourceScheme: 'NonSecure', secure: false, rpId: 'localhost', privateKey: key, userHandle: 'AQID', credentialId: 'AQID', isResidentCredential: false, startLine: 0, startColumn: 0, endLine: 0, endColumn: 1, ruleText: 'a{color:red}', selector: 'b', executionContextId: told.contextId ?? 1, ...told };
  if (box) {
    known.objectId = box;
    known.nodeId = (await result('DOM.requestNode', { objectId: box }, page)).nodeId ?? 1;
    known.backendNodeId = (await result('DOM.describeNode', { objectId: box }, page)).node?.backendNodeId ?? 1;
  }
};

// What some commands are about: a request that waits, a script that stands still, a stream, a search. The function that puts it away again, if there is one.
const STANDING = new Set(['continueToLocation', 'evaluateOnCallFrame', 'setVariableValue', 'stepInto', 'stepOver', 'setBreakpoint', 'setBlackboxedRanges', 'getPossibleBreakpoints'].map((n) => 'Debugger.' + n));
const ready = async (method, on) => {
  const session = on === 'worker' ? worker : page;
  if (method === 'Fetch.fulfillRequest' || method === 'Fetch.continueResponse') {
    const paused = event('Fetch.requestPaused', page);
    await send('Fetch.enable', { patterns: [{ requestStage: method === 'Fetch.fulfillRequest' ? 'Request' : 'Response' }] }, page);
    await evaluate("fetch('/w.js?x').then((r) => [r.status, r.text()]).catch(() => {}); 1");
    known.requestId = (await paused)?.requestId ?? 'x';
    return () => send('Fetch.disable', '{}', page);
  }
  if (STANDING.has(method) && on !== 'browser') {
    const paused = event('Debugger.paused', session);
    await evaluate('setTimeout(function f() { let a = 1; debugger; a = 2; }); 1', session);
    const frame = (await paused)?.callFrames[0];
    if (frame) { known.callFrameId = frame.callFrameId; known.scriptId = frame.location.scriptId; }
    return async () => { await send('Debugger.disable', '{}', session); await send('Debugger.enable', '{}', session); };
  }
  if (method === 'IO.read') known.handle = (await result('Network.loadNetworkResource', { frameId: target, url: at + '/w.js', options: { disableCache: true, includeCredentials: false } }, page)).resource?.stream ?? 'x';
  if (method === 'DOM.getSearchResults') known.searchId = (await result('DOM.performSearch', { query: 'p' }, page)).searchId ?? 'x';
};

let stood;
const ask = async (on, method, command, path, form) => {
  const [domain] = method.split('.'), session = { page, worker }[on], place = on + method + path;
  if (stood !== place) await fresh();
  stood = place;
  const over = await ready(method, on);
  const answer = await send(method, object(domain, command.parameters, path, form), session);
  await over?.();
  const made = answer.result ?? {};
  if (method === 'Target.createTarget' && made.targetId) {
    const other = (await result('Target.attachToTarget', { targetId: made.targetId, flatten: true })).sessionId;
    await evaluate(LOOK, other);
    await send('Target.closeTarget', { targetId: made.targetId });
  }
  if (method === 'Target.createBrowserContext' && made.browserContextId) await send('Target.disposeBrowserContext', made);
  await evaluate(LOOK);
  if (on === 'worker') await evaluate("fetch('/w.js').catch(() => {}); 1", worker);
  // What it set is taken back behind the last number: the next command's page is slow or has no size otherwise.
  if (form.number === SENT.at(-1)) {
    if (domain === 'Emulation') for (const name of ['clearDeviceMetricsOverride', 'clearGeolocationOverride', 'clearIdleOverride']) await send('Emulation.' + name, '{}', page);
    if (domain === 'Network') await send('Network.emulateNetworkConditions', { offline: false, latency: 0, downloadThroughput: -1, uploadThroughput: -1 }, page);
    if (domain === 'HeapProfiler' && session) await send('HeapProfiler.stopSampling', '{}', session);
  }
  if (answer.error) throw new Error(answer.error.message ?? answer.error.code);
};

// The tasks of every command that this crane has where it is sent to: each is sent once without a parameter, for its own description of the protocol has those too that it does not have.
const tasksOf = async () => {
  const tasks = [];
  let absent = 0;
  for (const on of ['page', 'worker', 'browser']) for (const { domain, commands = [] } of PROTOCOL) for (const command of commands) {
    const method = domain + '.' + command.name, its = LEFT.has(method) ? [] : places(domain, command.parameters ?? []);
    if (its.length === 0) continue;
    if ((await send(method, '{}', { page, worker }[on])).error?.code === -32601) { absent++; continue; }
    for (const path of its) for (let turn = 0; turn < (domain === 'Input' ? 4 : 1); turn++) for (const every of [false, true]) for (const number of SENT)
      tasks.push([`${on} ${method} {${path.join('.')}}${every ? ' with all' : ''}${turn ? ' ' + turn : ''} with ${number}`, () => ask(on, method, command, path, { number, every, turn })]);
  }
  return [tasks, absent];
};
(async () => {
  await start();
  const [tasks, absent] = await tasksOf();
  run(tasks, [...LEFT, `and ${absent} commands of a page, a worker or the browser that this crane does not have there`]);
})().catch((e) => say('open ' + e));
