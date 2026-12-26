//! Text whose only family is `monospace` is 13 px large where the rest of a page is 16 (GitHub #514).
//!
//! Each browser has a size of its own for `font-size: medium` in the generic family `monospace`, alone in the list: 13 px. A size that comes from
//! a keyword, by `em`, by a percentage or by `larger` goes with it, one of an absolute length does not, and an element that has another family
//! again has the other size again. `pre`, `code`, `kbd`, `samp` and `tt` have that family from the user agent's style sheet, so it is the size of
//! every code block. Crane had 16 px, and lines of code were a quarter too wide and too high.
//!
//! Each row: the style of one element, or of several in one another, and the computed font size of the innermost, as Chrome 160 on Linux says it
//! (with its line height and its width, where it has one).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const rows =
    \\['font-family: monospace', '13px'], ['font-family: monospace; font-size: xx-small', '9px'], ['font-family: monospace; font-size: x-small', '10px'], ['font-family: monospace; font-size: small', '12px'], 
    \\['font-family: monospace; font-size: medium', '13px'], ['font-family: monospace; font-size: large', '16px'], ['font-family: monospace; font-size: x-large', '20px'], ['font-family: monospace; font-size: xx-large', '26px'], 
    \\['font-family: monospace; font-size: xxx-large', '39px'], ['font-family: monospace; font-size: larger', '15.6px'], ['font-family: monospace; font-size: smaller', '10.8333px'], 
    \\['font-family: monospace; font-size: 1em', '13px'], ['font-family: monospace; font-size: 2em', '26px'], ['font-family: monospace; font-size: 50%', '6.5px'], ['font-family: monospace; font-size: 1rem', '16px'], 
    \\['font-family: monospace; font-size: 20px', '20px'], ['font-family: monospace; font-size: 1.5ex', '8.9502px'], ['font-family: monospace; font-size: initial', '13px'], 
    \\['font-family: monospace; font-size: inherit', '13px'], ['font-family: monospace; font-size: unset', '13px'], ['font-family: monospace; font-size: revert', '13px'], ['font-family: monospace, monospace', '16px'], 
    \\['font-family: monospace, serif', '16px'], ['font-family: "monospace"', '16px'], ['font-family: ui-monospace', '16px'], ['font-family: Courier, monospace', '16px'], ['font: 1em monospace', '13px'], 
    \\['font: 12pt monospace', '16px'], ['font: large/1 monospace', '16px'], ['font-size: 2em', '32px'], ['font-size: larger', '19.2px'], ['font-family: monospace | font-family: serif', '16px'], 
    \\['font-family: monospace | font-family: serif; font-size: 1em', '16px'], ['font-family: monospace | font-size: 2em', '26px'], ['font-family: monospace | font-size: 2em | font-family: serif', '32px'], 
    \\['font-family: monospace; font-size: 2em | font-family: sans-serif', '32px'], ['font-family: monospace; font-size: 20px | font-family: serif', '20px'], 
    \\['font-family: monospace; font-size: x-large | font-family: serif', '24px'], ['font-size: x-large | font-family: monospace', '20px'], ['font-size: larger | font-family: monospace', '15.6px'], 
    \\['font-size: 2em | font-family: monospace', '26px'], ['font-size: 20px | font-family: monospace', '20px'], ['font-size: 20px | font-size: 1.5em | font-family: monospace', '30px'], 
    \\['font-size: 1.5rem | font-family: monospace', '24px'], ['font-size: 150% | font-family: monospace; font-size: 2em', '39px'], ['font-family: monospace | font-family: monospace', '13px'], 
    \\['font-family: monospace | font-family: Courier, monospace | font-family: monospace', '13px'], ['font-family: monospace | color: red | font-family: inherit; font-size: smaller', '10.8333px'], 
    \\['font-size: large | font-family: monospace; font-size: larger', '17.55px'], ['font-family: monospace; font-size: medium | font-family: serif; font-size: larger', '19.2px'], 
    \\['font: menu | font-family: monospace', '16px'], ['font-family: monospace; line-height: 2em; width: 10em', '13px 26px 130px'], ['font-size: calc(10px + 1em) | font-family: monospace', '26px'], 
    \\['font-size: max(1em, 5px) | font-family: monospace', '16px'], ['font-family: monospace; font-size: calc(100%)', '13px'], ['font-size: calc(50% * 2) | font-family: monospace', '13px'],
    \\['font-family: monospace; font-size: min(100%, 200%)', '13px'], ['font-family: monospace | font-size: calc(200%) | font-family: serif', '32px'], ['font-size: 20px | font-size: calc(100%) | font-family: monospace', '20px'],
    \\['font-family: monospace; font-size: calc(100% + 0px)', '16px'], ['font-family: monospace; font-size: calc(1em)', '16px'], ['font-family: monospace; font-size: calc(100% * (1em / 16px))', '13px']
