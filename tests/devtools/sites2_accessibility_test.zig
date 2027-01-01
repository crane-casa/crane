//! What a client reads in the accessibility tree of the pages of real sites, where it was told something else than the page has
//! (GitHub #1387): a picture's text run together with the word before it, an icon's link without the name that its title gives,
//! the text of a section's header given twice, the bullets and the generated text of what is hidden, a canvas that is not there though
//! its contents are, the words that a video, an audio, a progress or a meter has for a browser that does not know it, the text that a
//! closed details keeps from view (GitHub #1462), and the white space that a sheet clears floats with (GitHub #1520).
//!
//! The trees are Chrome 160's. The names are what Chrome 160 and Firefox 162 have, but where it is said.
const std = @import("std");
const testing = std.testing;
const Harness = @import("cdpd1_harness.zig").Harness;

const head = "data:text/html;charset=utf-8,<!doctype html><title>T</title>";

const Reader = struct {
    nodes: std.StringHashMapUnmanaged(std.json.Value) = .empty,
    out: std.ArrayList(u8) = .empty,

    fn of(h: *Harness, page: []const u8) !Reader {
        try h.load(page);
        return shown(h);
    }

    /// Of the page that is there.
    fn shown(h: *Harness) !Reader {
        var self: Reader = .{};
        const nodes = (try h.call("Accessibility.getFullAXTree", "{}")).object.get("nodes").?;
        for (nodes.array.items) |node| try self.nodes.put(h.arena(), node.object.get("nodeId").?.string, node);
        try self.show(h.arena(), nodes.array.items[0], 0);
        return self;
    }

    /// The objects under `node` that a client is shown, one a line, under the ones that they are in.
    fn show(self: *Reader, a: std.mem.Allocator, node: std.json.Value, depth: usize) !void {
        for (node.object.get("childIds").?.array.items) |id| {
            const child = self.nodes.get(id.string) orelse continue;
            var inside = depth;
            if (!child.object.get("ignored").?.bool) {
                const role = child.object.get("role").?.object.get("value").?.string;
                if (std.mem.eql(u8, role, "InlineTextBox")) continue;
                const name = if (child.object.get("name")) |name| name.object.get("value").?.string else "";
                try self.out.appendNTimes(a, ' ', depth);
                try self.out.print(a, "{s} \"{s}\"\n", .{ role, name });
                inside += 1;
            }
            try self.show(a, child, inside);
        }
    }

    /// The names of the links, the buttons and the headings, one after another, but for those that are in one of them.
    fn names(self: *const Reader, a: std.mem.Allocator) ![]const []const u8 {
        var out: std.ArrayList([]const u8) = .empty;
        var lines = std.mem.splitScalar(u8, self.out.items, '\n');
        var in: ?usize = null;
        while (lines.next()) |line| {
            const text = std.mem.trimStart(u8, line, " ");
            const depth = line.len - text.len;
            if (in) |outer| if (depth > outer) continue;
            in = null;
            inline for (.{ "link ", "button ", "heading " }) |role| if (std.mem.startsWith(u8, text, role)) {
                try out.append(a, text[role.len..]);
                in = depth;
            };
        }
        return out.items;
    }
};

const Case = struct { html: []const u8, name: []const u8 };

/// Each of `cases` is one link, button or heading of a page that begins with `before`, and has its name.
fn expectNames(comptime before: []const u8, comptime cases: []const Case) !void {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const page = comptime page: {
        var all: []const u8 = head ++ before;
        for (cases) |case| all = all ++ case.html;
        break :page all;
    };
    const names = try (try Reader.of(&h, page)).names(h.arena());
    try testing.expectEqual(cases.len, names.len);
    var want: std.ArrayList(u8) = .empty;
    var found: std.ArrayList(u8) = .empty;
    for (cases, names) |case, name| {
        try want.print(h.arena(), "\"{s}\" {s}\n", .{ case.name, case.html });
        try found.print(h.arena(), "{s} {s}\n", .{ name, case.html });
    }
    try testing.expectEqualStrings(want.items, found.items);
}

