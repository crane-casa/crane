//! Which empty elements keep a line for the caret (dom.layout_source `lineIfEmpty`): the
//! root of an editable region, and no element that is editable by its parent. The parent
//! is the one in the node tree: a child of an editable shadow host is editable by it,
//! wherever its slot shows it, and is no root. The rows are what Chrome 160 and Firefox
//! 162 answer, both of them.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const platform = @import("platform");
const Browser = browser_mod.Browser;

const markup =
    \\<!doctype html><style>body { margin: 0; font: 10px/10px monospace } p, div, section { margin: 0; display: block } slot { display: contents }</style><body>
    \\<div id=plain contenteditable></div><div id=parent contenteditable><p id=child></p></div>
    \\<div id=named contenteditable><p id=first></p><p id=second slot=b></p><p id=unslotted slot=none></p></div>
    \\<div id=manual contenteditable><p id=assigned></p></div><div id=fallback contenteditable></div>
    \\<div id=outer><p id=edited contenteditable></p><p id=other></p></div><div id=inside></div>
    \\<div id=both contenteditable><p id=twice></p></div><div id=deep contenteditable><p id=upper><span id=lower style="display: block"></span></p></div>
    \\<div contenteditable><div contenteditable=false><p id=again contenteditable></p></div></div><div id=toggled><p id=late></p></div>
    \\<iframe srcdoc="<!doctype html><style>* { margin: 0; font: 10px/10px monospace }</style><p id=p></p><div id=host><p id=slotted></p></div>"></iframe>
    \\<script>
    \\globalThis.$ = (id) => document.getElementById(id);
    \\globalThis.shadow = (id, html, options) => { const root = $(id).attachShadow({ mode: 'open', ...options }); root.innerHTML = html; return root; };
    \\shadow('named', '<section id=own></section><section><slot></slot></section><slot name=b></slot>');
    \\const manual = shadow('manual', '<section><slot></slot></section>', { slotAssignment: 'manual' }); manual.querySelector('slot').assign($('assigned'));
    \\shadow('fallback', '<slot><p id=fallen></p></slot>'); shadow('outer', '<slot></slot>'); shadow('inside', '<div contenteditable><p id=e2></p></div><div contenteditable><slot><p id=e3></p></slot></div>');
    \\shadow('both', '<div contenteditable><slot></slot></div>'); shadow('deep', '<section><slot></slot></section>'); shadow('toggled', '<section><slot></slot></section>');
    \\globalThis.high = (...ids) => ids.map((id) => $(id).offsetHeight).join(' ');
    \\globalThis.within = (host, ...ids) => ids.map((id) => $(host).shadowRoot.getElementById(id).offsetHeight).join(' ');
    \\</script>
;

test "bst598 editable lines: an empty element keeps a line when it is the root of an editable region, and no slot makes one" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigate("about:blank", .window);
    const context = browser.current_context orelse return error.NoPage;
    try context.loadHTML(markup, .{ .base_url = "https://bst598.test/" });
    for (0..20) |_| _ = try browser.runEventLoopBlocking(5);
    var wrong: usize = 0;
    for ([_]struct { []const u8, []const u8 }{
        .{ "high('plain', 'child')", "10 0" },
        // The children of an editable shadow host: in a slot, in a named one, assigned by hand, below one, in none.
        .{ "high('first', 'second', 'assigned', 'upper', 'lower', 'unslotted')", "0 0 0 0 0 0" },
        // Its shadow tree and its slot's own content are not editable by it.
        .{ "within('named', 'own') + ' ' + within('fallback', 'fallen')", "0 0" },
        // An editable child of a host that is not, and its sibling.
        .{ "high('edited', 'other')", "10 0" },
        // An editable region of a shadow tree: what is in it, a slot's own content in it, what it shows of the host's.
        .{ "within('inside', 'e2', 'e3') + ' ' + high('twice')", "0 0 0" },
        .{ "high('again')", "10" },
        // Script makes the host editable, and no more.
        .{ "const seen = [high('late')]; $('toggled').contentEditable = 'true'; seen.push(high('late')); $('toggled').removeAttribute('contenteditable'); seen.push(high('late')); seen.join()", "0,0,0" },
        // A document in design mode, and a shadow tree in it.
        .{
            \\const d = document.querySelector('iframe').contentDocument; const root = d.getElementById('host').attachShadow({ mode: 'open' }); root.innerHTML = '<section><slot></slot></section><p id=w></p>';
            \\const all = () => [d.getElementById('p'), d.getElementById('slotted'), root.getElementById('w')].map((e) => e.offsetHeight).join(' ');
            \\const before = all(); d.designMode = 'on'; before + ', ' + all()
            ,
            "0 0 0, 0 0 0",
        },
    }) |row| {
        const got = try context.evaluateScriptToString(row[0], testing.allocator);
        defer testing.allocator.free(got);
        if (std.mem.eql(u8, got, row[1])) continue;
        std.debug.print("{s}: {s}, not {s}\n", .{ row[0], got, row[1] });
        wrong += 1;
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}
