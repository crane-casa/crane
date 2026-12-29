//! A script that selects text in an editable part of a page has the focus go there: by whatever method of Selection, as it did for collapse()
//! alone. Chrome 160 and Firefox 162 answer the same script so (wpt-results/lanes/cmds1/evidence/selfocus/), but where a line says otherwise;
//! Safari 27.3 passes editing/other/insert-space-at-beginning-of-wrapped-line.html, which types after a setBaseAndExtent().

const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const markup = "<p id=t>text</p><input id=i value=field><div id=e contenteditable>ab<b>cd</b></div>" ++
    "<div contenteditable id=o>out<span contenteditable=false>no<span contenteditable id=n>in</span></span></div><div tabindex=0 id=f>focusable</div>";

/// What a page's script does, and which element has the focus then.
const cases = [_][2][]const u8{
    .{ "s.collapse(e.firstChild, 1)", "e" },
    .{ "s.setBaseAndExtent(e.firstChild, 1, e.firstChild, 1)", "e" },
    .{ "s.setBaseAndExtent(e.firstChild, 0, e.lastChild.firstChild, 1)", "e" },
    .{ "s.setBaseAndExtent(e.lastChild.firstChild, 1, e.firstChild, 0)", "e" },
    .{ "s.selectAllChildren(e)", "e" },
    .{ "i.focus(); s.selectAllChildren(e)", "e" },
    .{ "r.selectNodeContents(e); s.removeAllRanges(); s.addRange(r)", "e" },
    .{ "s.setBaseAndExtent(n.firstChild, 0, n.firstChild, 2)", "n" },
    // An inner editable part, and the text around it.
    .{ "s.setBaseAndExtent(o.firstChild, 1, n.firstChild, 1)", "o" },
    // The same made from its end (Firefox 162; Chrome 160 goes by where it ends, and has n).
    .{ "s.setBaseAndExtent(n.firstChild, 1, o.firstChild, 1)", "o" },
    // A caret, by a method that takes a range.
    .{ "r.setStart(e.firstChild, 1); r.collapse(true); s.removeAllRanges(); s.addRange(r)", "e" },
    // What is inert has no focus, and what cannot be written in inside of an editable part gives it to nobody.
    .{ "e.inert = true; s.selectAllChildren(e)", "body" },
    .{ "s.selectAllChildren(o.querySelector('span'))", "body" },
    // What is not in one of them whole moves nothing.
    .{ "s.setBaseAndExtent(t.firstChild, 1, e.firstChild, 1)", "body" },
    .{ "s.collapse(t.firstChild, 1); s.extend(e.firstChild, 1)", "body" },
    .{ "s.selectAllChildren(document.body)", "body" },
    .{ "r.selectNode(e); s.removeAllRanges(); s.addRange(r)", "body" },
    .{ "s.selectAllChildren(f)", "body" },
    .{ "e.focus(); s.setBaseAndExtent(e.firstChild, 1, t.firstChild, 1)", "e" },
    .{ "e.focus(); s.selectAllChildren(t)", "e" },
    .{ "e.focus(); s.removeAllRanges()", "e" },
    // A second range is not taken (Firefox 162 has it, and moves nothing either).
    .{ "s.collapse(t.firstChild, 0); r.selectNodeContents(e); s.addRange(r)", "body" },
};

fn run() !void {
    const page = try helpers.Page.open();
    defer page.close();
    var failures: usize = 0;
    for (cases) |case| {
        const script = try std.fmt.allocPrint(std.testing.allocator, "document.body.innerHTML = {f}; {{ const s = getSelection(), r = document.createRange(); s.removeAllRanges(); {s} }}", .{ std.json.fmt(markup, .{}), case[0] });
        defer std.testing.allocator.free(script);
        try page.run(script);
        const actual = try page.evaluate("document.activeElement.id || document.activeElement.localName");
        defer std.testing.allocator.free(actual);
        if (std.mem.eql(u8, actual, case[1])) continue;
        std.debug.print("{s}: expected {s}, got {s}\n", .{ case[0], case[1], actual });
        failures += 1;
    }
    try std.testing.expectEqual(@as(usize, 0), failures);
    // The selection is there when the page hears of the focus.
    try page.run("document.body.innerHTML = '<div id=e contenteditable>abcd</div>'; heard = []; e.onfocus = () => heard.push('focus ' + getSelection()); getSelection().selectAllChildren(e)");
    const heard = try page.evaluate("heard.join()");
    defer std.testing.allocator.free(heard);
    try std.testing.expectEqualStrings("focus abcd", heard);
    // The caret that a document gets with its design mode is not a script's: the frame has the focus, and its events, when the page gives it
    // (editing/crashtests/designMode-document-will-be-blurred-by-focus-event-listener.html waits for them).
    try page.run("document.body.innerHTML = '<iframe></iframe>'; heard = []; f = frames[0]; f.document.body.innerHTML = '<div>abc</div>'; f.document.designMode = 'on'; f.onfocus = () => heard.push('focus ' + f.getSelection().rangeCount); f.focus()");
    const frame = try page.evaluate("heard.join()");
    defer std.testing.allocator.free(frame);
    try std.testing.expectEqualStrings("focus 1", frame);
}

test "text that a script selects in an editable part of the page has the focus go there" {
    try helpers.onFreshThread(run);
}
