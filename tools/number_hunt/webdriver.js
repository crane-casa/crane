// Each command of WebDriver that has a number in its body, with each number (tools/number_hunt.zig). This page is the client, of the program that `--webdriver` names: what it sends to /ask/<path> the tool gives to that
// one's /<path>. HOLE is where the number is; a body is a text, for it has to say what no script's number is.
'use strict';
const HOLE = '@', element = 'element-6066-11e4-a52e-4f735466cecf', at = location.origin, json = (v) => JSON.stringify(v);
let session, box, authenticator;
const send = async (method, path, body, signal) => {
  const response = await fetch('/ask/' + path, { method, body: method === 'POST' ? body ?? '{}' : undefined, signal });
  const text = await response.text();
  if (response.status === 502) await new Promise(() => {}); // It has ended, and the tool sees it.
  return [response.status, JSON.parse(text).value];
};
const post = (path, body, signal) => send('POST', `session/${session}/${path}`, body, signal);
// Null for a command that has no answer after a second: it is given up here, for a page has six connections to one server and no more, and goes on there.
const within = async (command) => {
  const given = new AbortController(), answer = command(given.signal);
  const first = await Promise.race([answer, rest(1000)]);
  if (first !== undefined) return first;
  answer.catch(() => {});
  given.abort();
  return null;
};
const look = () => post('execute/sync', json({ script: 'return ' + LOOK, args: [] }));
const page = async () => {
  await post('url', json({ url: at + '/asked' }));
  await post('execute/sync', json({ script: PAGE.slice(0, PAGE.lastIndexOf(';')), args: [] }));
  box = (await post('element', json({ using: 'css selector', value: '#box' })))[1][element];
};
const start = async () => {
  session = (await send('POST', 'session', '{"capabilities": {"alwaysMatch": {}}}'))[1].sessionId;
  await page();
  const [status, made] = await post('webauthn/authenticator', '{"protocol": "ctap2", "transport": "internal", "hasResidentKey": true}');
  authenticator = status === 200 && typeof made === 'string' ? made : 'x';
};