;

fn sizes() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate("(() => { const off = []; for (const [styles, want] of [" ++ rows ++ "]) {" ++
        \\  let at = document.body, first = null; for (const style of styles.split(' | ')) { const e = document.createElement('div'); e.style.cssText = style; at.append(e); at = e; first ||= e; }
        \\  const s = getComputedStyle(at), is = s.fontSize + (styles.includes('width') ? ' ' + s.lineHeight + ' ' + s.width : ''); first.remove(); if (is !== want) off.push(styles + ': ' + is + ', not ' + want); }
        \\for (const [name, want] of [['pre', '13px'], ['code', '13px'], ['kbd', '13px'], ['samp', '13px'], ['tt', '13px'], ['textarea', '13.3333px'], ['p', '16px']]) { const e = document.body.appendChild(document.createElement(name)), is = getComputedStyle(e).fontSize; if (is !== want) off.push('<' + name + '>: ' + is + ', not ' + want); }
        \\return off.length ? off.length + ' off: ' + off.slice(0, 20).join('; ') : 'ok'; })()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("ok", said);
}

test "evt657 monospace size: text in monospace alone has the size that the browsers give it, and what is in it" {
    try helpers.onFreshThread(sizes);
}

/// The root's size is what `rem` counts, and it has a family too; what goes from one family to another by a transition of the page, or by a class,
/// is sized again.
fn moves() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => { const said = [], size = (e) => getComputedStyle(e).fontSize, make = (style, into = document.body) => { const e = document.createElement('div'); e.style.cssText = style; into.append(e); return e; };
        \\const outer = make(''), inner = make('font-size: 2em', outer), sheet = document.head.appendChild(document.createElement('style')); sheet.textContent = '.m { font-family: monospace } .n { font-size: 1em }';
        \\said.push(size(outer), size(inner)); outer.className = 'm'; said.push(size(outer), size(inner)); inner.className = 'n'; inner.style.fontFamily = 'serif'; said.push(size(inner)); outer.className = ''; said.push(size(outer), size(inner));
        \\const rem = make('font-size: 1rem'), px = make('font-size: 20px; font-family: monospace'); document.documentElement.style.fontFamily = 'monospace'; said.push(size(document.documentElement), size(outer), size(rem), size(px), size(make('font-family: serif')), size(make('font-size: 2rem; font-family: serif')));
        \\document.documentElement.style.fontFamily = ''; said.push(size(outer), size(rem)); return said.join(' '); })()
    );
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("16px 32px 13px 26px 32px 16px 32px 13px 13px 13px 20px 16px 26px 16px 16px", said);
}

test "evt657 monospace size: a family that changes sizes the text again, and the root's is what rem counts" {
    try helpers.onFreshThread(moves);
}

