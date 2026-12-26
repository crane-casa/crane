// The mode of a page that an iframe has in its `srcdoc` (HTML 13.2.6.4.1, the "initial" insertion mode; GitHub #1470): a row is what is in the attribute, and
// `compatMode` of the page. (tests/html/sel667_srcdoc_mode_test.zig.) Chrome 160 and Firefox 162 have all of these.
globalThis.srcdocModes = async () => {
  const said = [], loaded = (f, begin) => new Promise((resolve) => { f.onload = () => { f.onload = null; resolve(f.contentDocument.compatMode); }; begin(); });
  const frame = async (set) => { const f = document.createElement('iframe'); set(f); const mode = await loaded(f, () => document.body.append(f)); return [f, mode]; };
  const old = '<!DOCTYPE HTML PUBLIC "-//W3C//DTD HTML 3.2 Final//EN">', transitional = '<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.0 Transitional//EN" "http://www.w3.org/TR/xhtml1/DTD/xhtml1-transitional.dtd">';
  for (const [name, text] of [['nothing', ''], ['text', 'x'], ['an element', '<p>x</p>'], ['a script', '<script>globalThis.mode = document.compatMode</script>'], ['a comment', '<!--x--><p>x'], ['the doctype', '<!doctype html><p>x'], ['an old doctype', `${old}<p>x`], ['a transitional one', `${transitional}<p>x`]]) {
    const [f, mode] = await frame((f) => { f.srcdoc = text; });
    said.push(`${name}: ${mode}${f.contentWindow.mode ? `, in the script ${f.contentWindow.mode}` : ''}`); f.remove();
  }
  const [f] = await frame((f) => { f.srcdoc = '<p>x'; });
  said.push(`another one: ${await loaded(f, () => { f.srcdoc = '<p>y'; })}`);
  said.push(`loaded again: ${await loaded(f, () => f.contentWindow.location.reload())}`);
  f.remove();
  // Those are no pages of an iframe's srcdoc.
  const g = document.createElement('iframe'); document.body.append(g); said.push(`about:blank: ${g.contentDocument.compatMode}`);
  g.contentDocument.open(); g.contentDocument.write('<p>x'); g.contentDocument.close(); said.push(`written: ${g.contentDocument.compatMode}`); g.remove();
  return said.join('\n');
};