// ---- the commands: a path, a body, and what it is where that is long ----
const commands = [], add = (path, body) => commands.push([path, body]);
for (const name of ['script', 'pageLoad', 'implicit']) {
  add('timeouts', `{"${name}": @}`);
  add('/session', `{"capabilities": {"alwaysMatch": {"timeouts": {"${name}": @}}}}`);
}
const sides = ['x', 'y', 'width', 'height'];
for (const name of sides) {
  add('window/rect', `{"${name}": @}`);
  add('window/rect', `{${sides.map((s) => `"${s}": ${s === name ? HOLE : 100}`).join(', ')}}`);
}
add('frame', '{"id": @}');
add('execute/sync', '{"script": "return [arguments[0], [arguments[0]], {a: arguments[0]}]", "args": [@]}');
add('execute/async', '{"script": "arguments[1](arguments[0])", "args": [@]}');
add('execute/sync', `{"script": "document.querySelector('#v').scrollLeft = arguments[0]; return new Date(arguments[0])", "args": [@]}`);
add('cookie', '{"cookie": {"name": "a", "value": "b", "expiry": @}}');
const pointer = (kind, actions) => add('actions', `{"actions": [{"type": "pointer", "id": "p", "parameters": {"pointerType": "${kind}"}, "actions": [${actions}]}]}`);
const move = (kind, place, more = '') => pointer(kind, `{"type": "pointerMove", ${place}, "duration": 0${more}}, {"type": "pointerDown", "button": 0${more}}, {"type": "pointerMove", "x": 3, "y": 3, "duration": 0${more}}, {"type": "pointerUp", "button": 0}`);
for (const kind of ['mouse', 'pen', 'touch']) {
  for (const origin of ['"viewport"', '"pointer"', 'BOX']) for (const place of ['"x": @, "y": 1', '"x": 1, "y": @', '"x": @, "y": @']) move(kind, `${place}, "origin": ${origin}`);
  for (const name of ['width', 'height', 'pressure', 'tangentialPressure', 'tiltX', 'tiltY', 'twist', 'altitudeAngle', 'azimuthAngle']) move(kind, '"x": 1, "y": 1', `, "${name}": @`);
  pointer(kind, '{"type": "pointerDown", "button": @}, {"type": "pointerUp", "button": @}');
  pointer(kind, '{"type": "pointerMove", "x": 9, "y": 9, "duration": @}');
}
const wheel = { x: 1, y: 1, deltaX: 1, deltaY: 1, duration: 0 };
for (const origin of ['"viewport"', 'BOX']) for (const name in wheel) add('actions', `{"actions": [{"type": "wheel", "id": "w", "actions": [{"type": "scroll", "origin": ${origin}, ${Object.keys(wheel).map((k) => `"${k}": ${k === name ? HOLE : wheel[k]}`).join(', ')}}]}]}`);
for (const kind of ['none', 'key']) add('actions', `{"actions": [{"type": "${kind}", "id": "n", "actions": [{"type": "pause", "duration": @}]}]}`);
add('webauthn/authenticator/AUTHENTICATOR/credential', '{"credentialId": "AQID", "isResidentCredential": false, "rpId": "localhost", "privateKey": "x", "signCount": @}');
add('/session', '{"capabilities": {"alwaysMatch": {"proxy": {"proxyType": "manual", "socksProxy": "127.0.0.1:1", "socksVersion": @}}}}');
add('/session', '{"capabilities": {"alwaysMatch": {"goog:chromeOptions": {"mobileEmulation": {"deviceMetrics": {"width": @, "height": @, "pixelRatio": @}}}}}}');
add('/session', '{"capabilities": {"alwaysMatch": {"goog:chromeOptions": {"args": ["--window-size=@,@"]}}}}');
for (const name of ['scale', 'shrinkTo']) add('print', `{"${name}": @}`);
add('print', '{"page": {"width": @, "height": @}, "margin": {"top": @}, "pageRanges": [@]}');
// A number where a text is meant.
for (const [path, body] of [['element', '{"using": @, "value": @}'], ['elements', '{"using": "css selector", "value": @}'], ['window', '{"handle": @}'], ['window/new', '{"type": @}'], ['url', '{"url": @}'], ['permissions', '{"descriptor": {"name": @}, "state": @}'], ['element/BOXID/value', '{"text": @}']]) add(path, body);

// What each command left behind it is taken back.
const after = { 'window/rect': ['window/rect', '{"x": 0, "y": 0, "width": 800, "height": 600}'], timeouts: ['timeouts', '{"script": 30000, "pageLoad": 300000, "implicit": 0}'], frame: ['frame', '{"id": null}'] };
const ask = async (path, body, number) => {
  // A number in a text stands there without its quotes.
  const filled = body.replaceAll('=@,@', `=${number},${number}`.replaceAll('"', '')).replaceAll(HOLE, number).replaceAll('BOX', json({ [element]: box }));
  if (path === '/session') {
    const [status, made] = await send('POST', 'session', filled);
    if (status !== 200) throw new Error(made.error);
    const other = session;
    session = made.sessionId;
    await post('url', json({ url: at + '/asked' }));
    await post('element', '{"using": "css selector", "value": "body"}');
    await look();
    await send('DELETE', 'session/' + session);
    session = other;
    return;
  }
  const command = (signal) => post(path.replace('AUTHENTICATOR', authenticator).replace('BOXID', box), filled, signal);
  // A pause that a client asks for lasts as long as it says: that session is left to it.
  const first = body.includes('"duration": @') ? await within(command) : await command();
  if (first === null) { await within((signal) => send('DELETE', 'session/' + session, undefined, signal)); return start(); }
  await look();
  if (after[path]) await post(...after[path]);
  if (path === 'actions') await send('DELETE', `session/${session}/actions`);
  if ((await look())[0] !== 200) { await send('DELETE', 'session/' + session); await start(); }
  if (first[0] !== 200) throw new Error(first[1].error);
};
(async () => {
  await start();
  const tasks = [];
  for (const [path, body] of commands) for (const number of SENT) tasks.push([`${path} ${body} with ${number}`, () => ask(path, body, number)]);
  run(tasks);
})().catch((e) => say('open ' + e));
