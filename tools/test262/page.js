// A page of the test262 run (tools/test262/main.zig): each of its tests in the realm of a frame of its own, one after the other. The
// outcomes go to the server, "pass" or what went wrong, and with them the picture that holds this page's load event.

// "TypeError: x is not a function", from whichever realm it is.
const describe = (error, message) => {
  try {
    if (error === null || error === undefined) return String(message);
    const maker = typeof error === 'object' || typeof error === 'function' ? (error.constructor && error.constructor.name) || error.name : typeof error;
    return maker + ': ' + (typeof error === 'object' && 'message' in error ? error.message : String(error));
  } catch (unreadable) { return 'an error that cannot be read: ' + message; }
};

// What a host gives the tests (INTERPRETING.md, "Host-Defined Functions"), for the realm of `window`.
function host(window, document) {
  const evalScript = (text) => {
    let caught;
    const was = window.onerror;
    window.onerror = (message, url, line, column, error) => { caught ??= { error }; return true; };
    const script = document.createElement('script');
    script.textContent = text;
    document.documentElement.append(script);
    script.remove();
    window.onerror = was;
    if (caught) throw caught.error;
  };
  return {
    global: window, evalScript, IsHTMLDDA: document.all,
    // A page has no collector to call. The tests that ask for one know what this is.
    gc() { if (typeof window.gc === 'function') window.gc(); else throw new window.Error('no collection'); },
    detachArrayBuffer(buffer) { structuredClone(buffer, { transfer: [buffer] }); },
    createRealm() {
      const frame = document.createElement('iframe');
      document.documentElement.append(frame);
      return frame.contentWindow.$262 = host(frame.contentWindow, frame.contentDocument);
    },
  };
}

const within = (promise, ms) => Promise.race([promise, new Promise((resolve) => setTimeout(resolve, ms, 'no end after ' + ms + ' ms'))]);
const address = (path) => '/test/' + path.split('/').map(encodeURIComponent).join('/');

async function outcomeOf(test) {
  const frame = document.createElement('iframe');
  document.body.append(frame);
  const window = frame.contentWindow, doc = frame.contentDocument;
  // import() in a script goes by its document's address.
  const base = doc.createElement('base');
  base.href = address(test.name.split('/').slice(0, -1).join('/')) + '/';
  doc.head.append(base);
  let error = null, finish;
  const finished = new Promise((resolve) => { finish = resolve; });
  window.onerror = (message, url, line, column, thrown) => { error ??= describe(thrown, message); if (test.async) finish(error); return true; };
  window.print = (message) => {
    message = String(message);
    if (message === 'Test262:AsyncTestComplete') finish(null);
    else if (message.startsWith('Test262:AsyncTestFailure')) finish(message.slice(25));
  };
  window.$262 = host(window, doc);
  const run = (text) => { const script = doc.createElement('script'); script.textContent = text; doc.documentElement.append(script); };
  if (!test.raw) for (const file of ['assert.js', 'sta.js', ...(test.async ? ['doneprintHandle.js'] : []), ...test.includes]) run(HARNESS[file]);
  if (error) { frame.remove(); return 'its harness: ' + error; }
  let outcome;
  if (test.module) {
    const script = doc.createElement('script');
    script.type = 'module';
    script.src = address(test.name);
    const over = new Promise((resolve) => { script.onload = () => resolve(null); script.onerror = () => resolve('its script was not loaded'); });
    doc.documentElement.append(script);
    outcome = await within(test.async ? finished : over, 10000);
    // An error of its evaluation is reported behind its load event.
    if (!test.async) await new Promise((resolve) => setTimeout(resolve, 0));
  } else {
    run((test.strict ? '"use strict";\n' : '') + test.text);
    outcome = test.async && !error ? await within(finished, 10000) : null;
  }
  outcome = error ?? outcome;
  frame.remove();
  if (!test.negative) return outcome ?? 'pass';
  const { phase, type } = test.negative;
  if (outcome === null) return 'no ' + type + ' at its ' + phase;
  // (A module that does not parse or link says no more than that.)
  if (outcome.startsWith(type + ':') || outcome === 'its script was not loaded' && phase !== 'runtime') return 'pass';
  return 'not a ' + type + ': ' + outcome;
}

(async () => {
  const outcomes = [];
  for (const test of TESTS) {
    try { outcomes.push(await outcomeOf(test)); } catch (error) { outcomes.push('the page: ' + error); }
  }
  await fetch('/outcomes?load=' + LOAD, { method: 'POST', body: JSON.stringify(outcomes) });
  document.body.textContent = outcomes.length;
})();