/// `execCommand('fontSize')` counts in the sizes of HTML's `<font size>`, 1 to 7, and each is another number of pixels in `monospace`: 7 is 39 px there. The
/// command's value is the number again, and a `<font>` that gives the size is all that the command adds (Chrome 160).
const editing_script =
    \\(() => { try {
    \\  const out = [], e = document.body.appendChild(document.createElement('div')); e.contentEditable = 'true'; e.focus();
    \\  const select = (html) => { e.innerHTML = html; const s = getSelection(), n = document.createTreeWalker(e, NodeFilter.SHOW_TEXT).nextNode(); s.setBaseAndExtent(n, 0, n, 1); };
    \\  for (const face of ['monospace', 'serif']) for (const size of [1, 2, 3, 4, 5, 6, 7]) { select(`<font face=${face}>abc</font>`); document.execCommand('styleWithCSS', false, 'false'); document.execCommand('fontSize', false, String(size));
    \\    const n = getSelection().getRangeAt(0).startContainer, p = n.nodeType === 3 ? n.parentNode : n; out.push(`${face} ${size}: ${e.innerHTML} ${document.queryCommandValue('fontSize')} ${getComputedStyle(e.querySelector('font[size]') || e.querySelector('font')).fontSize}`); }
    \\  select('<font face=monospace>abc</font>'); out.push('untouched: ' + document.queryCommandValue('fontSize'));
    \\  select('<font face=monospace><span style="font-size: 26px">abc</span></font>'); out.push('26px: ' + document.queryCommandValue('fontSize'));
    \\  select('<span style="font-size: 13px">abc</span>'); document.execCommand('fontSize', false, '3'); out.push('13px in another font: ' + e.innerHTML.replace(/ data-[^>]*/g, ''));
    \\  for (const face of ['monospace', 'serif']) { e.innerHTML = `<font face=${face}>a<font size=5>b</font>c</font>`; const t = e.querySelector('font[size]').firstChild; getSelection().setBaseAndExtent(t, 0, t, 1); document.execCommand('insertText', false, 'x'); out.push(`typed over in ${face}: ${e.innerHTML}`);
    \\    e.innerHTML = `<p><font face=${face}>abc</font></p>`; const u = e.querySelector('font').firstChild; getSelection().collapse(u, 1); document.execCommand('fontSize', false, '5'); out.push(`at a caret in ${face}: ${document.queryCommandValue('fontSize')}`); document.execCommand('insertText', false, 'x'); out.push(`and typed: ${e.innerHTML} ${document.queryCommandValue('fontSize')}`); }
    \\  e.remove(); return out.join('\n');
    \\} catch (x) { return 'threw ' + x + ' ' + x.stack; } })()
;

const edited =
    \\monospace 1: <font face="monospace"><font size="1">a</font>bc</font> 1 10px
    \\monospace 2: <font face="monospace"><font size="2">a</font>bc</font> 2 12px
    \\monospace 3: <font face="monospace">abc</font> 3 13px
    \\monospace 4: <font face="monospace"><font size="4">a</font>bc</font> 4 16px
    \\monospace 5: <font face="monospace"><font size="5">a</font>bc</font> 5 20px
    \\monospace 6: <font face="monospace"><font size="6">a</font>bc</font> 6 26px
    \\monospace 7: <font face="monospace"><font size="7">a</font>bc</font> 7 39px
    \\serif 1: <font face="serif"><font size="1">a</font>bc</font> 1 10px
    \\serif 2: <font face="serif"><font size="2">a</font>bc</font> 2 13px
    \\serif 3: <font face="serif">abc</font> 3 16px
    \\serif 4: <font face="serif"><font size="4">a</font>bc</font> 4 18px
    \\serif 5: <font face="serif"><font size="5">a</font>bc</font> 5 24px
    \\serif 6: <font face="serif"><font size="6">a</font>bc</font> 6 32px
    \\serif 7: <font face="serif"><font size="7">a</font>bc</font> 7 48px
    \\untouched: 3
    \\26px: 6
    \\13px in another font: a<span style="font-size: 13px;">bc</span>
    \\typed over in monospace: <font face="monospace">a<font size="5">x</font>c</font>
    \\at a caret in monospace: 5
    \\and typed: <p><font face="monospace">a<font size="5">x</font>bc</font></p> 5
    \\typed over in serif: <font face="serif">a<font size="5">x</font>c</font>
    \\at a caret in serif: 5
    \\and typed: <p><font face="serif">a<font size="5">x</font>bc</font></p> 5
;

fn edits() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(editing_script);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings(edited, said);
}

test "evt657 monospace size: a font size that a command gives is the one of its number, in monospace too" {
    try helpers.onFreshThread(edits);
}
