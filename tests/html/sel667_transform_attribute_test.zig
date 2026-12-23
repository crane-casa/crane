//! The `transform`, `gradientTransform` and `patternTransform` attributes of SVG are presentation attributes of the `transform` property
//! with a syntax of their own (CSS Transforms 1 6.2): numbers have no unit, spaces separate them as commas do, rotate() may have a
//! center, and there are six functions and no other. The computed transform is the one that the SVG DOM's list has.
const std = @import("std");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

test "a transform attribute is the element's computed transform, in the attribute's own syntax and in no other" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    // Chrome 160's answers: the computed transform's matrix, and how many functions `transform.baseVal` has.
    try fixture.expectOk(
        \\globalThis.texts = [
        \\  ['translate(10 20)', '1, 0, 0, 1, 10, 20', 1],
        \\  ['translate(10,20)', '1, 0, 0, 1, 10, 20', 1],
        \\  ['translate(10)', '1, 0, 0, 1, 10, 0', 1],
        \\  ['translate( 10 , 20 )', '1, 0, 0, 1, 10, 20', 1],
        \\  ['translate(10-20)', '1, 0, 0, 1, 10, -20', 1],
        \\  ['translate(10px)', 'none', 0],
        \\  ['translate(10px, 20px)', 'none', 0],
        \\  ['translateX(10)', 'none', 0],
        \\  ['translate(10%)', 'none', 0],
        \\  ['scale(2)', '2, 0, 0, 2, 0, 0', 1],
        \\  ['scale(2 3)', '2, 0, 0, 3, 0, 0', 1],
        \\  ['scale(2,3)', '2, 0, 0, 3, 0, 0', 1],
        \\  ['scaleX(2)', 'none', 0],
        \\  ['scale3d(1,2,3)', 'none', 0],
        \\  ['rotate(90)', '0, 1, -1, 0, 0, 0', 1],
        \\  ['rotate(90deg)', 'none', 0],
        \\  ['rotate(90 5 5)', '0, 1, -1, 0, 10, 0', 1],
        \\  ['rotate(90,5,5)', '0, 1, -1, 0, 10, 0', 1],
        \\  ['rotate(90 5)', 'none', 0],
        \\  ['rotate(90 -5 5)', '0, 1, -1, 0, 0, 10', 1],
        \\  ['skewX(45)', '1, 0, 1, 1, 0, 0', 1],
        \\  ['skewY(45)', '1, 1, 0, 1, 0, 0', 1],
        \\  ['skew(45)', 'none', 0],
        \\  ['skewX(45deg)', 'none', 0],
        \\  ['matrix(1 2 3 4 5 6)', '1, 2, 3, 4, 5, 6', 1],
        \\  ['matrix(1,2,3,4,5,6)', '1, 2, 3, 4, 5, 6', 1],
        \\  ['matrix(1 2 3 4 5)', 'none', 0],
        \\  ['translate(10 20)scale(2)', '2, 0, 0, 2, 10, 20', 2],
        \\  ['translate(10 20) , scale(2)', '2, 0, 0, 2, 10, 20', 2],
        \\  ['translate(10 20),,scale(2)', 'none', 0],
        \\  ['translate(10 20) scale(2),', 'none', 0],
        \\  [' translate (10 20) ', '1, 0, 0, 1, 10, 20', 1],
        \\  ['TRANSLATE(10 20)', 'none', 0],
        \\  ['', 'none', 0],
        \\  [' ', 'none', 0],
        \\  ['none', 'none', 0],
        \\  ['inherit', 'none', 0],
        \\  ['initial', 'none', 0],
        \\  ['var(--x)', 'none', 0],
        \\  ['calc(1)', 'none', 0],
        \\  ['translate(calc(1px))', 'none', 0],
        \\  ['translate(1e1 .5e1)', '1, 0, 0, 1, 10, 5', 1],
        \\  ['translate(+10 -.5)', '1, 0, 0, 1, 10, -0.5', 1],
        \\  ['translate(1e400)', 'none', 0],
        \\  ['translate(10 20) x', 'none', 0],
        \\  ['translate(10 20', 'none', 0],
        \\  ['translate(10 20) scale(x)', 'none', 0],
        \\  ['translate(10, 20,)', 'none', 0],
        \\  ['rotate(90, 5 5)', '0, 1, -1, 0, 10, 0', 1],
        \\  ['rotate(90 5,5) translate(1 2)', '0, 1, -1, 0, 8, 1', 2],
        \\]; 'ok'
    );
    try fixture.expectOk(
        \\(() => {
        \\  const matrix = (e) => getComputedStyle(e).transform.replace(/matrix|[()]/g, '');
        \\  // One element for each, and one that has each in turn.
        \\  document.body.innerHTML = '<svg><rect id=turn /></svg>';
        \\  for (const [text, wanted, count] of texts) {
        \\    const own = document.createElement('section'); document.body.append(own);
        \\    own.innerHTML = '<svg><rect /><linearGradient /><pattern /></svg>';
        \\    const [rect, gradient, pattern] = own.firstChild.children;
        \\    rect.setAttribute('transform', text); gradient.setAttribute('gradientTransform', text); pattern.setAttribute('patternTransform', text); turn.setAttribute('transform', text);
        \\    for (const e of [rect, gradient, pattern, turn]) if (matrix(e) !== wanted) return e.localName + ' ' + JSON.stringify(text) + ': ' + matrix(e) + ', not ' + wanted;
        \\    if (rect.transform.baseVal.numberOfItems !== count) return JSON.stringify(text) + ': a list of ' + rect.transform.baseVal.numberOfItems;
        \\  }
        \\  return 'ok';
        \\})()
    );
}

test "a transform attribute stands under every rule, and another element's attribute is no transform" {
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  document.body.innerHTML = '<style>.ruled { transform: scale(3) } * { transform: none }</style><svg><g id=ruled class=ruled transform="translate(1 2)"></g></svg>';
        \\  const matrix = (e) => getComputedStyle(e).transform.replace(/matrix|[()]/g, '');
        \\  if (matrix(ruled) !== '3, 0, 0, 3, 0, 0') return 'a rule: ' + matrix(ruled);
        \\  document.querySelector('style').textContent = '';
        \\  if (matrix(ruled) !== '1, 0, 0, 1, 1, 2') return 'no rule: ' + matrix(ruled);
        \\  // Moved by the list, and by the style attribute.
        \\  ruled.transform.baseVal.getItem(0).setRotate(90, 5, 5);
        \\  if (matrix(ruled) !== '0, 1, -1, 0, 10, 0') return 'by its list: ' + matrix(ruled) + ' of ' + ruled.getAttribute('transform');
        \\  ruled.style.transform = 'translate(3px)';
        \\  if (matrix(ruled) !== '1, 0, 0, 1, 3, 0') return 'by its style: ' + matrix(ruled);
        \\  document.body.innerHTML = '<div id=div transform="translate(1 2)"></div><svg><linearGradient id=gradient transform="translate(1 2)" patternTransform="translate(1 2)" /></svg>';
        \\  return matrix(div) === 'none' && matrix(gradient) === 'none' ? 'ok' : matrix(div) + ' ' + matrix(gradient);
        \\})()
    );
}