test "a picture's alternative text, a label, a title and a control are words of their own in a name" {
    try expectNames("<b id=other hidden>two</b>", &.{
        .{ .html = "<a href=%23>one<img alt=two src='data:,'></a>", .name = "one two" },
        .{ .html = "<a href=%23><img alt=one src='data:,'>two</a>", .name = "one two" },
        .{ .html = "<a href=%23><img alt=one src='data:,'><img alt=two src='data:,'></a>", .name = "one two" },
        .{ .html = "<a href=%23>one<svg role=img aria-label=two width=9 height=9></svg></a>", .name = "one two" },
        .{ .html = "<a href=%23>one<svg width=9 height=9><title>two</title></svg></a>", .name = "one two" },
        .{ .html = "<a href=%23>one<span aria-label=two>x</span></a>", .name = "one two" },
        .{ .html = "<a href=%23>one<span aria-labelledby=other>x</span></a>", .name = "one two" },
        .{ .html = "<a href=%23>one<abbr title=two></abbr></a>", .name = "one two" },
        .{ .html = "<a href=%23>one<b><img alt=two src='data:,'></b></a>", .name = "one two" },
        .{ .html = "<button>one<canvas aria-label=two width=9 height=9></canvas></button>", .name = "one two" },
        .{ .html = "<h2>one<a href=%23 aria-label=two>x</a>three</h2>", .name = "one two three" },
        .{ .html = "<h2>one<button style='display: inline'>two</button></h2>", .name = "one two" },
        .{ .html = "<h2>one<span role=button>two</span></h2>", .name = "one two" },
        // (Firefox 162 leaves the text of a drawing out of the name.)
        .{ .html = "<h2>one<svg width=50 height=20><text>two</text></svg></h2>", .name = "one two" },
    });
}

test "a picture is a word of its own in an element that is told, too" {
    // Firefox 162. (Chrome 160 has "one two" for a picture in a <b> and "onetwo" for one in an <em>.)
    try expectNames("", &.{.{ .html = "<a href=%23>one<em><img alt=two src='data:,'></em></a>", .name = "one two" }});
}

test "the letters of one word stay together in a name" {
    try expectNames("<style>.g::before { content: 'two' }</style>", &.{
        .{ .html = "<a href=%23>one<span>two</span></a>", .name = "onetwo" },
        .{ .html = "<a href=%23>one<b>two</b></a>", .name = "onetwo" },
        .{ .html = "<a href=%23>one<sup>two</sup></a>", .name = "onetwo" },
        .{ .html = "<a href=%23>one<x-y>two</x-y></a>", .name = "onetwo" },
        .{ .html = "<a href=%23>one<i class=g></i></a>", .name = "onetwo" },
        .{ .html = "<a href=%23>one<img alt='' src='data:,'>two</a>", .name = "onetwo" },
        .{ .html = "<a href=%23>one<svg aria-hidden=true width=9 height=9><title>x</title></svg>two</a>", .name = "onetwo" },
        .{ .html = "<a href=%23>one<span aria-label=''>two</span></a>", .name = "onetwo" },
        .{ .html = "<h2>one<a href=%23>two</a></h2>", .name = "onetwo" },
        .{ .html = "<div contenteditable><h2>one<b>two</b></h2></div>", .name = "onetwo" },
    });
}

test "generated text has the case that it is shown in" {
    try expectNames("<style>.a::before { content: 'gen one '; text-transform: uppercase } .b::after { content: ' LATER on'; text-transform: lowercase } .c::before { content: 'two words '; text-transform: capitalize } " ++
        ".d::before { content: 'as it is ' } .e { counter-reset: n 3 } .e::before { content: counter(n, lower-roman) ' part '; text-transform: uppercase } " ++
        ".f::before { content: 'pic' / 'alt words '; text-transform: uppercase }</style>", &.{
        .{ .html = "<a href=x: class=a>x</a>", .name = "GEN ONE x" },
        .{ .html = "<a href=x: class=b>x</a>", .name = "x later on" },
        .{ .html = "<a href=x: class=c>x</a>", .name = "Two Words x" },
        // From the element that it is in.
        .{ .html = "<a href=x: class=d style='text-transform: uppercase'>x</a>", .name = "AS IT IS X" },
        // (Chrome 160 leaves the counter out of the name, and has it in the tree: "III".)
        .{ .html = "<a href=x: class=e>x</a>", .name = "III PART x" },
        // What is said in its place is not on the screen.
        .{ .html = "<a href=x: class=f>x</a>", .name = "alt words x" },
        .{ .html = "<h2 lang=tr class=a>iki</h2>", .name = "GEN ONE iki" },
    });
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const reader: Reader = try .of(&h, head ++ "<style>p { counter-reset: n 3 } p::before { content: 'part ' counter(n, lower-roman) 'rd'; text-transform: capitalize } .m::marker { content: 'note '; text-transform: uppercase } " ++
        "ul { list-style-type: lower-roman; text-transform: uppercase }</style><p>x</p><ul><li class=m>it</li><li>it</li></ul>");
    try testing.expectEqualStrings(
        \\paragraph ""
        \\ StaticText "Part "
        \\ StaticText "Iii"
        \\ StaticText "rd"
        \\ StaticText "x"
        \\list ""
        \\ listitem ""
        \\  ListMarker "NOTE "
        \\  StaticText "IT"
        \\ listitem ""
        \\  ListMarker "ii. "
        \\  StaticText "IT"
        \\
    , reader.out.items);
}

