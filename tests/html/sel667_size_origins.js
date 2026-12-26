// What a font size comes from, a keyword or a length, goes down to the elements in it, also where it is as large as before (GitHub #1490): a text in monospace alone
// is 13px large where the size around it is `medium`, and 16px where that is a length of 16px. Each step gives the `div` another size, and says how large the text of a
// <code> two elements below it is then. (tests/html/sel667_size_origins_test.zig; a browser runs it as it stands.)
//
// Chrome 160 and Safari 27.3 have all of these. Firefox 162 has those where the size around the text is another one than before: where it stays as large, it keeps what
// the text had. (On Linux its `medium` of monospace is 12px.)
globalThis.sizeOrigins = () => {
  const place = document.createElement('div');
  place.innerHTML = '<div><p><code style="font-family: monospace">x</code></p></div><div><p><code style="font-family: monospace">x</code></p></div>';
  document.body.append(place);
  const [e, other] = place.children, [size, beside] = [e, other].map((b) => getComputedStyle(b.querySelector('code'))), root = document.documentElement, l = [];
  const say = (name, step) => { step(); l.push(`${name}: ${size.fontSize}`); };
  say('nothing', () => {});
  say('16px', () => { e.style.fontSize = '16px'; });
  l.push(`an element beside it that says nothing: ${beside.fontSize}`);
  say('nothing again', () => { e.style.fontSize = ''; });
  say('16px once more', () => { e.style.fontSize = '16px'; });
  say('medium', () => { e.style.fontSize = 'medium'; });
  say('16px around it', () => { e.style.fontSize = ''; place.style.fontSize = '16px'; });
  say('medium around it', () => { place.style.fontSize = 'medium'; });
  say('18px', () => { e.style.fontSize = '18px'; });
  say('large, which is 18px', () => { e.style.fontSize = 'large'; });
  say('18px again', () => { e.style.fontSize = '18px'; });
  say('a variable of 16px', () => { root.style.setProperty('--size', '16px'); e.style.fontSize = 'var(--size)'; });
  say('the variable is no size', () => { root.style.setProperty('--size', 'none of these'); });
  say('the variable is medium', () => { root.style.setProperty('--size', 'medium'); });
  say('the variable is 16px again', () => { root.style.setProperty('--size', '16px'); });
  say('by the shorthand', () => { e.style.font = 'medium serif'; });
  say('and 16px by it', () => { e.style.font = '16px serif'; });
  say('all of it unset', () => { e.style.all = 'unset'; e.style.display = 'block'; });
  place.remove(); root.style.removeProperty('--size'); return l.join('\n');
};
