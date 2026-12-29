//! Where the caret stands when a document is put into design mode, or an editable element gets the focus, and nothing was selected: at the first place
//! where a user can see it and write (src/html/selection_focus.zig, `firstCaretPosition`, whose head has the rules, and what Chrome 160 and Firefox 162 said
//! of these bodies). No standard says it. (GitHub #2225.)
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const Case = struct {
    /// The body.
    body: []const u8,
    /// The caret: the names of the elements above it, the text it is in, and how far.
    caret: []const u8,
};

/// Both browsers put it there.
const agreed = [_]Case{
    .{ .body = "", .caret = "body@0" },
    .{ .body = "abc", .caret = "body/#abc@0" },
    .{ .body = "  abc", .caret = "body/#  abc@2" },
    .{ .body = "\n  <p>  abc</p>", .caret = "body/p/#  abc@2" },
    .{ .body = "<p></p><p>abc</p>", .caret = "body/p/#abc@0" },
    .{ .body = "<p>\n</p><p>abc</p>", .caret = "body/p/#abc@0" },
    .{ .body = "<p><br></p><p>abc</p>", .caret = "body/p@0" },
    .{ .body = "<p><b></b></p>", .caret = "body@0" },
    .{ .body = "<div><p><b>abc</b></p></div>", .caret = "body/div/p/b/#abc@0" },
    .{ .body = "<span></span>abc", .caret = "body/#abc@0" },
    .{ .body = "<img src=x>abc", .caret = "body@0" },
    .{ .body = "<p>a</p><img src=x>", .caret = "body/p/#a@0" },
    .{ .body = "<hr><p>abc</p>", .caret = "body@0" },
    .{ .body = "<p><input></p>", .caret = "body/p@0" },
    .{ .body = "<iframe></iframe>abc", .caret = "body@0" },
    .{ .body = "<p><span contenteditable=false>no</span>abc</p>", .caret = "body/p@0" },
    .{ .body = "<!--c-->abc", .caret = "body/#abc@0" },
    .{ .body = "<script></script>abc", .caret = "body/#abc@0" },
    .{ .body = "<style></style><p>abc</p>", .caret = "body/p/#abc@0" },
    // What does not collapse is a place: a line feed in a <pre>, two spaces there, and a no-break space.
    .{ .body = "<pre>\n\nabc</pre>", .caret = "body/pre/#\nabc@0" },
    .{ .body = "<pre>  abc</pre>", .caret = "body/pre/#  abc@0" },
    .{ .body = "<p>&nbsp;abc</p>", .caret = "body/p/#\u{a0}abc@0" },
    .{ .body = "<div style=display:contents>abc</div>", .caret = "body/div/#abc@0" },
    // By the tree, not by where a box is.
    .{ .body = "<p>abc</p><p style='position:absolute;top:0'>first</p>", .caret = "body/p/#abc@0" },
};

/// They differ, or neither has it where a user would write.
const chosen = [_]Case{
    // Chrome: into the list. Firefox: before it.
    .{ .body = "<ul>\n<li>\nabc</ul>", .caret = "body/ul/li/#\nabc@1" },
    .{ .body = "<ul><li></ul>", .caret = "body/ul/li@0" },
    .{ .body = "<ul></ul>abc", .caret = "body/#abc@0" },
    .{ .body = "<dl><dt>abc</dl>", .caret = "body/dl/dt/#abc@0" },
    // Chrome: what nobody sees is no place. Firefox: into it.
    .{ .body = "<div hidden>x</div>abc", .caret = "body/#abc@0" },
    .{ .body = "<span style=display:none>x</span>abc", .caret = "body/#abc@0" },
    .{ .body = "<p style=visibility:hidden>x</p><p>abc</p>", .caret = "body/p/#abc@0" },
    .{ .body = "<p style=visibility:hidden>x<b style=visibility:visible>y</b></p>", .caret = "body/p/b/#y@0" },
    .{ .body = "<div inert>abc</div>def", .caret = "body/#def@0" },
    // Firefox: before a part that cannot be written in. Chrome: none at all.
    .{ .body = "<div contenteditable=false>no</div>abc", .caret = "body@0" },
    // Chrome: into the button. Firefox: behind it.
    .{ .body = "<button>x</button>abc", .caret = "body@0" },
    // Both: into the drawing's text, or behind an empty one.
    .{ .body = "<svg><text>x</text></svg>abc", .caret = "body@0" },
    // Both: before the table.
    .{ .body = "<table>\n<tr>\n<td>abc</table>", .caret = "body/table/tbody/tr/td/#abc@0" },
};

const script =
    \\globalThis.caretIn = (body, how) => {
    \\  const frame = document.body.appendChild(document.createElement('iframe')), page = frame.contentDocument;
    \\  page.open(); page.write('<!doctype html><body>'); page.close();
    \\  page.body.innerHTML = body;
    \\  if (how === 'design mode') page.designMode = 'on'; else { page.body.contentEditable = 'true'; page.body.focus(); }
    \\  const selection = page.getSelection(), at = selection.anchorNode, path = [];
    \\  if (selection.rangeCount !== 1 || !selection.isCollapsed) return 'no caret';
    \\  for (let node = at; node !== page.documentElement; node = node.parentNode) path.unshift(node.nodeType === 3 ? '#' + node.data : node.localName);
    \\  frame.remove();
    \\  return path.join('/') + '@' + selection.anchorOffset;
    \\};
;

fn run() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(script);
    var failures: usize = 0;
    for ([_][]const Case{ &agreed, &chosen }) |cases| for (cases) |case| for ([_][]const u8{ "design mode", "focus" }) |how| {
        const source = try std.fmt.allocPrint(std.testing.allocator, "caretIn({f}, {f})", .{ std.json.fmt(case.body, .{}), std.json.fmt(how, .{}) });
        defer std.testing.allocator.free(source);
        const said = try page.evaluate(source);
        defer std.testing.allocator.free(said);
        if (std.mem.eql(u8, said, case.caret)) continue;
        std.debug.print("{s} of {f}: expected {f}, got {f}\n", .{ how, std.json.fmt(case.body, .{}), std.json.fmt(case.caret, .{}), std.json.fmt(said, .{}) });
        failures += 1;
    };
    try std.testing.expectEqual(@as(usize, 0), failures);
    // A selection that the document has already is left alone.
    try page.run("frame = document.body.appendChild(document.createElement('iframe')); page = frame.contentDocument; page.body.innerHTML = '<p>abc</p>'; page.getSelection().collapse(page.body.firstChild.firstChild, 2); page.designMode = 'on'");
    const kept = try page.evaluate("page.getSelection().anchorOffset");
    defer std.testing.allocator.free(kept);
    try std.testing.expectEqualStrings("2", kept);
}

test "a document in design mode, and an editable element with the focus, have their caret at the first place where a user can write" {
    try helpers.onFreshThread(run);
}
