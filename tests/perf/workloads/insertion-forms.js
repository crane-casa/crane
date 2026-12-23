// The members frameworks change a page with, one row each: `append`, `before`, `replaceWith` and `replaceChildren` with one
// node, a child put in another place, a few nodes at once, a DocumentFragment, a template's copy, one class and one
// attribute that come and go. insertion-forms.html runs them in a clean page and insertion-forms-used.html in a page somebody
// has used (used-page.html), where each has the clean row's bar (lane ins653, GitHub #653). Each page adds the rows by their
// names in the suite, which `perf_bench check` reads in the page itself. `begin` is run first in each row's setup.
function insertionForms(begin) {
  const forms = {};
  const add = (name, ops, setup, step) => {
    forms[name] = {
      ops,
      setup() {
        begin();
        this.host = document.body.appendChild(document.createElement('div'));
        this.step = setup(this.host);
      },
      run(n) { const step = this.step; for (let i = 0; i < n; i++) step(i); },
      teardown() { this.host.remove(); },
    };
  };
  // <li data-i="7"><a href="#item-7">Item 7</a> details</li>
  const item = '<li data-i="7"><a href="#item-7">Item 7</a> details</li>';
  const make = (html) => { const t = document.createElement('template'); t.innerHTML = html; return document.importNode(t.content.firstChild, true); };

  add('append-node', 20000, (host) => {
    const el = document.createElement('p');
    return () => { host.append(el); el.remove(); };
  });
  add('before-replace', 20000, (host) => {
    const at = host.appendChild(document.createElement('ul')), a = document.createElement('p'), b = document.createElement('p');
    return () => { at.before(a); a.replaceWith(b); b.remove(); };
  });
  add('replace-children', 20000, (host) => {
    const a = document.createElement('p'), b = document.createElement('p');
    return () => { host.replaceChildren(a); host.replaceChildren(b); host.replaceChildren(); };
  });
  add('reorder', 20000, (host) => {
    const list = host.appendChild(document.createElement('ul'));
    for (let i = 0; i < 100; i++) list.appendChild(document.createElement('li'));
    return () => { list.insertBefore(list.lastChild, list.firstChild); };
  });
  add('small-tree', 20000, (host) => {
    const li = make(item);
    return () => { host.appendChild(li); host.removeChild(li); };
  });
  add('fragment', 10000, (host) => {
    const f = document.createDocumentFragment(), li = make(item);
    return () => { f.appendChild(li); host.appendChild(f); li.remove(); };
  });
  add('template-mount', 5000, (host) => {
    const t = document.createElement('template');
    t.innerHTML = item;
    return () => { host.append(t.content.cloneNode(true)); host.lastChild.remove(); };
  });
  add('class-on-off', 20000, (host) => {
    const el = host.appendChild(document.createElement('p'));
    el.className = 'item row open';
    return () => { el.classList.add('on'); el.classList.remove('on'); };
  });
  add('attribute-on-off', 20000, (host) => {
    const el = host.appendChild(document.createElement('p'));
    return () => { el.setAttribute('data-open', ''); el.removeAttribute('data-open'); };
  });
  return forms;
}