test "a title names what has nothing in it but empty boxes" {
    try expectNames("", &.{
        .{ .html = "<a href=%23 title=two><i style='display: inline-block; width: 9px; height: 9px'></i></a>", .name = "two" },
        .{ .html = "<a href=%23 title=two> </a>", .name = "two" },
        .{ .html = "<button title=two> <div></div> </button>", .name = "two" },
        // Firefox 162. (Chrome 160 names them with two spaces and with a no-break space.)
        .{ .html = "<a href=%23 title=two><br></a>", .name = "two" },
        .{ .html = "<a href=%23 title=two>&nbsp;</a>", .name = "two" },
    });
}

test "the header and the footer of a section have no name of what is in them" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const read = try Reader.of(&h, head ++ "<section><header>text <a href=%23>and links</a> of a header</header><footer>foot</footer></section><article><header aria-label=named>x</header></article>");
    try testing.expectEqualStrings(
        \\generic ""
        \\ sectionheader ""
        \\  StaticText "text "
        \\  link "and links"
        \\   StaticText "and links"
        \\  StaticText " of a header"
        \\ sectionfooter ""
        \\  StaticText "foot"
        \\article ""
        \\ sectionheader "named"
        \\  StaticText "x"
        \\
    , read.out.items);
}

test "the markers and the generated text of what is hidden are not told" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const read = try Reader.of(&h, head ++ "<style>.g::before { content: 'gen' } .l { list-style-type: '- ' }</style>" ++
        "<ul aria-hidden=true><li>one</ul><ul inert><li>two</ul><ul style='visibility: hidden'><li>three</ul><ul style='display: none'><li>four</ul><ul><li aria-hidden=true>five<li class=l>six</ul>" ++
        "<p aria-hidden=true><b class=g>one</b></p><p inert><b class=g>two</b></p><p style='visibility: hidden'><b class=g>three</b></p><p><b class=g>four</b></p>");
    try testing.expectEqualStrings(
        \\list ""
        \\ listitem ""
        \\  ListMarker "- "
        \\  StaticText "six"
        \\paragraph ""
        \\ StaticText "gen"
        \\ StaticText "four"
        \\
    , read.out.items);
}

test "a canvas that has something in it is told, with the text in it" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const read = try Reader.of(&h, head ++ "<canvas width=100 height=50></canvas><canvas width=100 height=50 aria-label=named></canvas><canvas width=1 height=1><p>in <b>it</b></p></canvas>" ++
        "<canvas width=100 height=50> <button>press</button> text</canvas><canvas style='display: none'>no</canvas>");
    try testing.expectEqualStrings(
        \\generic ""
        \\ Canvas "named"
        \\ Canvas ""
        \\  paragraph ""
        \\   StaticText "in "
        \\   generic ""
        \\    StaticText "it"
        \\ Canvas ""
        \\  StaticText " "
        \\  button "press"
        \\   StaticText "press"
        \\  StaticText " text"
        \\
    , read.out.items);
}

test "a drawing that has nothing to read in it is an image" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const read = try Reader.of(&h, head ++ "<svg width=9 height=9><rect width=9 height=9 /></svg><svg width=9 height=9><title>titled</title><rect width=9 height=9 /></svg>" ++
        "<svg width=9 height=9><a href=%23><rect width=9 height=9 /></a></svg><svg width=9 height=9></svg><svg width=9 height=9><g aria-label=group><rect width=9 height=9 /></g></svg>" ++
        "<svg width=9 height=9 aria-hidden=true><rect width=9 height=9 /></svg>");
    try testing.expectEqualStrings(
        \\generic ""
        \\ image ""
        \\ image "titled"
        \\ SvgRoot ""
        \\  link ""
        \\ SvgRoot ""
        \\  group "group"
        \\
    , read.out.items);
}

