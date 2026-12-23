//! An element that a page keeps of a frame it has removed has no box (GitHub #968's tests found it): its document was destroyed
//! with the frame (HTML 7.4.2), has no browsing context, and is laid out nowhere. Its Window still has it, so the Window does not
//! say so. Chrome 160 and Firefox 162 answer the same for each.
const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const bind621_page = @import("bind621_page.zig");
const Fixture = bind621_page.Fixture;

test "an element of a frame that was removed has no box, and its document no viewport" {
    if (platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    var fixture = try Fixture.start();
    defer fixture.stop();
    try fixture.expectOk(
        \\(() => {
        \\  const frame = doc.body.appendChild(doc.createElement('iframe')), other = frame.contentDocument; frame.style.cssText = 'width: 300px; height: 100px; border: 0';
        \\  other.body.innerHTML = '<div id=in style="margin-left: 20px; height: 30px">in</div>'; const there = other.getElementById('in'), root = other.documentElement;
        \\  const range = other.createRange(); range.selectNodeContents(there);
        \\  const say = () => [there.offsetWidth, there.offsetHeight, there.offsetTop, there.offsetLeft, there.offsetParent && there.offsetParent.localName, there.clientWidth, there.clientHeight, there.scrollWidth, there.scrollHeight,
        \\    there.getClientRects().length, there.getBoundingClientRect().width, range.getClientRects().length, range.getBoundingClientRect().height > 0, root.clientWidth, root.clientHeight, root.offsetWidth].join(' ');
        \\  const before = say(); frame.remove(); const after = say(); el.offsetWidth;
        \\  const want = ['264 30 8 28 body 264 30 264 30 1 264 1 true 300 100 300', '0 0 0 0  0 0 0 0 0 0 0 false 0 0 0'];
        \\  return before !== want[0] ? 'before: ' + before : after !== want[1] ? 'after: ' + after : 'ok';
        \\})()
    );
    // The page's own document is laid out as before, and a new frame's has its own viewport.
    try fixture.expectOk(
        \\(() => { const frame = doc.body.appendChild(doc.createElement('iframe')); frame.style.width = '200px'; const wide = frame.contentDocument.documentElement.clientWidth; return el.offsetWidth > 300 && wide === 200 ? 'ok' : el.offsetWidth + ' ' + wide; })()
    );
}
