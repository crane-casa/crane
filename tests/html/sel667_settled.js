// Pages of five issues of the layout, each as its issue has it, with rows beside it: tests/html/sel667_settled_test.zig. A browser runs this file as it stands.
const round = (n, to = 1) => Math.round(n * to) / to;
const body = document.body;
const put = (html) => { body.style.cssText = 'margin: 0'; body.innerHTML = html; return body.firstElementChild; };
const at = (element, to = 1) => { const box = element.getBoundingClientRect(); return [box.x, box.y, box.width, box.height].map((n) => round(n, to)).join(' '); };
const widths = (font, texts, style = '') => texts.map((text) => { const span = put(`<div><span style="font: ${font}; white-space: pre; ${style}">${text}</span></div>`).firstChild; return round(span.getBoundingClientRect().width, 10); }).join(' ');
globalThis.settled = {
  // #1931: a pseudo-element that a rule hides, and a child comes before the next question.
  hidden_pseudos() {
    const out = [];
    for (const which of ['::before', '::after', '::marker']) for (const [name, value] of [['display', 'none'], ['content', 'none']]) {
      if (which === '::marker' && name === 'display') continue;
      const item = which === '::marker' ? 'display: list-item; list-style-position: inside; float: left' : 'display: inline-block';
      put(`<div><style>p { ${item}; margin: 0; font: 16px monospace } p${which} { content: "xxxxxxxxxx" }</style><p>one</p></div>`);
      const p = document.querySelector('p'), sheet = document.querySelector('style').sheet, row = [p.offsetWidth > 100];
      sheet.cssRules[1].style[name] = value; p.append('two'); row.push(p.offsetWidth);
      p.lastChild.remove(); row.push(p.offsetWidth);
      sheet.cssRules[1].style[name] = name === 'display' ? 'inline' : '"xx"'; p.append('two'); row.push(p.offsetWidth);
      out.push(row.join(' '));
    }
    return out.join(', ');
  },
  // #1268: a box on a path, by each kind of path, and with a transform.
  paths() {
    const out = [];
    for (const path of ["path('M0 0 L0 100')", "path('M0 0 L0 100'); offset-rotate: 0deg", "path('M0 0 L100 0'); transform: translateX(10px)", 'circle(50px at 100px 100px); offset-distance: 25%', 'ray(45deg closest-side at 100px 100px)', 'ray(90deg 100px)',
      'inset(10px round 5px)', 'border-box', "path('M0 0 L100 0'); offset-anchor: 0 0"]) {
      const box = put(`<div style="position: relative; width: 300px; height: 200px"><div style="position: absolute; left: 50px; top: 30px; width: 40px; height: 20px; offset-distance: 50%; offset-path: ${path}"></div></div>`).firstChild;
      out.push(at(box));
    }
    return out.join(' | ');
  },
  // #1240: a fixed box in the top layer.
  top_layer() {
    const out = [];
    for (const [tag, show] of [['div popover="manual"', 'showPopover'], ['dialog', 'showModal']]) {
      const around = put(`<div style="contain: layout; margin: 20px"><${tag} style="position: absolute"><i style="position: fixed; left: 1px; top: 2px"></i></${tag.split(' ')[0]}></div>`), inner = around.firstChild;
      inner[show]();
      out.push(at(inner.firstChild));
      around.before(Object.assign(document.createElement('p'), { style: 'height: 70px' })); around.prepend('text');
      out.push(at(inner.firstChild));
      inner[tag === 'dialog' ? 'close' : 'hidePopover']();
    }
    return out.join(', ');
  },
  // #1239: the letters of the italic and the bold italic Times.
  italics() {
    const texts = ['The quick brown fox jumps over “the” lazy dog', 'AVAST! To Type, P. "We"', 'abcdefghijklmnopqrstuvwxyz', 'ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789', 'ÀÉÎÕÜßçñ', 'Привет, мир', 'Καλημέρα'];
    return ['italic', 'italic bold', 'bold', ''].map((style) => widths(style + ' 16px Times New Roman', texts)).join(' | ');
  },
  // #1238: where the letter behind a tab begins.
  tabs() {
    const out = [];
    for (const [text, style] of [['a\tb', ''], ['abc\tb', ''], ['a\tb', 'tab-size: 4'], ['a\tb', 'tab-size: 40px'], ['a\t\tb', 'tab-size: 40px'], ['abcdefgh\tb', 'tab-size: 40px'], ['a\tb', 'tab-size: 4; letter-spacing: 2px; word-spacing: 3px'], ['a\tb', 'tab-size: 0']]) {
      const pre = put(`<pre style="font: 16px Arial; margin: 0; ${style}">${text}</pre>`), range = document.createRange();
      range.setStart(pre.firstChild, text.length - 1); range.setEnd(pre.firstChild, text.length);
      out.push(round(range.getBoundingClientRect().left, 10));
    }
    return out.join(' ');
  },
};
// #1268: an animation along a path, which an observer of the box hears of.
globalThis.travel = {
  heard: [],
  begin() {
    const box = put('<div style="position: relative; width: 300px; height: 200px"><div style="position: absolute; left: 50px; top: 30px; width: 40px; height: 20px; offset-path: path(\'M0 0 L0 2000\')"></div></div>').firstChild;
    this.box = box;
    this.animation = box.animate([{ offsetDistance: '0%' }, { offsetDistance: '100%' }], { duration: 1000, fill: 'both' });
    this.animation.pause();
    this.animation.currentTime = 0;
    new IntersectionObserver((entries) => this.heard.push(...entries.map((entry) => entry.isIntersecting))).observe(box);
  },
  // Its box at `time`, and what the observer has heard since the last question.
  to(time) { this.animation.currentTime = time; return at(this.box); },
  said() { return this.heard.splice(0).join(' ') || 'nothing'; },
};
