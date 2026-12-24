//! Members of HTML elements that Chrome, Firefox and Safari have and Crane's binding hid, because each was a stub (GitHub #227):
//! `webkitdirectory` (File and Directory Entries API 5) and what Picture-in-Picture says of a video and of a document where there is
//! no window to show a video in.
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");

const Page = helpers.Page;

fn members() !void {
    const page = try Page.open();
    defer page.close();
    try page.run(
        \\globalThis.failures = [];
        \\const same = (what, got, want) => { if (got !== want) failures.push(what + ' is ' + String(got)); };
        \\for (const [tag, property, attribute] of [['input', 'webkitdirectory', 'webkitdirectory'], ['video', 'disablePictureInPicture', 'disablepictureinpicture']]) {
        \\  const element = document.createElement(tag), name = tag + '.' + property;
        \\  same(name + ' in its prototype', property in element.constructor.prototype, true);
        \\  same(name + ' at first', element[property], false);
        \\  element[property] = true;
        \\  same(name + ', its attribute', element.getAttribute(attribute), ''), same(name + ' set', element[property], true);
        \\  element[property] = false;
        \\  same(name + ', its attribute, cleared', element.hasAttribute(attribute), false);
        \\  element.setAttribute(attribute, 'false');
        \\  same(name + ' of an attribute', element[property], true);
        \\}
        \\const refused = async (what, run, want) => {
        \\  let promise;
        \\  try { promise = run(); } catch (error) { return same(what + ' throws', error, undefined); }
        \\  same(what + ' answers a Promise', promise instanceof Promise, true);
        \\  try { await promise; failures.push(what + ' is fulfilled'); } catch (error) { same(what, error instanceof DOMException && error.name, want); }
        \\};
        \\same('document.pictureInPictureEnabled', document.pictureInPictureEnabled, false), same('document.pictureInPictureElement', document.pictureInPictureElement, null);
        \\refused('requestPictureInPicture', () => document.createElement('video').requestPictureInPicture(), 'NotSupportedError')
        \\  .then(() => refused('exitPictureInPicture', () => document.exitPictureInPicture(), 'InvalidStateError')).then(() => failures.push('done'));
    );
    try page.settle();
    const said = try page.evaluate("failures.join('\\n')");
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("done", said);
}

test "parse2 small members: webkitdirectory, disablePictureInPicture and what refuses Picture-in-Picture" {
    try helpers.onFreshThread(members);
}
