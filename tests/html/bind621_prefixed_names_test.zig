//! Lane bind621 (GitHub #1094): what a page sees of the prefixed names that the Compatibility Standard keeps.
//! (compat/css-style-declaration-alias-enumeration.html and compat/webkit-mask-box-enumeration.html of the web platform's tests ask for their attributes.)
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

test "a prefixed name is an attribute of a style, is supported, and writes and reads the property that it stands for" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const e = document.body.appendChild(document.createElement('div')), bad = [];
        \\  for (const name of ['webkitAnimation', 'webkitAnimationDelay', 'webkitAnimationDirection', 'webkitAnimationDuration', 'webkitAnimationFillMode', 'webkitAnimationIterationCount',
        \\    'webkitAnimationName', 'webkitAnimationPlayState', 'webkitAnimationTimingFunction', 'webkitBackgroundClip', 'webkitBackgroundOrigin', 'webkitBackgroundSize', 'webkitBoxShadow',
        \\    'webkitBoxSizing', 'webkitMask', 'webkitMaskClip', 'webkitMaskComposite', 'webkitMaskImage', 'webkitMaskOrigin', 'webkitMaskPosition', 'webkitMaskRepeat', 'webkitMaskSize',
        \\    'webkitMaskBoxImage', 'webkitMaskBoxImageOutset', 'webkitMaskBoxImageRepeat', 'webkitMaskBoxImageSlice', 'webkitMaskBoxImageSource', 'webkitMaskBoxImageWidth', 'webkitTextSizeAdjust']) {
        \\    if (!(name in e.style)) bad.push(name + ' is no attribute');
        \\    const dashed = '-' + name.replace(/[A-Z]/g, c => '-' + c.toLowerCase());
        \\    if (!CSS.supports(dashed, 'inherit')) bad.push(dashed + ' is not supported');
        \\  }
        \\  e.style.webkitBackgroundClip = 'text'; e.style.webkitBoxShadow = '0 0 1px rgb(1, 2, 3)';
        \\  if (e.style.backgroundClip !== 'text' || e.style.getPropertyValue('-webkit-background-clip') !== 'text') bad.push('clip: ' + e.style.cssText);
        \\  if (e.getAttribute('style') !== 'background-clip: text; box-shadow: rgb(1, 2, 3) 0px 0px 1px;') bad.push(e.getAttribute('style'));
        \\  const sheet = document.head.appendChild(document.createElement('style'));
        \\  sheet.textContent = '.old { -webkit-animation: turn 2s; -webkit-box-sizing: border-box; -webkit-text-size-adjust: 50% }';
        \\  e.className = 'old'; const style = getComputedStyle(e);
        \\  if (style.animationName !== 'turn' || style.webkitAnimationDuration !== '2s' || style.boxSizing !== 'border-box' || style.webkitTextSizeAdjust !== '50%')
        \\    bad.push([style.animationName, style.webkitAnimationDuration, style.boxSizing, style.webkitTextSizeAdjust].join());
        \\  return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
}

test "-webkit-box-flex and flex stand beside each other, whichever comes first" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // As the prefixing tools write them ([ruling bind621-38]: each of the five names of the old flexible box is a property of its own).
    try fixture.expectOk(
        \\(() => {
        \\  const bad = [], sheet = document.head.appendChild(document.createElement('style'));
        \\  for (const text of ['-webkit-box-flex: 1; flex: 2', 'flex: 2; -webkit-box-flex: 1']) {
        \\    const e = document.body.appendChild(document.createElement('div')), is = (what, got, wanted) => { if (got !== wanted) bad.push(text + ', ' + what + ': ' + got + ', not ' + wanted); };
        \\    const both = (what, style, old, now) => { is(what + ' webkitBoxFlex', style.webkitBoxFlex, old); is(what + ' -webkit-box-flex', style.getPropertyValue('-webkit-box-flex'), old); is(what + ' flex-grow', style.flexGrow, now); };
        \\    e.setAttribute('style', text); both('the attribute', e.style, '1', '2'); both('computed', getComputedStyle(e), '1', '2');
        \\    sheet.textContent = '.both { ' + text + ' }'; both('the rule', sheet.sheet.cssRules[0].style, '1', '2');
        \\    e.removeAttribute('style'); e.className = 'both'; both('computed of the rule', getComputedStyle(e), '1', '2');
        \\    e.setAttribute('style', text); e.style.webkitBoxFlex = '3'; both('the old one written', e.style, '3', '2');
        \\    e.style.flex = '4'; both('the new one written', e.style, '3', '4'); e.style.removeProperty('flex'); both('the new one gone', e.style, '3', '');
        \\    is('what is left', e.getAttribute('style'), '-webkit-box-flex: 3;'); e.remove();
        \\  }
        \\  return bad.length ? bad.join('; ') : 'ok';
        \\})()
    );
}
