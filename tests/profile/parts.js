class Counter extends HTMLElement {
  static observedAttributes = ['count', 'label'];
  #n = 0;
  constructor() {
    super();
    const s = this.attachShadow({ mode: 'open' });
    s.innerHTML =
      '<style>:host { display: block } :host([on]) b { color: green } ::slotted(p) { margin: 0 }</style><b></b><slot name="head"></slot><slot></slot><button part="go">+</button>';
    s.querySelector('button').addEventListener('click', () => {
      this.count++;
    });
  }
  get count() {
    return this.#n;
  }
  set count(v) {
    this.setAttribute('count', v);
  }
  connectedCallback() {
    this.toggleAttribute('on', true);
    this.render();
  }
  disconnectedCallback() {
    this.removeAttribute('on');
  }
  attributeChangedCallback(k, a, b) {
    if (k === 'count') this.#n = +b;
    if (a !== b && this.isConnected) this.render();
  }
  render() {
    this.shadowRoot.querySelector('b').textContent = (this.getAttribute('label') || '') + this.#n;
  }
}
class Plain extends HTMLElement {
  connectedCallback() {
    if (!this.firstChild) this.textContent = this.title;
    this.dispatchEvent(new CustomEvent('ready', { bubbles: true }));
  }
}
step('define', async (round) => {
  if (round > 0) return;
  const late = root().appendChild(el('div'));
  late.innerHTML = '<x-late></x-late>'.repeat(50);
  customElements.define('x-counter', Counter);
  customElements.define('x-plain', Plain);
  class Late extends HTMLElement {
    constructor() {
      super();
      this.up = true;
    }
  }
  customElements.define('x-late', Late);
  await customElements.whenDefined('x-late');
  if (!late.firstChild.up) throw new Error('upgrade');
  late.remove();
});
step('make', () => {
  const box = root().appendChild(el('div'));
  let n = 0;
  box.addEventListener('ready', () => n++);
  for (let r = 0; r < 10; r++) {
    for (let i = 0; i < 30; i++) {
      const c = document.createElement('x-counter');
      c.setAttribute('label', words[i]);
      c.count = i;
      c.innerHTML = `<p slot="head">${words[i]}</p><span>${i}</span>`;
      box.append(c);
      c.shadowRoot.querySelector('button').click();
      if (c.count !== i + 1) throw new Error('count ' + c.count);
      const p = new Plain();
      p.title = 'p' + i;
      box.append(p);
    }
    box.insertAdjacentHTML(
      'beforeend',
      '<x-counter count="4" label="q"><p>light</p></x-counter><x-plain title="z"></x-plain>',
    );
    box.replaceChildren();
  }
  box.remove();
  return n;
});
step('slots', () => {
  const h = root().appendChild(el('div')), s = h.attachShadow({ mode: 'open' });
  s.innerHTML = '<slot name="a"></slot><slot></slot>';
  const [a, d] = s.querySelectorAll('slot');
  let n = 0;
  for (let i = 0; i < 200; i++) {
    const c = el('span', '', i);
    if (i % 2) c.slot = 'a';
    h.append(c);
    n += a.assignedNodes().length + d.assignedElements({ flatten: true }).length;
    if (c.assignedSlot) n++;
    if (h.childElementCount > 12) h.firstChild.remove();
    if (i % 5 === 0) c.slot = i % 10 ? 'a' : '';
  }
  h.remove();
  return n;
});
step('across the edge', () => {
  const box = root().appendChild(el('div'));
  let n = 0;
  for (let i = 0; i < 40; i++) {
    const c = document.createElement('x-counter');
    box.append(c);
  }
  box.addEventListener('click', (e) => {
    n += e.composedPath().length;
    if (e.target.localName === 'x-counter') n++;
  });
  for (let r = 0; r < 5; r++) for (const c of box.children) c.shadowRoot.querySelector('button').click();
  for (const c of box.children) n += getComputedStyle(c.shadowRoot.querySelector('b')).color.length;
  box.remove();
  return n;
});
