//! An SVG `a` with an `href`, or with SVG 1.1's `xlink:href`, is the source anchor of a hyperlink (SVG 2 16.2), so `:any-link` and
//! `:link` match it in a query and in a style sheet, whichever way the attribute comes or goes (GitHub #403).
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

const page =
    \\globalThis.host = document.body.appendChild(document.createElement('section'));
    \\globalThis.XLINK = 'http://www.w3.org/1999/xlink';
    \\globalThis.put = (html) => { host.innerHTML = html; return host.querySelector('[data-t]'); };
    \\globalThis.links = (element) => [element.matches(':any-link'), element.matches(':link'), !element.matches(':not(:link)'), host.querySelector(':any-link') === element, element.closest(':link') === element, element.matches('svg :is(:link)')];
    \\'ok'
;

test "a query's :any-link and :link match an SVG a that links, and no other" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  for (const [html, wanted] of [
        \\    ['<svg><a data-t href="#x"><rect/></a></svg>', true], ['<svg><a data-t href=""></a></svg>', true], ['<svg><a data-t xlink:href="#x"></a></svg>', true],
        \\    ['<svg><a data-t xlink:href="#x" href="#y"></a></svg>', true], ['<svg><a data-t></a></svg>', false], ['<svg><use data-t href="#x"></use></svg>', false],
        \\    ['<svg><g data-t href="#x"></g></svg>', false], ['<svg><a data-t xlink:title="x"></a></svg>', false], ['<svg><a data-t hREF="#x"></a></svg>', true],
        \\  ]) {
        \\    const element = put(html), said = links(element);
        \\    if (said.some((one) => one !== wanted)) return html + ' ' + said;
        \\  }
        \\  // In HTML an xlink:href is an attribute like any other.
        \\  const a = put('<a data-t xlink:href="#x"></a>');
        \\  if (a.matches(':link')) return 'an HTML a with xlink:href';
        \\  a.setAttributeNS(XLINK, 'xlink:href', '#x');
        \\  if (a.matches(':any-link')) return 'an HTML a with an xlink:href in its namespace';
        \\  a.href = '#x';
        \\  return a.matches(':any-link') ? 'ok' : 'an HTML a with href';
        \\})()
    );
}

test "a style sheet's :link follows an SVG a's href and xlink:href" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(page);
    try fixture.expectOk(
        \\(() => {
        \\  document.head.appendChild(document.createElement('style')).textContent = ':any-link { color: rgb(1, 2, 3) } svg a:not(:link) { color: rgb(4, 5, 6) } a:link rect { fill: rgb(7, 8, 9) }';
        \\  const a = put('<svg><a data-t><rect/></a></svg>'), rect = a.firstChild;
        \\  const said = () => [getComputedStyle(a).color, getComputedStyle(a).cursor, getComputedStyle(rect).fill].join('; ');
        \\  const no = 'rgb(4, 5, 6); auto; rgb(0, 0, 0)', yes = 'rgb(1, 2, 3); pointer; rgb(7, 8, 9)', steps = [['at first', () => {}, no]];
        \\  steps.push(['href', () => a.setAttribute('href', '#x'), yes], ['no href', () => a.removeAttribute('href'), no]);
        \\  steps.push(['xlink:href', () => a.setAttributeNS(XLINK, 'xlink:href', '#x'), yes], ['href beside it', () => a.setAttribute('href', '#y'), yes], ['xlink:href alone', () => a.removeAttribute('href'), yes]);
        \\  steps.push(['none', () => a.removeAttributeNS(XLINK, 'href'), no], ['xlink:title', () => a.setAttributeNS(XLINK, 'xlink:title', 't'), no]);
        \\  for (const [name, change, wanted] of steps) { change(); if (said() !== wanted) return name + ': ' + said(); }
        \\  return 'ok';
        \\})()
    );
}