test "what a video, an audio, a progress and a meter have for a browser that does not know them is not told" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const read = try Reader.of(&h, head ++ "<video><p>no video</p></video><audio controls><p>no audio</p></audio><progress value=1 max=2><b>no progress</b></progress><meter value=1><b>no meter</b></meter>" ++
        "<button><video>no video</video>play</button>");
    // (Chrome 160 tells the controls of the audio too.)
    try testing.expectEqualStrings(
        \\generic ""
        \\ Video ""
        \\ Audio ""
        \\ progressbar ""
        \\ meter ""
        \\ button "play"
        \\  Video ""
        \\  StaticText "play"
        \\
    , read.out.items);
}

test "an object tells what it shows: its picture and nothing in it, or what is in it" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const read = try Reader.of(&h, head ++ "<div><object data='data:image/gif;base64,R0lGODlhAQABAIAAAP///wAAACH5BAEAAAAALAAAAAABAAEAAAICRAEAOw=='><p>no picture</p></object></div>" ++
        "<div><object><p>shown <b>here</b></p>text</object></div>");
    try testing.expectEqualStrings(
        \\generic ""
        \\ PluginObject ""
        \\generic ""
        \\ PluginObject ""
        \\  paragraph ""
        \\   StaticText "shown "
        \\   StaticText "here"
        \\  StaticText "text"
        \\
    , read.out.items);
}

test "a box with the display of a cell or a row, and no row or table around it, is neither" {
    // gov.uk writes its icons and buttons side by side with it. (CSS 2 17.2.1 puts an anonymous table around such a box.)
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const read = try Reader.of(&h, head ++ "<style>.t { display: table } .r { display: table-row } .c { display: table-cell } .g { display: table-row-group }</style>" ++
        "<section aria-label=alone><div class=c><a href=%23>one</a></div><div class=c>two</div></section><section aria-label=row><div class=r>three</div></section>" ++
        "<section aria-label=table><div class=t><div class=r><div class=c>four</div></div><div class=g><div class=r><div class=c>five</div></div></div></div></section>");
    try testing.expectEqualStrings(
        \\region "alone"
        \\ generic ""
        \\  link "one"
        \\   StaticText "one"
        \\ generic ""
        \\  StaticText "two"
        \\region "row"
        \\ StaticText "three"
        \\region "table"
        \\ LayoutTable ""
        \\  LayoutTableRow ""
        \\   LayoutTableCell "four"
        \\    StaticText "four"
        \\  LayoutTableRow ""
        \\   LayoutTableCell "five"
        \\    StaticText "five"
        \\
    , read.out.items);
}

test "the text that a closed details or a hidden box keeps from view is not told, and is in no name" {
    // The elements in there were left out, and the text that stands in it directly was told. (HTML 15.5.5 gives the contents of a closed
    // details `content-visibility: hidden`; CSS Containment 2, 4.6: skipped contents are left out of the accessibility tree.) A label names what
    // refers to it wherever it is hidden (AccName 2A; Chrome 160 does not find one that is hidden in this way).
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const read = try Reader.of(&h, head ++ "<details><summary>s1</summary>text1<p>para1</p> tail1</details>" ++
        "<details open><summary>s2</summary>text2<details><summary>s3</summary>text3</details></details>" ++
        "<div hidden=until-found>text<p>para</p></div><div style='content-visibility: hidden'>text<p>para</p></div>" ++
        "<button><details><summary>s4</summary>text4<b>bold4</b></details></button>" ++
        "<div id=host>light5</div><script>host.attachShadow({ mode: 'open' }).innerHTML = '<details><summary>s5</summary>text5<slot></slot></details>'</script>" ++
        "<a href=/ aria-labelledby=label6>x</a><details><summary>s6</summary><b id=label6>label6</b></details>");
    try testing.expectEqualStrings(
        \\group ""
        \\ DisclosureTriangle "s1"
        \\  StaticText "s1"
        \\group ""
        \\ DisclosureTriangle "s2"
        \\  StaticText "s2"
        \\ StaticText "text2"
        \\ group ""
        \\  DisclosureTriangle "s3"
        \\   StaticText "s3"
        \\button "s4"
        \\ group ""
        \\  DisclosureTriangle "s4"
        \\   StaticText "s4"
        \\generic ""
        \\ group ""
        \\  DisclosureTriangle "s5"
        \\   StaticText "s5"
        \\link "label6"
        \\ StaticText "x"
        \\group ""
        \\ DisclosureTriangle "s6"
        \\  StaticText "s6"
        \\
    , read.out.items);
}

