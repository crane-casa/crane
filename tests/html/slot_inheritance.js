// What an element takes by `inherit` from a parent that has a slot of the user agent's between itself and it: a details for its first summary
// and for the rest (HTML 15.5.5), a select, an optgroup and an option for all that is in them (15.5.16). For sites2_slot_inheritance_test.zig,
// and for any browser: `table()`, `ofTheText()` and `everyProperty()`.
(() => {
  const host = document.createElement('div');
  document.body.append(host);
  document.head.append(Object.assign(document.createElement('style'), { textContent: `
    @property --own { syntax: '<number>'; inherits: false; initial-value: 1 } @property --any { syntax: '*'; inherits: false; initial-value: z }
    @keyframes takes { from, to { outline-offset: inherit } }
    .a { box-sizing: border-box; outline-offset: 7px; opacity: 0.5; --own: 7; --any: q; --free: f } .b { box-sizing: inherit; outline-offset: inherit; opacity: inherit; --own: inherit; --any: inherit }
    .d { display: inherit } .flex { display: flex } .grid { display: grid } .contents { display: contents } .late { animation: takes 9s } .sheet * { box-sizing: inherit }` }));
  const $ = (name) => host.querySelector(`#${name}`);
  const says = (element) => { const style = getComputedStyle(element); return ['box-sizing', 'outline-offset', 'opacity', '--own', '--any', '--free'].map((name) => style.getPropertyValue(name).trim()).join(' '); };
  const shown = (element) => { const style = getComputedStyle(element); return `${style.display} ${style.minWidth}`; };
  const rowsOf = (rows) => rows.map(([name, html]) => { host.innerHTML = html; return `${name} | ${says(host.querySelector('.b'))}`; });

  globalThis.table = () => {
    const lines = rowsOf([
      ['option in a select', '<select class=a><option class=b>x</select>'], ['optgroup in a select', '<select class=a><optgroup class=b label=g></select>'], ['hr in a select', '<select class=a><option>x<hr class=b><option>y</select>'],
      ['option in a list box', '<select class=a multiple><option class=b>x</select>'], ['div in a list box', '<select class=a multiple><div class=b><option>x</div></select>'],
      ['option, base-select', '<select class=a style="appearance:base-select"><option class=b>x</select>'], ['button, base-select', '<select class=a style="appearance:base-select"><button class=b>q</button><option>x</select>'],
      ['summary', '<details class=a open><summary class=b>s</summary></details>'], ['second summary', '<details class=a open><summary>s</summary><summary class=b>t</summary></details>'], ['p in a details', '<details class=a open><p class=b>t</p></details>'],
      ['p in a closed details', '<details class=a><p class=b>t</p></details>'], ['details in a details', '<details class=a open><details class=b></details></details>'], ['before a summary', '<details class=a open><p class=b>t</p><summary>s</summary></details>'],
      ['span in a summary', '<details open><summary class=a><span class=b>s</span></summary></details>'], ['summary in a div', '<div class=a><summary class=b>s</summary></div>'], ['option in a div in a select', '<select><div class=a><option class=b>x</div></select>'],
      ['p in a fieldset', '<fieldset class=a><p class=b>t</p></fieldset>'], ['legend', '<fieldset class=a><legend class=b>t</legend></fieldset>'], ['span in a button', '<button class=a><span class=b>t</span></button>'], ['option in a datalist', '<datalist class=a><option class=b></datalist>'], ['p in a dialog', '<dialog class=a open><p class=b>t</p></dialog>'],
    ]);
    const line = (name, ...said) => lines.push(`${name} | ${said.join(' | ')}`);
    // The same rules below a slot and below none, in either order: a style that is kept for the one is not the other's.
    for (const order of ['div details div', 'details div details']) { host.innerHTML = order.split(' ').map((tag) => `<${tag} class=a open><p class=b>x</p></${tag}>`).join(''); line(order, ...[...host.querySelectorAll('p')].map(says)); }
    { host.innerHTML = '<div class=a id=one></div><details class=a id=two open></details><p class=b id=x>x</p>'; line('it moves', ...['one', 'two', 'one'].map((to) => { $(to).append($('x')); return says($('x')); })); }
    { host.innerHTML = '<details class=a id=v open><p class=b id=x>x</p></details>'; const said = [says($('x'))]; $('v').style.cssText = 'outline-offset: 9px; color: rgb(1, 2, 3)'; said.push(`${says($('x'))} ${getComputedStyle($('x')).color}`); $('v').className = ''; said.push(says($('x'))); line('its parent changes', ...said); }
    { host.innerHTML = '<details class=a open><p class=late id=x>x</p></details><div class=a><p class=late id=y>x</p></div>'; line('from a keyframe', getComputedStyle($('x')).outlineOffset, getComputedStyle($('y')).outlineOffset); }
    { host.innerHTML = '<details class="sheet a" open><p style="width: 100px; padding: 20px" id=x>x</p></details><div class="sheet a"><p style="width: 100px; padding: 20px" id=y>x</p></div>'; line('how wide a box is', $('x').offsetWidth, $('y').offsetWidth); }
    for (const parent of ['', 'flex', 'grid', 'contents']) { host.innerHTML = `<details class="${parent}" open><summary class=d>s</summary><p class=d>t</p><summary class=d>u</summary></details>`; line(`display: inherit, ${parent || 'block'}`, ...[...host.firstChild.children].map((child) => getComputedStyle(child).display)); }
    host.innerHTML = '<select><option class=d>x</select><select multiple class=grid><option class=d>x</select>'; line('display: inherit in a select', ...[...host.querySelectorAll('option')].map((child) => getComputedStyle(child).display));
    { host.innerHTML = '<details open id=v class=flex><summary class=d id=x>x</summary><summary class=d id=y>y</summary></details>'; const x = $('x'), both = () => [x, $('y')].filter((one) => one && one.isConnected).map((one) => getComputedStyle(one).display).join(' '); const said = [both()]; x.remove(); said.push(both()); $('v').prepend(x); said.push(both()); $('v').append(x); said.push(both()); line('the first summary is another one', ...said); }
    // What a details holds is in a block of its own, which is the item of a flex or a grid container (GitHub #1525).
    for (const [name, html] of [['grid', '<details class=grid open><summary>s</summary><span>x</span></details>'], ['flex', '<details class=flex open><summary>s</summary><span>x</span></details>'], ['contents in a grid', '<div class=grid><details class=contents open><summary>s</summary><span>x</span></details></div>'], ['contents in a flex container', '<div class=flex><details class=contents open><summary>s</summary><span>x</span></details></div>']]) { host.innerHTML = html; line(`${name}: the span, and a summary that is inline`, shown(host.querySelector('span')), (host.querySelector('summary').style.display = 'inline', shown(host.querySelector('summary')))); }
    host.innerHTML = '';
    return lines.join('\n');
  };

  // Two more elements have a slot in the text of HTML. (Chrome 160 has both, Safari 27.3 that of an optgroup but for a legend, Firefox 162 neither.)
  globalThis.ofTheText = () => { const lines = rowsOf([['option in an optgroup', '<select><optgroup class=a label=g><option class=b>x</optgroup></select>'], ['legend in an optgroup', '<select><optgroup class=a><legend class=b>l</legend></optgroup></select>'], ['option in an optgroup alone', '<optgroup class=a><option class=b>x</option></optgroup>'], ['span in an option', '<select><option class=a><span class=b>x</span></option></select>'], ['span in an option alone', '<option class=a><span class=b>x</span></option>']]); host.innerHTML = ''; return lines.join('\n'); };

  // Every longhand that there is: what a child of a details has of it by `inherit` is what a child of a host has whose shadow tree is written as
  // HTML writes that of a details. How many were asked, and those that are otherwise.
  globalThis.everyProperty = () => {
    const values = ['7px', '3', '0.25', 'rgb(1, 2, 3)', 'flex', 'block', 'hidden', 'none', 'auto', 'both', 'left', 'center', 'middle', 'end', '3s', '2 3', '50%', 'scale(2)', 'translateX(3px)', '10deg', '1 / 2', 'inset(1px)', 'path("M0 0h1")', 'url(#q)', 'a', '--q', 'all', 'multiply', 'blur(1px)', 'linear-gradient(red, blue)', 'column', 'wrap', 'strict', 'size', 'smooth', 'x mandatory', 'manual', 'fixed', 'cover', 'repeat-x', 'border-box', 'ellipsis', 'underline', 'dotted', 'thick', 'isolate', 'isolate-override', 'contain', 'pan-x', 'transform', 'preserve-3d', 'avoid', 'clone', 'thin', 'text', 'contents'];
    host.innerHTML = '<details open><summary>s</summary><p>x</p></details><div id=by-hand><summary slot=summary>s</summary><p>x</p></div>';
    const [details, by_hand] = host.children;
    by_hand.attachShadow({ mode: 'open' }).innerHTML = '<slot name=summary></slot><slot style="display: block"></slot>';
    const wrong = []; let asked = 0;
    for (const name of getComputedStyle(details)) {
      if (name.startsWith('--')) continue;
      const usual = getComputedStyle(details).getPropertyValue(name);
      const value = values.find((one) => { if (!CSS.supports(name, one)) return false; details.style.cssText = `${name}: ${one}`; const is = getComputedStyle(details).getPropertyValue(name); details.style.cssText = ''; return is !== usual; });
      if (value === undefined) continue;
      asked++;
      details.style.cssText = by_hand.style.cssText = `${name}: ${value}`;
      for (const which of [0, 1]) {
        const one = details.children[which], other = by_hand.children[which];
        one.style.cssText = other.style.cssText = `display: block; ${name}: inherit`;
        // (Lengths that the layout has worked out are another box's.)
        if (/^(width|height|block-size|inline-size|perspective-origin|transform-origin)$/.test(name)) one.style.position = other.style.position = 'absolute';
        const is = getComputedStyle(one).getPropertyValue(name), want = getComputedStyle(other).getPropertyValue(name);
        if (is !== want) wrong.push(`${name} of ${which ? 'the rest' : 'the summary'}: ${is}, not ${want}`);
        one.style.cssText = other.style.cssText = '';
      }
      details.style.cssText = by_hand.style.cssText = '';
    }
    host.innerHTML = '';
    return { asked, wrong };
  };
})();
