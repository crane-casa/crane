const form = (i) =>
  `<form class="f" id="f${i}" action="/echo" method="post"><label for="n${i}">Name</label><input id="n${i}" name="name" required minlength="2" maxlength="40" value="Ada"><label>Mail <input type="email" name="mail" value="ada@example.com" required></label><label>Age <input type="number" name="age" min="1" max="120" step="1" value="36"></label><label>Born <input type="date" name="born" value="1990-12-10"></label><fieldset><legend>Plan</legend><label><input type="radio" name="plan" value="a" checked><span>A</span></label><label><input type="radio" name="plan" value="b"><span>B</span></label></fieldset><label><input type="checkbox" name="news" value="yes"><span>News</span></label><label>Land <select name="land"><optgroup label="E"><option value="at">Austria</option><option value="cz" selected>Czechia</option></optgroup><option value="us">USA</option></select></label><label>Many <select name="many" multiple><option selected>1<option>2<option selected>3</select></label><textarea name="note" rows="3">Hello</textarea><input type="hidden" name="t" value="${i}"><output name="o"></output><button name="go" value="1">Send</button><button type="reset">Back</button></form>`;
step('fill and send', () => {
  const box = root().appendChild(el('div'));
  let n = 0;
  for (let r = 0; r < 30; r++) {
    box.innerHTML = form(r);
    const f = box.firstChild;
    f.addEventListener('submit', (e) => {
      e.preventDefault();
      n += new URLSearchParams(new FormData(f)).toString().length;
      if (e.submitter) n++;
    });
    f.addEventListener('invalid', () => n++, true);
    for (const c of f.elements) {
      n += c.name.length + (c.type || '').length;
      if (c.willValidate && !c.checkValidity()) n++;
      if (c.labels && c.labels.length) n += c.labels[0].textContent.length;
    }
    const q = f.elements;
    q.name.value = '';
    if (f.checkValidity()) throw new Error('valid');
    n += q.name.validationMessage.length;
    q.name.value = 'Grace';
    q.mail.value = 'g@h';
    q.age.value = '200';
    if (!q.age.validity.rangeOverflow) throw new Error('range');
    q.age.stepDown(100);
    q.plan.value = 'b';
    q.news.checked = true;
    q.land.value = 'at';
    q.land.selectedIndex = 1;
    n += q.many.selectedOptions.length + q.land.options.length + q.land.value.length;
    q.note.value += ' there';
    q.note.setSelectionRange(1, 3);
    q.note.setRangeText('X');
    q.name.select();
    q.name.setCustomValidity(r % 9 ? '' : 'no');
    q.name.setCustomValidity('');
    q.o.value = 'done';
    q.go.click();
    f.requestSubmit();
    f.reset();
    if (q.name.value !== 'Ada') throw new Error('reset');
  }
  box.remove();
  return n;
});
step('keys and focus', () => {
  const box = root().appendChild(el('div'));
  box.innerHTML = form(1) + form(2);
  let n = 0;
  document.addEventListener('focusin', () => n++);
  document.addEventListener('focusout', () => n++);
  for (let r = 0; r < 20; r++) {
    for (const c of box.querySelectorAll('input:not([type=hidden]), select, textarea, button')) {
      c.focus();
      if (document.activeElement === c) {
        n++;
      }
      if (c.matches(':focus')) n++;
      if (document.hasFocus()) n++;
    }
  }
  document.activeElement.blur();
  box.remove();
  return n;
});
step('dialogs and details', () => {
  const box = root().appendChild(el('div'));
  box.innerHTML =
    '<dialog><form method="dialog"><button value="ok">OK</button></form></dialog><details><summary>More</summary><p>text</p></details><div popover>pop</div><progress value=1 max=3></progress><meter value=.5></meter>';
  const [d, t, p] = box.children;
  let n = 0;
  for (let i = 0; i < 60; i++) {
    d.showModal();
    if (!d.open) throw new Error('open');
    d.querySelector('button').click();
    n += d.returnValue.length;
    d.show();
    d.close('x');
    t.open = !t.open;
    if (p.showPopover) {
      p.showPopover();
      p.hidePopover();
    }
  }
  box.remove();
  return n;
});
step('editing', () => {
  const box = root().appendChild(el('div'));
  box.contentEditable = 'true';
  box.innerHTML = '<p>One two</p><p>Three</p>';
  const s = getSelection();
  let n = 0;
  for (let i = 0; i < 60; i++) {
    s.selectAllChildren(box.firstChild);
    s.collapseToEnd();
    const t = document.createTextNode(' ' + i);
    s.getRangeAt(0).insertNode(t);
    n += s.anchorOffset;
    s.setBaseAndExtent(box.firstChild, 0, box.lastChild, 1);
    n += s.toString().length;
  }
  if (box.isContentEditable) n++;
  box.remove();
  return n;
});