/// White space alone in a box of its own, or nothing at all: what clears floats, and what draws a shape.
const blank_boxes = "<style>.t::before,.t::after{content:' ';display:table}.e::after{content:'';display:block;clear:both}.b::before{content:' ';display:block}" ++
    ".a::before{content:' ';position:absolute;width:9px;height:9px}.l::before{content:' ';float:left}.p::before{content:' ';display:block;white-space:pre}" ++
    ".n::before{content:'%5Ca0';display:block}.f{display:flex}.f::before,.i::before{content:' '}</style>";

test "the white space that a sheet puts into a box of its own is not told, and what clears floats makes no box around the text beside it" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const reader: Reader = try .of(&h, head ++ blank_boxes ++ "<div class=t>table</div><hr><div class=t></div><hr><p class=t>paragraph</p><div class=e>empty</div><div class=b>block</div>" ++
        "<div class=a>absolute</div><div class=l>float</div><div class=p>pre</div><div class=n>no-break</div><div class=f>flex</div>" ++
        "<p>one<span class=i>two</span></p><button class=t>button</button><a class=t href=%23x>link</a>");
    // (Chrome 160 has a box around the no-break space, two spaces for the one between "one" and "two", and two before and after the texts of the
    // button and of the link, where nothing is shown.)
    try testing.expectEqualStrings(
        \\StaticText "table"
        \\separator ""
        \\separator ""
        \\StaticText "paragraph"
        \\StaticText "empty"
        \\StaticText "block"
        \\generic ""
        \\ StaticText "absolute"
        \\generic ""
        \\ StaticText "float"
        \\StaticText "pre"
        \\
    ++ "StaticText \"\u{a0}\"\n" ++
        \\StaticText "no-break"
        \\StaticText "flex"
        \\paragraph ""
        \\ StaticText "one"
        \\ StaticText " "
        \\ StaticText "two"
        \\button "button"
        \\ StaticText "button"
        \\link "link"
        \\ StaticText "link"
        \\
    , reader.out.items);
}

test "a paragraph is told with a picture or a letter that floats in it, and a block with what is placed in it" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const reader: Reader = try .of(&h, head ++ "<p>beside<b style='float:left'>floated</b></p><hr><div>under<i style='position:absolute'>placed</i></div><hr><div><i style='float:left'>alone</i></div><hr>" ++
        "<p>before<b style='display:block'>block</b></p><hr><p>text<img alt=picture style='float:left' src='data:,'></p>");
    try testing.expectEqualStrings(
        \\paragraph ""
        \\ StaticText "beside"
        \\ generic ""
        \\  StaticText "floated"
        \\separator ""
        \\generic ""
        \\ StaticText "under"
        \\ generic ""
        \\  StaticText "placed"
        \\separator ""
        \\generic ""
        \\ generic ""
        \\  StaticText "alone"
        \\separator ""
        \\StaticText "before"
        \\generic ""
        \\ StaticText "block"
        \\separator ""
        \\paragraph ""
        \\ StaticText "text"
        \\ image "picture"
        \\
    , reader.out.items);
}

test "an agent's snapshot of a page has no line for what clears floats" {
    var h: @import("mcp1_harness.zig").Harness = .{};
    try h.start();
    defer h.stop();
    const page = "data:text/html,<title>T</title><style>.t::before,.t::after{content:' ';display:table}</style><div class=t>one</div><div class=t></div><div class=t>two</div>";
    try testing.expect(!(try h.tool("navigate_page", "{\"pageId\":1,\"url\":\"" ++ page ++ "\"}")).is_error);
    const snapshot = try h.tool("take_snapshot", "{\"pageId\":1}");
    try testing.expect(!snapshot.is_error);
    // Below the title and the page itself.
    const at = std.mem.indexOf(u8, snapshot.text, "\n  ") orelse return error.NothingInThePage;
    try testing.expectEqualStrings("  uid=1_1 \"one\"\n  uid=1_2 \"two\"\n", snapshot.text[at + 1 ..]);
}

