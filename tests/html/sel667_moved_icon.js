globalThis.iconMoves = async (kind) => {
  const task = () => new Promise((done) => setTimeout(done)), said = [];
  const html = (id, n) => `<${kind} ${id ? 'id=a' : ''} n=${n} width=${n} height=1></${kind}>`;
  const holder = kind === 'b' ? 'div' : 'svg';
  document.body.innerHTML = `<svg><use id=u href="#a"></use></svg><${holder} id=p>${html(1, 1)}${html(0, 2)}${html(1, 3)}</${holder}>`;
  await task(); await task();
  const p = document.getElementById('p'), u = document.getElementById('u'), [one, two, three] = p.children;
  const made = (id, n) => {
    const e = document.createElementNS(p.namespaceURI, kind);
    if (id) e.id = 'a';
    for (const [name, value] of [['n', n], ['width', n], ['height', 1]]) e.setAttribute(name, value);
    return e;
  };
  for (const move of [
    // One of them, or several, that a variable holds.
    () => p.append(one), () => p.prepend(three), () => p.insertBefore(one, two), () => two.after(three), () => p.append(two, one),
    () => p.replaceChildren(three, two, one), () => two.replaceWith(one), () => p.append(two), () => p.appendChild(three),
    // New ones, several at once.
    () => p.append(made(1, 4), made(0, 5)), () => p.prepend(made(0, 6), made(1, 7)), () => p.replaceChildren(made(0, 8), made(1, 9)),
    // All of them go, and nobody holds one.
    () => { p.innerHTML = html(1, 1) + html(0, 2); p.textContent = ''; }, () => { p.innerHTML = html(1, 3) + html(0, 4); p.replaceChildren(); },
    () => { p.innerHTML = html(0, 5) + html(1, 6); p.innerHTML = html(1, 7); }, () => { p.innerHTML = html(1, 8); p.replaceChildren(made(0, 9), made(1, 2)); },
  ]) {
    move();
    const now = document.getElementById('a'), order = [...p.children].map((e) => e.getAttribute('n')).join('');
    await task(); await task();
    said.push(`${order}/${now ? now.getAttribute('n') : '-'}/${u.getBBox().width}`);
  }
  return said.join(' ');
};
