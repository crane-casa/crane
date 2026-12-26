//! A scroll container is a stop of Tab and takes focus(), so that the keyboard scrolls what is in it (HTML 6.6.2, "the scrollable regions of
//! elements that are being rendered and are not inert"; GitHub #1278): one that its user can scroll and that has more than it shows. Tab
//! passes one by that has something focusable in it. The rows are Chrome 160's; Firefox 162's are the same but that Tab stops at each one
//! (wpt-results/lanes/parse2/evidence/focusable-scrollers-chrome-firefox-linux1.txt).
const std = @import("std");
const testing = std.testing;
const events = @import("page_events.zig");
const Fixture = events.Fixture;

const pages = [_]events.Page{.{
    "/",
    \\<!doctype html><title>scrollers</title><style>* { margin: 0 } body { font: 16px/20px monospace } .s { width: 100px; height: 40px } .a { overflow: auto } p { height: 200px; width: 90px } .w { width: 300px; height: 20px }</style>
    \\<button id=first>first</button><div id=w></div><button id=last>last</button>
    \\<script>
    \\who = () => { let a = document.activeElement; while (a && a.shadowRoot && a.shadowRoot.activeElement) a = a.shadowRoot.activeElement; return a ? a.id || a.localName : 'null'; };
    \\put = markup => {
    \\  document.activeElement.blur(); w.innerHTML = markup;
    \\  for (const e of w.querySelectorAll('template[of]')) { const host = e.parentNode; host.attachShadow({ mode: 'open' }).append(e.content.cloneNode(true)); e.remove(); }
    \\  t = document.getElementById('t') ?? document.getElementById('h').shadowRoot.getElementById('t'); first.focus();
    \\};
    \\</script>
    ,
    "",
}};

const Row = struct { name: []const u8, markup: []const u8, tab: []const u8, focus: []const u8, scrolls: bool, press: []const u8 };

const rows = [_]Row{
    .{ .name = "auto", .markup = "<div id=t class=\"s a\"><p>x</p></div>", .tab = "t last", .focus = "t", .scrolls = true, .press = "body" },
    .{ .name = "scroll", .markup = "<div id=t class=s style=\"overflow:scroll\"><p>x</p></div>", .tab = "t last", .focus = "t", .scrolls = true, .press = "body" },
    .{ .name = "hidden", .markup = "<div id=t class=s style=\"overflow:hidden\"><p>x</p></div>", .tab = "last", .focus = "body", .scrolls = false, .press = "body" },
    .{ .name = "clip", .markup = "<div id=t class=s style=\"overflow:clip\"><p>x</p></div>", .tab = "last", .focus = "body", .scrolls = false, .press = "body" },
    .{ .name = "auto, nothing to scroll", .markup = "<div id=t class=\"s a\">x</div>", .tab = "last", .focus = "body", .scrolls = false, .press = "body" },
    .{ .name = "scroll, nothing to scroll", .markup = "<div id=t class=s style=\"overflow:scroll\">x</div>", .tab = "last", .focus = "body", .scrolls = false, .press = "body" },
    .{ .name = "auto, sideways", .markup = "<div id=t class=\"s a\"><p class=w>x</p></div>", .tab = "t last", .focus = "t", .scrolls = false, .press = "body" },
    .{ .name = "overflow-x auto, taller", .markup = "<div id=t class=s style=\"overflow-x:auto;overflow-y:hidden\"><p>x</p></div>", .tab = "last", .focus = "body", .scrolls = false, .press = "body" },
    .{ .name = "with a button in it", .markup = "<div id=t class=\"s a\"><p><button id=b>b</button></p></div>", .tab = "b last", .focus = "t", .scrolls = true, .press = "b" },
    .{ .name = "with a disabled button", .markup = "<div id=t class=\"s a\"><p><button id=b disabled>b</button></p></div>", .tab = "t last", .focus = "t", .scrolls = true, .press = "body" },
    .{ .name = "with tabindex -1 in it", .markup = "<div id=t class=\"s a\"><p><b id=b tabindex=-1>b</b></p></div>", .tab = "t last", .focus = "t", .scrolls = true, .press = "b" },
    .{ .name = "with a link", .markup = "<div id=t class=\"s a\"><p><a id=b href=\"#x\">b</a></p></div>", .tab = "b last", .focus = "t", .scrolls = true, .press = "b" },
    .{ .name = "with a hidden button", .markup = "<div id=t class=\"s a\"><p><button id=b style=\"visibility:hidden\">b</button></p></div>", .tab = "t last", .focus = "t", .scrolls = true, .press = "body" },
    .{ .name = "a scroller in a scroller", .markup = "<div id=o class=\"s a\"><div style=\"height:200px\"><div id=t class=\"s a\"><p>x</p></div></div></div>", .tab = "t last", .focus = "t", .scrolls = true, .press = "body" },
    .{ .name = "tabindex -1", .markup = "<div id=t class=\"s a\" tabindex=-1><p>x</p></div>", .tab = "last", .focus = "t", .scrolls = true, .press = "t" },
    .{ .name = "tabindex 0", .markup = "<div id=t class=\"s a\" tabindex=0><p>x</p></div>", .tab = "t last", .focus = "t", .scrolls = true, .press = "t" },
    .{ .name = "tabindex 0, with a button", .markup = "<div id=t class=\"s a\" tabindex=0><p><button id=b>b</button></p></div>", .tab = "t b last", .focus = "t", .scrolls = true, .press = "b" },
    .{ .name = "inert", .markup = "<div id=t class=\"s a\" inert><p>x</p></div>", .tab = "last", .focus = "body", .scrolls = false, .press = "body" },
    .{ .name = "hidden by visibility", .markup = "<div id=t class=\"s a\" style=\"visibility:hidden\"><p>x</p></div>", .tab = "last", .focus = "body", .scrolls = false, .press = "body" },
    .{ .name = "ul", .markup = "<ul id=t class=\"s a\"><li>1<li>2<li>3<li>4</ul>", .tab = "t last", .focus = "t", .scrolls = true, .press = "body" },
    .{ .name = "section", .markup = "<section id=t class=\"s a\"><p>x</p></section>", .tab = "t last", .focus = "t", .scrolls = true, .press = "body" },
    .{ .name = "fieldset disabled", .markup = "<fieldset disabled id=t class=\"s a\"><p>x</p></fieldset>", .tab = "last", .focus = "body", .scrolls = false, .press = "body" },
    .{ .name = "contenteditable in it", .markup = "<div id=t class=\"s a\"><p id=b contenteditable>x</p></div>", .tab = "b last", .focus = "t", .scrolls = true, .press = "b" },
    .{ .name = "iframe in it", .markup = "<div id=t class=\"s a\"><p><iframe id=b></iframe></p></div>", .tab = "b last", .focus = "t", .scrolls = true, .press = "b" },
    .{ .name = "in a shadow tree", .markup = "<div id=h><template of><div id=t style=\"overflow:auto;width:100px;height:40px\"><p style=\"height:200px\">x</p></div></template></div>", .tab = "t last", .focus = "t", .scrolls = true, .press = "body" },
    .{ .name = "with a slot for a button", .markup = "<div id=h><template of><div id=t style=\"overflow:auto;width:100px;height:40px\"><slot></slot><p style=\"height:200px\">x</p></div></template><button id=b>b</button></div>", .tab = "b last", .focus = "t", .scrolls = true, .press = "b" },
};

