//! GitHub #2570: `:before`, `:after`, `:first-line` and `:first-letter` with one colon are what the same with two are, behind another pseudo-element too. Minifiers
//! write one; the rule of `::slotted(a):before` was dropped.
//!
//! And the names of pseudo-classes and pseudo-elements are said in lower case, however the sheet has them (CSSOM 5.2).
//!
//! Chrome 160, Firefox 162 and Safari 27.3 say each of these.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

fn said() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const wrong = []; for (const [written, right] of Object.entries({
        \\  '::slotted(a):before': '::slotted(a)::before', '::slotted(a):after': '::slotted(a)::after', '::slotted(a.l:focus-visible):before': '::slotted(a.l:focus-visible)::before',
        \\  '::part(x):before': '::part(x)::before', '::part(x):first-line': '::part(x)::first-line', '::part(x):first-letter': '::part(x)::first-letter',
        \\  '::details-content:before': '::details-content::before', '::details-content:first-letter': '::details-content::first-letter', '::picker(select):before': '::picker(select)::before',
        \\  '::slotted(a):first-line': '-', '::before:before': '-', '::before:after': '-', '::selection:before': '-', '::-webkit-foo:before': '-', 'a:before.x': '-', 'a:before b': '-', 'a:before:marker': '-', ':is(a:before), b': ':is(a:before), b',
        \\  'a:before': 'a::before', 'a:BEFORE': 'a::before', 'a::BEFORE': 'a::before', 'a::First-Line': 'a::first-line', '::part(X):First-Letter': '::part(X)::first-letter', '::SLOTTED(A:HOVER)': '::slotted(A:hover)', '::Part(x)': '::part(x)', '::Highlight(X)': '::highlight(X)',
        \\  'a:HOVER': 'a:hover', 'a:NTH-CHILD(2N+1 of .X:Hover)': 'a:nth-child(2n+1 of .X:hover)', 'a:Not(B:FOCUS, .C)': 'a:not(B:focus, .C)', ':HOST(A)': ':host(A)', 'a:LANG(EN)': 'a:lang(EN)', 'a:\\62 efore': 'a::before', 'a::-WEBKIT-Foo': 'a::-webkit-foo',
        \\})) { const sheet = new CSSStyleSheet(); sheet.replaceSync(written + ' { color: red }'); const is = sheet.cssRules[0]?.selectorText ?? '-'; if (is.toLowerCase() === right.toLowerCase() ? is !== right : true) wrong.push(written + ': ' + is + ' for ' + right); }
        \\if (wrong.length) throw new Error(wrong.join('\n'));
    );
}

test "a pseudo-element with one colon stands behind another as with two, and names are said in lower case" {
    try helpers.onFreshThread(said);
}

fn drawn() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<x-h><a>x</a></x-h>'; const host = document.body.firstChild, root = host.attachShadow({ mode: 'open' });
        \\root.innerHTML = '<style>::slotted(a):before { content: "s" } ::slotted(a):after { content: "t" }</style><slot></slot><p part=x>y</p>';
        \\document.head.innerHTML = '<style>x-h::part(x):before { content: "p" } x-h::part(x):FIRST-LETTER { color: rgb(1, 2, 3) }</style>';
        \\const a = host.firstChild, p = root.querySelector('p'), is = [getComputedStyle(a, '::before').content, getComputedStyle(a, '::after').content, getComputedStyle(p, '::before').content, getComputedStyle(p, '::first-letter').color].join();
        \\if (is !== '"s","t","p",rgb(1, 2, 3)') throw new Error(is);
    );
}

test "a rule for ::slotted(a):before is there, and one for ::part(x):before" {
    try helpers.onFreshThread(drawn);
}
