//! Lane bind621 (GitHub #1011): a rule, and a style attribute, that declares `all` in a page whose sheets animate nothing.
//!
//! A Debug build holds what a sheet notes of its rules to what they say, and what a style attribute's text says to its declarations.
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

test "a rule with `all` that comes into a sheet that animates nothing is seen, and so is a style attribute's" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const e = document.body.appendChild(document.createElement('div')); e.className = 'a';
        \\  const style = document.head.appendChild(document.createElement('style')); style.textContent = '.a { color: rgb(1, 2, 3) }';
        \\  const color = () => getComputedStyle(e).color, bad = [];
        \\  if (color() !== 'rgb(1, 2, 3)') bad.push('at first ' + color());
        \\  const s = style.sheet;
        \\  for (const rule of ['.a { all: initial }', '@media all { .a { all: revert } }', '.a { & .b { all: unset } }', '.a { color: red; all: initial }']) {
        \\    s.insertRule(rule, s.cssRules.length);
        \\    if (color() !== 'rgb(0, 0, 0)') bad.push(rule + ' gives ' + color());
        \\    s.deleteRule(s.cssRules.length - 1);
        \\    if (color() !== 'rgb(1, 2, 3)') bad.push('without ' + rule + ' ' + color());
        \\  }
        \\  s.cssRules[0].style.all = 'initial'; if (color() !== 'rgb(0, 0, 0)') bad.push('a rule whose style a script wrote gives ' + color());
        \\  s.cssRules[0].style.cssText = 'color: rgb(4, 5, 6)'; if (color() !== 'rgb(4, 5, 6)') bad.push('its text gives ' + color());
        \\  // One that is read later than it is asked.
        \\  document.head.appendChild(document.createElement('style')).textContent = '.a { all: initial }'; if (color() !== 'rgb(0, 0, 0)') bad.push('a sheet of its own gives ' + color());
        \\  const own = document.body.appendChild(document.createElement('p'));
        \\  own.style.all = 'initial'; if (own.getAttribute('style') !== 'all: initial;') bad.push('the attribute is ' + own.getAttribute('style'));
        \\  own.setAttribute('style', 'all: unset'); if (getComputedStyle(own).display !== 'inline') bad.push('its display is ' + getComputedStyle(own).display);
        \\  return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
}
