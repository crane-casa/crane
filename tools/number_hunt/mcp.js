// Each number in the arguments of each tool of the MCP server, with each number (tools/number_hunt.zig). This page is the client: what it sends to /ask the tool writes to the asked crane as a line, and gives back the
// line that answers it. The tools and their arguments are those that the server names, so that a new one is asked with no line written for it.
'use strict';
const at = location.origin, json = (v) => JSON.stringify(v);
let last = 0, page, known = {};
const send = async (method, params) => {
  const response = await fetch('/ask', { method: 'POST', body: `{"jsonrpc": "2.0", "id": ${++last}, "method": "${method}", "params": ${params}}` });
  if (response.status === 502) await new Promise(() => {}); // It has ended, and the tool sees it.
  return JSON.parse(await response.text());
};
// What it says, and whether that is no error.
const call = async (name, args) => {
  const { result, error } = await send('tools/call', `{"name": "${name}", "arguments": ${typeof args === 'string' ? args : json(args)}}`);
  return error ? [false, error.message] : [!result.isError, result.content.map((c) => c.text ?? '').join(' ')];
};
const inPage = (expression) => call('evaluate_script', { pageId: page, function: '() => ' + expression });
// Of the page before it has anything on it, and after.
const [empty, snapshot] = ['empty', 'full'].map((name) => `${asked.get('dir')}/${name}-${asked.get('share')}.heapsnapshot`);
// A page with something on it, and the names of what is there.
const prepare = async () => {
  await inPage(`{ ${PAGE.slice(0, PAGE.lastIndexOf(';'))}; console.log(1); fetch('/w.js'); const s = document.createElement('script'); s.src = '/w.js'; document.head.append(s); }`);
  const ids = [...(await call('take_snapshot', { pageId: page }))[1].matchAll(/uid=(\S+)/g)].map((m) => m[1]);
  const request = (await call('list_network_requests', { pageId: page }))[1].match(/reqid=(\d+)/)?.[1] ?? 1;
  // (The first one is the document.)
  known = { pageId: page, reqid: +request, uid: ids[1] ?? '1_0', from_uid: ids[0] ?? '1_0', to_uid: ids.at(-1) ?? '1_0', filePath: snapshot, baseFilePath: empty, currentFilePath: snapshot, url: at + '/asked', function: '() => 1', text: ['text'], key: 'a', action: 'accept', elements: [], logpoints: [], events: [{ type: 'text', text: 'text' }], filePaths: [snapshot], nodeId: 3, id: 1, geolocation: '1,2', extraHttpHeaders: '{}', retainedSize: '0B-', selfSize: '0B-', selector: '#box', types: ['log'], resourceTypes: ['fetch'] };
};
const open = async () => {
  const pages = [...(await call('new_page', { url: at + '/asked' }))[1].matchAll(/(\d+): .*http/g)];
  if (pages.length === 0) throw new Error('no page');
  page = +pages.at(-1)[1];
  const isFirst = Object.keys(known).length === 0;
  if (isFirst) await call('take_heapsnapshot', { pageId: page, filePath: empty });
  await prepare();
  if (isFirst) await call('take_heapsnapshot', { pageId: page, filePath: snapshot });
};

// ---- the arguments ----
const places = (schema, path = []) => [
  ...(schema.type === 'number' || schema.type === 'integer' ? [path] : []),
  ...Object.entries(schema.properties ?? {}).flatMap(([name, s]) => places(s, [...path, name])),
  ...(schema.items ? places(schema.items, [...path, '[]']) : []),
  ...[...(schema.anyOf ?? []), ...(schema.oneOf ?? [])].flatMap((s) => places(s, path)),
];
// Those that would write a file, wait for a person or have a page of their own.
const alone = new Set(['filePath', 'sourcePath', 'dialogAction', 'initScript', 'isolatedContext', 'requestFilePath', 'responseFilePath', 'uid', 'type', 'networkConditions', 'serviceWorkerId', 'handleBeforeUnload']);
const value = (schema, name, path, number, every) => {
  if (path?.length === 0) return number;
  if (!path && name in known && !(name === 'text' && schema.type === 'string')) return json(known[name]);
  switch (schema.type) {
    case 'object': return '{' + Object.entries(schema.properties ?? {}).filter(([k]) => path?.[0] === k || schema.required?.includes(k) || k === 'function' || (every && !alone.has(k))).map(([k, s]) => json(k) + ': ' + value(s, k, path?.[0] === k ? path.slice(1) : null, number, every)).join(', ') + '}';
    case 'array': return path ? '[' + value(schema.items, '', path.slice(1), number, every) + ']' : '[]';
    case 'boolean': return 'false';
    case 'number': case 'integer': return '1';
    default: return json(schema.enum?.[0] ?? 'x');
  }
};
// Texts that have numbers in them.
const texts = [['viewport', '"@x@x@"'], ['viewport', '"@x800x1"'], ['geolocation', '"@,@"'], ['logpoints', '["w.js:@ 1", "w.js:1:@ 1"]'], ...['retainedSize', 'selfSize'].flatMap((name) => ['"@-@"', '"@MB-@MB"', '"@"'].map((form) => [name, form]))];

const ask = async (tool, path, form, number, every) => {
  const [went, words] = await call(tool.name, value(tool.inputSchema, '', path, form ? form.replaceAll('@', number.replaceAll('"', '')) : number, every));
  // The page may have gone, or been set to a size or a rate that the next one is not to have.
  if (tool.name === 'emulate') await call('emulate', { pageId: page, cpuThrottlingRate: 1, viewport: '800x600x1' });
  const [there] = await inPage('[innerWidth, innerHeight, devicePixelRatio, document.body.textContent.length]');
  if (!there || ['new_page', 'close_page', 'select_page'].includes(tool.name)) await open(); else if (tool.name === 'navigate_page') await prepare();
  if (!went) throw new Error(words);
};
(async () => {
  await send('initialize', '{"protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "number_hunt", "version": "1"}}');
  await fetch('/tell', { method: 'POST', body: '{"jsonrpc": "2.0", "method": "notifications/initialized"}' });
  const { tools } = (await send('tools/list', '{}')).result;
  await open();
  const tasks = [];
  for (const tool of tools) {
    const asked = [...places(tool.inputSchema).map((path) => [path]), ...texts.filter(([name]) => name in (tool.inputSchema.properties ?? {})).map(([name, form]) => [[name], form])];
    for (const [path, form] of asked) for (const every of [false, true]) for (const number of SENT) tasks.push([`${tool.name} {${path.join('.')}}${form ? ' ' + form : ''}${every ? ' with all' : ''} with ${number}`, () => ask(tool, path, form, number, every)]);
  }
  run(tasks);
})().catch((e) => say('open ' + e));
