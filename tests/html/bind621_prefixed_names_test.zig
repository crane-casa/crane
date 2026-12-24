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