test "the generated text of a component's host, of what is in its slot and of its parts comes and goes with the width of the window" {
    // What a sheet says of itself was kept from the window that it was first read for: a component whose rules for a phone hold in a window
    // that has become narrow had none of these.
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    const wide =
        \\paragraph ""
        \\ StaticText "i"
        \\paragraph ""
        \\ StaticText "t"
        \\paragraph ""
        \\ StaticText "p"
        \\
    ;
    const narrow =
        \\paragraph ""
        \\ StaticText "hosts"
        \\ StaticText "i"
        \\paragraph ""
        \\ StaticText "slots"
        \\ StaticText "t"
        \\paragraph ""
        \\ StaticText "parts"
        \\ StaticText "p"
        \\
    ;
    _ = try h.call("Emulation.setDeviceMetricsOverride", "{\"width\":1000,\"height\":800,\"deviceScaleFactor\":1,\"mobile\":false}");
    try testing.expectEqualStrings(wide, (try Reader.of(&h, head ++ "<style>@media (max-width: 600px) { %23card::part(title)::before { content: 'parts' } }</style><p id=host></p><p id=slotted><b>t</b></p><p id=card></p><script>" ++
        "host.attachShadow({ mode: 'open' }).innerHTML = `<style>@media (max-width: 600px) { :host::before { content: 'hosts' } }</style><i>i</i>`;" ++
        "slotted.attachShadow({ mode: 'open' }).innerHTML = `<style>@media (max-width: 600px) { ::slotted(b)::before { content: 'slots' } }</style><slot></slot>`;" ++
        "card.attachShadow({ mode: 'open' }).innerHTML = `<b part=title>p</b>`;</script>")).out.items);
    _ = try h.call("Emulation.setDeviceMetricsOverride", "{\"width\":500,\"height\":800,\"deviceScaleFactor\":1,\"mobile\":false}");
    try testing.expectEqualStrings(narrow, (try Reader.shown(&h)).out.items);
    _ = try h.call("Emulation.setDeviceMetricsOverride", "{\"width\":1000,\"height\":800,\"deviceScaleFactor\":1,\"mobile\":false}");
    try testing.expectEqualStrings(wide, (try Reader.shown(&h)).out.items);
}

test "an a without href that hears that it is pressed is a link (GitHub #2574)" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    // Chrome 160's tree. HTML-AAM has a `generic` for each of them (docs/deviations.md).
    const page = head ++ "<p><a id=click>a</a> <a id=mousedown>b</a> <a id=mouseup>c</a> <a onclick=''>d</a> <a id=keydown>e</a> <a id=pointerdown>f</a> <a tabindex=0>g</a> <a name=n>h</a> <span id=span>i</span> <a href=x>j</a>" ++
        "<svg><a id=drawn><text>k</text></a></svg></p><script>for (const t of ['click', 'mousedown', 'mouseup', 'keydown', 'pointerdown']) document.getElementById(t).addEventListener(t, () => {});" ++
        "span.onclick = drawn.onclick = () => {}; const f = () => {}; globalThis.hears = (e, is) => e[is ? 'addEventListener' : 'removeEventListener']('click', f);</script>";
    var names = try (try Reader.of(&h, page)).names(h.arena());
    try testing.expectEqualStrings("\"a\",\"b\",\"c\",\"d\",\"j\",\"k\"", try std.mem.join(h.arena(), ",", names));
    // With its listener the role comes and goes.
    _ = try h.call("Runtime.evaluate", "{\"expression\":\"hears(document.querySelector('[name]'), true)\"}");
    names = try (try Reader.shown(&h)).names(h.arena());
    try testing.expectEqualStrings("\"a\",\"b\",\"c\",\"d\",\"h\",\"j\",\"k\"", try std.mem.join(h.arena(), ",", names));
    _ = try h.call("Runtime.evaluate", "{\"expression\":\"hears(document.querySelector('[name]'), false)\"}");
    names = try (try Reader.shown(&h)).names(h.arena());
    try testing.expectEqualStrings("\"a\",\"b\",\"c\",\"d\",\"j\",\"k\"", try std.mem.join(h.arena(), ",", names));
}
