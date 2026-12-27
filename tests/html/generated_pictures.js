// Pictures that a style sheet puts into a page: `content: url()` of a pseudo-element, and the markers of a list (CSS Content 3 2, CSS Lists 3 3.2
// and 3.3). For sites2_generated_pictures_test.zig, and for any browser: `table()`, a promise of what is where once every picture is there.
(() => {
  const host = document.createElement('div');
  document.body.append(host);
  document.body.style.margin = '0';
  host.style.cssText = 'font: 20px/30px monospace; width: 500px';
  document.head.append(Object.assign(document.createElement('style'), { textContent: 'ul { margin: 0; padding: 0 } .flex { display: flex } .narrow { width: 70px } .rtl { direction: rtl; width: 200px } .centre { text-align: center; width: 200px }' }));
  const svg = (more) => `url("data:image/svg+xml,${encodeURIComponent(`<svg xmlns='http://www.w3.org/2000/svg' ${more}><rect width='100%' height='100%'/></svg>`)}")`;
  const icon = svg("width='50' height='40'"), small = svg("width='20' height='10'");
  // A letter is 12 px wide in each of them; a pixel more or less is the font's.
  const near = (n) => Math.round(n);
  const letter = () => { const box = document.getElementById('t').firstChild, range = document.createRange(); range.selectNodeContents(box); const its = range.getClientRects()[0], around = host.getBoundingClientRect(); return `${near(its.x - around.x)}`; };
  const wait = async () => { for (let n = 0; n < 6; n++) await new Promise((next) => setTimeout(next, 20)); };

  globalThis.table = async () => {
    const lines = [];
    const says = () => `${letter()}, ${near(document.getElementById('t').getBoundingClientRect().width)}, ${near(host.getBoundingClientRect().height)}`;
    // Where the letter begins, how wide its span is, and how high all of it.
    const row = async (name, css, around = '%') => { host.innerHTML = `<style>${css.includes('{') ? css : `#t::before { ${css} }`}</style>${around.replace('%', '<span id=t>x</span>')}`; await wait(); lines.push(`${name} | ${says()}`); };
    await row('a picture', `content: ${icon}`);
    await row('behind the letter', `#t::after { content: ${icon} }`);
    await row('between two strings', `content: "a" ${icon} "b"`);
    await row('two', `content: ${icon} ${small}`);
    await row('two and a string', `content: ${icon} " " ${small}`);
    await row('without a size of its own', `content: ${svg('')}`);
    await row('with a ratio alone', `content: ${svg("viewBox='0 0 40 20'")}`, '<div style="width: 400px">%</div>');
    await row('a width and a height of the pseudo-element', `content: ${icon}; width: 20px; height: 10px`);
    await row('inline-block', `content: ${icon}; display: inline-block; padding: 1px; margin-right: 3px`);
    await row('inline-block with a width and a height', `content: ${icon}; display: inline-block; width: 20px; height: 10px`);
    await row('block', `content: ${icon}; display: block`);
    await row('floated', `content: ${icon}; float: left`);
    await row('absolute', `content: ${icon}; position: absolute`);
    lines.push(`and its computed width | ${getComputedStyle(document.getElementById('t'), '::before').width}`);
    await row('image-set()', `content: image-set(${icon} 1x)`);
    await row('with a text for it', `content: ${icon} / "icon"`);
    await row('from right to left', `content: ${icon}`, '<div class=rtl>%</div>');
    await row('in the middle', `content: ${icon}`, '<div class=centre>%</div>');
    await row('where there is no room for the letter', `content: ${icon}; padding-left: 15px`, '<div class=narrow>%</div>');
    await row('an item of a flex container', `.flex::before { content: ${icon} }`, '<div class=flex>%</div>');
    await row('of a size that a rule says', `content: ${icon}; font-size: 40px`);
    await row('list-style-image, outside', `ul { list-style: outside ${icon} }`, '<ul><li>%</li></ul>');
    await row('::marker, inside', `li::marker { content: ${icon} }`, '<ul style="list-style-position: inside"><li>%</li></ul>');
    await row('::marker, inside, with a string', `li::marker { content: ${icon} "ab" }`, '<ul style="list-style-position: inside"><li>%</li></ul>');
    await row('::marker, outside', `li::marker { content: ${icon} }`, '<ul><li>%</li></ul>');
    await row('a list item with nothing in it', `ul { list-style: inside ${icon} }`, '<ul><li></li></ul>%');
    // Sizes that a drawing has in part, and a raster.
    const wide = svg("width='50'"), high = svg("height='40'"), held = svg("width='50' viewBox='0 0 40 20'"), ratio = svg("viewBox='0 0 40 20'"), marked = (css) => `ul { list-style: ${css} }`, own = (css, where) => `ul { list-style-position: ${where} } li::marker { content: ${css} }`, item = '<ul><li>%</li></ul>';
    for (const [name, picture] of [['a width alone', wide], ['a height alone', high], ['a width and a ratio', held], ['without a size of its own', svg('')], ['with a ratio alone', ratio]]) {
      await row(`${name}`, `content: ${picture}`, '<div style="width: 400px">%</div>');
      await row(`${name}: ::marker, outside`, own(picture, 'outside'), item);
      if (picture !== ratio) await row(`${name}: ::marker, inside`, own(picture, 'inside'), item);
    }
    await row('a width and a ratio: list-style-image, outside', marked(`outside ${held}`), item);
    await row('a raster', 'content: url(data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAABQAAAAKCAIAAAA7N+mxAAAAFElEQVR4nGP4z8BAEmIYVTyqGCcCAAZ6A/3n1iEHAAAAAElFTkSuQmCC)');
    await row('image-set() with two', `content: image-set(${icon} 1x, ${small} 2x)`);
    // Where it stands on its line, and in other boxes.
    for (const where of ['top', 'bottom', '-10px']) await row(`vertical-align: ${where}`, `content: ${icon}; vertical-align: ${where}`);
    await row('block, to the right', `content: ${icon}; display: block; text-align: right`, '<div style="width: 200px">%</div>');
    await row('block, of a height', `content: ${icon}; display: block; height: 10px`);
    await row('table-cell', `content: ${icon}; display: table-cell`);
    await row('held to a width', `content: ${icon}; display: inline-block; max-width: 10px`);
    await row('on a line of a height', `content: ${icon}; line-height: 80px`);
    await row('where no line ends', `content: ${icon}`, '<div style="width: 55px; white-space: nowrap">%</div>');
    await row('between two words', `#u::before { content: ${icon} }`, '<div style="width: 90px">abc<span id=u></span><span id=t>def</span></div>');
    await row('a counter before it', `#t { counter-increment: c } #t::before { content: counter(c) ${icon} "." }`);
    await row('a space behind it', `content: ${icon}`, '<span id=t> x</span>');
    await row('a summary', `summary::marker { content: ${icon} }`, '<details><summary>%</summary></details>');
    // Beside an item, on its first line.
    const beside = marked(`outside ${icon}`);
    await row('outside, nothing in the item', beside, '<ul><li></li></ul>%');
    await row('outside, white space in the item', beside, '<ul><li> </li></ul>%');
    await row('outside, two lines', beside, '<ul><li>%<br>y</li></ul>');
    await row('outside, from right to left', beside, '<ul dir=rtl style="width: 200px"><li>%</li></ul>');
    await row('outside, a flex container as the item', `${beside} li { display: flex }`, item);
    await row('outside, an item that clips', `${beside} li { overflow: hidden }`, item);
    await row('outside, an item of a height', `${beside} li { height: 10px }`, item);
    await row('outside, an item with a padding', `${beside} li { padding: 5px 0 0 20px }`, item);
    await row('outside, larger letters in the item', `${beside} li span { font-size: 60px; line-height: 80px }`, item);
    await row('outside, a float before the letter', beside, '<ul><li><div style="float: left; width: 30px; height: 10px"></div>%</li></ul>');
    await row('outside, a positioned box before the letter', beside, '<ul><li><div style="position: absolute; width: 30px; height: 10px"></div>%</li></ul>');
    await row('outside, a block behind the letter', beside, '<ul><li>%<div>y</div></li></ul>');
    await row('outside, a marker with a string too', own(`${icon} "abc"`, 'outside'), item);
    await row('outside, one that no list-style shows', `ul { list-style: none } li::marker { content: ${icon} }`, '<ul><li></li></ul>%');
    await row('a list picture that does not come, of no type', 'ul { list-style: outside none url(data:image/png;base64,AAAA) }', item);
    {
      host.innerHTML = `<style>#t::before { content: ${icon} }</style><span id=t>x</span>`; await wait();
      const around = host.getBoundingClientRect(), at = document.elementFromPoint(around.x + 25, around.y + 20);
      lines.push(`what is at the picture | ${at && (at.id || at.localName)}`);
    }
    {
      // As large by the load event as ever, also one that was asked for as a background before.
      const f = document.createElement('iframe'), loaded = new Promise((done) => { globalThis.heard = done; });
      f.srcdoc = `<!doctype html><style>body { margin: 0; font: 20px/30px monospace } ul { margin: 0; padding: 0 } p { background: ${icon} } #t::before { content: ${icon} } li { list-style-position: inside } li::marker { content: ${small} }</style><body><p></p><span id=t>x</span><ul><li><b id=u>y</b></ul><script>onload = () => parent.heard([t.getBoundingClientRect().width, u.getBoundingClientRect().x].map(Math.round).join(', '))</` + 'script>';
      host.replaceChildren(f);
      lines.push(`at the load event | ${await loaded}`);
    }
    // What changes.
    const change = async (name, css, ...changes) => { host.innerHTML = `<style>${css}</style><span id=t>x</span>`; await wait(); const said = [says()]; for (const one of changes) { one(document.getElementById('t')); await wait(); said.push(says()); } lines.push(`${name} | ${said.join(' | ')}`); };
    await change('a rule that names another one', `#t::before { content: ${icon} } #t.on::before { content: ${small} }`, (t) => { t.className = 'on'; }, (t) => { t.className = ''; });
    await change('a string takes its place', `#t::before { content: ${icon} } #t.on::before { content: "ab" }`, (t) => { t.className = 'on'; }, (t) => { t.className = ''; });
    await change('it goes, and comes back', `#t.on::before { content: ${icon} }`, (t) => { t.className = 'on'; }, (t) => { t.className = ''; }, (t) => { t.className = 'on'; });
    await change('its rule goes', `#t::before { content: ${icon} }`, () => { host.firstChild.remove(); });
    { const heard = [], observer = new ResizeObserver((entries) => heard.push(near(entries[0].contentRect.width))); host.innerHTML = `<style>#t::before { content: ${svg("width='70' height='10'")} }</style><b id=t style="display: inline-block; font-weight: normal">x</b>`; observer.observe(document.getElementById('t')); await wait(); await wait(); observer.disconnect(); lines.push(`what a ResizeObserver hears last | ${heard.pop()}`); }
    host.innerHTML = '';
    return lines.join('\n');
  };
})();