fn key(f: *Fixture, name: []const u8, code: u32) !void {
    for ([_][]const u8{ "rawKeyDown", "keyUp" }) |kind| {
        _ = try f.call("Input.dispatchKeyEvent", try std.fmt.allocPrint(f.arena_state.allocator(), "{{\"type\":\"{s}\",\"key\":\"{s}\",\"code\":\"{s}\",\"windowsVirtualKeyCode\":{d}}}", .{ kind, name, name, code }));
    }
}

test "a scroll container takes the focus from Tab and from focus(), and the arrows scroll it" {
    var f: Fixture = .{};
    try f.start(.{}, &pages);
    defer f.stop();
    try f.enable();
    try f.navigate("/");
    const arena = f.arena_state.allocator();
    var failures: usize = 0;
    for (rows) |row| {
        errdefer std.debug.print("{s}\n", .{row.name});
        try f.run(try std.fmt.allocPrint(arena, "put({f})", .{std.json.fmt(row.markup, .{})}));
        var stops: std.ArrayList(u8) = .empty;
        for (0..3) |i| {
            try key(&f, "Tab", 9);
            const at = try f.evaluate("who()");
            try stops.print(arena, "{s}{s}", .{ if (i == 0) "" else " ", at });
            if (std.mem.eql(u8, at, "last") or std.mem.eql(u8, at, "body")) break;
        }
        const focused = try f.evaluate("document.activeElement.blur(), t.focus(), who() + ' ' + t.tabIndex + ' ' + t.matches(':focus')");
        try key(&f, "ArrowDown", 40);
        const scrolls = try f.evaluate("(() => { const before = t.scrollTop > 0; document.activeElement.blur(); t.scrollTop = 0; return String(before); })()");
        const place = try f.evaluate("(r => (r.x + 3) + ',\"y\":' + (r.y + 3))(t.getBoundingClientRect())");
        for ([_][]const u8{ "mousePressed", "mouseReleased" }) |kind| _ = try f.call("Input.dispatchMouseEvent", try std.fmt.allocPrint(arena, "{{\"type\":\"{s}\",\"x\":{s},\"button\":\"left\",\"clickCount\":1}}", .{ kind, place }));
        const press = try f.evaluate("who()");
        const said = try std.fmt.allocPrint(arena, "Tab {s}, focus() {s}, scrolls {s}, press {s}", .{ stops.items, focused, scrolls, press });
        const tab_index = if (std.mem.indexOf(u8, row.name, "tabindex 0") != null) "0" else "-1";
        const wanted = try std.fmt.allocPrint(arena, "Tab {s}, focus() {s} {s} {}, scrolls {}, press {s}", .{ row.tab, row.focus, tab_index, std.mem.eql(u8, row.focus, "t"), row.scrolls, row.press });
        if (std.mem.eql(u8, wanted, said)) continue;
        failures += 1;
        std.debug.print("{s}: expected {s}\n{s}: got      {s}\n", .{ row.name, wanted, row.name, said });
    }
    try testing.expectEqual(0, failures);
}
