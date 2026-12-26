// How high an empty element in a shadow tree is, whose host is editable or not (HTML 6.8.1, 6.8.4; GitHub #1261): one that says itself that it is editable keeps a line for the caret, and nothing
// in a shadow tree is editable for its host's sake. (tests/html/sel667_editable_in_shadow_test.zig; a browser runs it as it stands.)
globalThis.editableInShadow = () => {
  const at = document.createElement('div'), said = []; at.style.cssText = 'font: 16px/20px serif'; document.body.append(at);
  for (const host of ['', 'contenteditable', 'contenteditable=plaintext-only', 'contenteditable=false']) {
    const row = (html, pick = 'e') => { at.innerHTML = `<div ${host}></div>`; const root = at.firstChild.attachShadow({ mode: 'open' }); root.innerHTML = html; const e = root.getElementById(pick); return `${e.offsetHeight}${e.isContentEditable ? ' editable' : ''}`; };
    said.push(`${host || 'no attribute'}: ${[row('<div id=e contenteditable></div>'), row('<div id=e contenteditable=plaintext-only></div>'), row('<div id=e></div>'), row('<div id=e contenteditable=false></div>'), row('<div id=e contenteditable=inherit></div>'), row('<section><div id=e contenteditable></div></section>'), row('<section contenteditable><div id=e></div></section>'), row('<section contenteditable><div id=e contenteditable></div></section>'), row('<section contenteditable=false><div id=e contenteditable></div></section>'), row('<span id=e contenteditable style="display: inline-block"></span>')].join(', ')}`);
  }
  // A tree in a tree, and an attribute that comes and goes, of the element and of the host.
  at.innerHTML = '<div contenteditable></div>'; const outer = at.firstChild, root = outer.attachShadow({ mode: 'open' }); root.innerHTML = '<div id=h contenteditable></div>'; const h = root.firstChild, inner = h.attachShadow({ mode: 'open' }); inner.innerHTML = '<p id=e contenteditable style="margin: 0"></p>'; const e = inner.firstChild, steps = [e.offsetHeight];
  outer.removeAttribute('contenteditable'); steps.push(e.offsetHeight); h.contentEditable = 'false'; steps.push(e.offsetHeight); e.contentEditable = 'false'; steps.push(e.offsetHeight); e.contentEditable = 'true'; steps.push(e.offsetHeight); h.contentEditable = 'true'; steps.push(e.offsetHeight); e.textContent = 'x'; steps.push(e.offsetHeight); e.textContent = ''; steps.push(e.offsetHeight); e.removeAttribute('contenteditable'); steps.push(e.offsetHeight);
  said.push(`steps: ${steps}`); at.remove(); return said.join('\n');
};
