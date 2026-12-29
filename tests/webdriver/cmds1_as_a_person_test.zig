//! What a client of WebDriver does as a person at the page would: types where the text is, points at places, clicks what is there to see (GitHub
//! #2168). What Chrome 160 and Firefox 162 make of each: webdriver/tests/classic of the web platform tests, which both pass here but where the
//! test says otherwise. Safari was not asked.

const std = @import("std");
const testing = std.testing;
const Client = @import("session_site.zig").Client;
const Page = @import("session_site.zig").Page;

const pages = [_]Page{
    .{ "/edit", "<!doctype html><title>edit</title><div id=plain contenteditable>Hello,</div><div id=rich contenteditable>Hel<span>lo</span>,</div>" ++
        "<div id=empty contenteditable></div><div id=low contenteditable style='margin-top: 200vh'>low</div><input id=file type=file multiple><input id=date type=date>", "" },
    .{ "/inner", "<!doctype html><title>inner</title><div id=outer contenteditable>text <span contenteditable=false><span id=inner contenteditable>caption</span></span></div>", "" },
    .{ "/point", "<!doctype html><title>point</title><style>body { margin: 0 } div { position: absolute }</style>" ++
        "<div id=box style='left: 100px; top: 100px; width: 200px; height: 100px'></div><div id=out style='left: -200px; top: -100px; width: 100px; height: 50px'></div>" ++
        "<script>events = []; for (const t of ['pointermove', 'mousemove', 'dblclick', 'click', 'wheel']) addEventListener(t, e => events.push([t, e.clientX, e.clientY]))</script>", "" },
    .{ "/long", "<!doctype html><title>long</title><style>body { margin: 0 } #part { margin-top: calc(100vh - 5px); height: 200px } #low { margin-top: 100vh; height: 20px }</style>" ++
        "<div id=part></div><div id=low></div><script>clicks = 0; addEventListener('click', () => clicks++)</script>", "" },
    .{ "/links", "<!doctype html><title>links</title><a id=a href=#>&nbsp;link text&nbsp;</a><a id=b href=#> &#x3000;other </a>", "" },
};

/// One source of `kind`, a pointer's with its `type`, with the actions `actions` (JSON).
fn perform(client: *Client, kind: []const u8, actions: []const u8) ![]const u8 {
    const is_pointer = !std.mem.eql(u8, kind, "wheel") and !std.mem.eql(u8, kind, "key");
    return client.say(.POST, "/actions", if (is_pointer)
        try client.format("{{\"actions\":[{{\"type\":\"pointer\",\"id\":\"{s}\",\"parameters\":{{\"pointerType\":\"{s}\"}},\"actions\":[{s}]}}]}}", .{ kind, kind, actions })
    else
        try client.format("{{\"actions\":[{{\"type\":\"{s}\",\"id\":\"{s}\",\"actions\":[{s}]}}]}}", .{ kind, kind, actions }));
}

/// Element Send Keys to the element of the id `id`.
fn types(client: *Client, id: []const u8, text: []const u8) ![]const u8 {
    return client.say(.POST, try client.format("/element/{s}/value", .{try client.find(try client.format("#{s}", .{id}))}), try client.format("{{\"text\":{f}}}", .{std.json.fmt(text, .{})}));
}

test "text goes behind what an editable part of the page has, and that is in view then" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/edit");
    for ([_][2][]const u8{ .{ "plain", "Hello, world!" }, .{ "rich", "Hello, world!" }, .{ "empty", "world!" }, .{ "low", "low world!" } }) |one| {
        errdefer std.debug.print("{s}\n", .{one[0]});
        try testing.expectEqualStrings("null", try types(&client, one[0], if (std.mem.eql(u8, one[0], "empty")) "world!" else " world!"));
        try client.expectRun(try client.format("[\"{s}\",\"{s}\"]", .{ one[1], one[0] }), try client.format("return [document.getElementById('{s}').textContent.replace(/\\u00a0/g, ' '), document.activeElement.id]", .{one[0]}));
    }
    try client.expectRun("true", "const r = low.getBoundingClientRect(); return scrollY > 0 && r.top >= 0 && r.top < innerHeight");
    // Where it has the focus already its caret stays (WebDriver 12.5.3, step 8).
    _ = try client.run("plain.focus(); getSelection().collapse(plain.firstChild, 0)");
    try testing.expectEqualStrings("null", try types(&client, "plain", "x"));
    try client.expectRun("\"xHello, world!\"", "return plain.textContent.replace(/\\u00a0/g, ' ')");
    // So it does where a script of the page has put it, by whatever method: the focus came with it.
    _ = try client.run("document.activeElement.blur(); getSelection().setBaseAndExtent(low.firstChild, 3, low.firstChild, 3)");
    try testing.expectEqualStrings("null", try types(&client, "low", "er"));
    try client.expectRun("\"lower world!\"", "return low.textContent.replace(/\\u00a0/g, ' ')");
}

test "text goes to the caret where that is in an editable part inside the element that a client names" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/inner");
    // (Behind all that the outer one has in Chrome 160 and Firefox 162: docs/deviations.md.)
    _ = try client.run("inner.focus(); getSelection().collapse(inner.firstChild, 2)");
    try testing.expectEqualStrings("null", try types(&client, "outer", "x"));
    try client.expectRun("[\"text caxption\",\"inner\"]", "return [outer.textContent, document.activeElement.id]");
    _ = try client.run("document.activeElement.blur()");
    try testing.expectEqualStrings("null", try types(&client, "outer", "!"));
    try client.expectRun("[\"text caxption!\",\"outer\"]", "return [outer.textContent, document.activeElement.id]");
}

test "a date is typed as it is written, and a file field that has its files has the focus" {
    var client: Client = undefined;
    // (As a person has it. The web tests ask for both: file_upload.py test_focused and test_not_focused.)
    try client.startWith(.threads, &pages, "{\"strictFileInteractability\":true}");
    defer client.stop();
    try client.go("/edit");
    // (Firefox 162 the same; Chrome 160 types month, day and year.)
    try testing.expectEqualStrings("null", try types(&client, "date", "2000-01-02"));
    try client.expectRun("[\"2000-01-02\",\"date\"]", "return [date.value, document.activeElement.id]");
    const path = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, "build.zig", client.arena.allocator());
    try testing.expectEqualStrings("null", try types(&client, "file", path));
    try client.expectRun("\"file\"", "return document.activeElement.id");
    // What a script gives back of them has their names.
    const files = try std.json.parseFromSliceLeaky(std.json.Value, client.arena.allocator(), try client.run("return file.files"), .{});
    try testing.expectEqual(@as(usize, 1), files.array.items.len);
    try testing.expectEqualStrings("build.zig", files.array.items[0].object.get("name").?.string);
}

test "a file field gets its files where nobody has been, unless the session asks for a person's way" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/edit");
    _ = try client.run("said = []; for (const t of ['focus', 'input', 'change']) file.addEventListener(t, e => said.push(e.type))");
    const path = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, "build.zig", client.arena.allocator());
    try testing.expectEqualStrings("null", try types(&client, "file", path));
    try client.expectRun("[[\"input\",\"change\"],true,1]", "return [said, document.activeElement == document.body, file.files.length]");
    // Each is as from a chooser, of the type of its name: a page takes no picture that says it is none. More of them are added to the others.
    const script = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, "tools/wpt_site/assets/site.js", client.arena.allocator());
    const style = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, "tools/wpt_site/assets/site.css", client.arena.allocator());
    try testing.expectEqualStrings("null", try types(&client, "file", try client.format("{s}\n{s}", .{ script, style })));
    try client.expectRun("[\"build.zig \",\"site.js text/javascript\",\"site.css text/css\"]", "return [...file.files].map(f => `${f.name} ${f.type}`)");
    try client.expectRun("true", "return file.files[1].text().then(t => t.length > 0 && t.length <= file.files[1].size)");
    // Where one of them is not there, none is taken.
    try testing.expectEqualStrings("invalid argument", try types(&client, "file", try client.format("{s}\n{s}.none", .{ script, style })));
    try client.expectRun("3", "return file.files.length");
}

test "a pen and a finger move by an offset from where they are, and nothing goes to a place outside of the page" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/point");
    const box = try client.find("#box");
    const out = try client.find("#out");
    const reference = "\"origin\":{{\"element-6066-11e4-a52e-4f735466cecf\":\"{s}\"}}";
    for ([_][]const u8{ "mouse", "pen", "touch" }) |kind| {
        errdefer std.debug.print("{s}\n", .{kind});
        const outside = "move target out of bounds";
        // A pointer starts at the corner of the page.
        try testing.expectEqualStrings(outside, try perform(&client, kind, "{\"type\":\"pointerMove\",\"x\":-50,\"y\":-50,\"origin\":\"pointer\"}"));
        try testing.expectEqualStrings(outside, try perform(&client, kind, try client.format("{{\"type\":\"pointerMove\",\"x\":-300,\"y\":-300," ++ reference ++ "}}", .{box})));
        try testing.expectEqualStrings(outside, try perform(&client, kind, try client.format("{{\"type\":\"pointerMove\",\"x\":0,\"y\":0," ++ reference ++ "}}", .{out})));
        try client.expect("null", .DELETE, "/actions", "");
        _ = try client.run("events.length = 0");
        try testing.expectEqualStrings("null", try perform(&client, kind, "{\"type\":\"pointerDown\",\"button\":0},{\"type\":\"pointerMove\",\"x\":30,\"y\":40,\"origin\":\"pointer\"},{\"type\":\"pointerUp\",\"button\":0}"));
        try client.expectRun("[\"pointermove\",30,40]", "return events.find(e => e[0] == 'pointermove')");
        try client.expect("null", .DELETE, "/actions", "");
    }
}

test "a move and a turn of the wheel that take time come in parts, and side by side" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/point");
    _ = try client.run("events.length = 0");
    try testing.expectEqualStrings("null", try perform(&client, "mouse", "{\"type\":\"pointerMove\",\"x\":0,\"y\":0},{\"type\":\"pointerMove\",\"x\":100,\"y\":200,\"duration\":200}"));
    try client.expectRun("[true,true,[\"mousemove\",100,200]]", "const m = events.filter(e => e[0] == 'mousemove'); return [m.length > 2, m.every((e, i) => i == 0 || (e[1] >= m[i - 1][1] && e[2] >= m[i - 1][2])), m.at(-1)]");
    // Wherever it goes to, it is there with the last one, and nothing is told of a move that is none.
    _ = try client.run("events.length = 0");
    try testing.expectEqualStrings("null", try perform(&client, "mouse", "{\"type\":\"pointerMove\",\"x\":100,\"y\":200,\"duration\":50}"));
    try client.expectRun("0", "return events.length");
    try client.expect("null", .POST, "/actions", "{\"actions\":[{\"type\":\"wheel\",\"id\":\"w\",\"actions\":[{\"type\":\"scroll\",\"x\":10,\"y\":10,\"deltaX\":0,\"deltaY\":150,\"duration\":200}]}," ++
        "{\"type\":\"pointer\",\"id\":\"mouse\",\"actions\":[{\"type\":\"pointerMove\",\"x\":20,\"y\":20,\"duration\":200}]}]}");
    try client.expectRun("true", "const k = events.map(e => e[0]).filter(t => t != 'pointermove'); return k.indexOf('mousemove') < k.lastIndexOf('wheel') && k.indexOf('wheel') < k.lastIndexOf('mousemove')");
}

test "two clicks of one command are a double click, and of two commands are not" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/point");
    const click = "{\"type\":\"pointerDown\",\"button\":0},{\"type\":\"pointerUp\",\"button\":0}";
    const there = "{\"type\":\"pointerMove\",\"x\":150,\"y\":150}," ++ click;
    const count = "return events.filter(e => e[0] == 'dblclick').length";
    for (0..2) |_| try testing.expectEqualStrings("null", try perform(&client, "mouse", there));
    try client.expectRun("0", count);
    try testing.expectEqualStrings("null", try perform(&client, "mouse", there ++ "," ++ click));
    try client.expectRun("1", count);
}

test "a click scrolls to what is not in view, and leaves the page where it is for what is" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/long");
    const part = try client.find("#part");
    try client.expect("null", .POST, try client.format("/element/{s}/click", .{part}), "{}");
    try client.expectRun("[0,1]", "return [scrollY, clicks]");
    const low = try client.find("#low");
    try client.expect("null", .POST, try client.format("/element/{s}/click", .{low}), "{}");
    try client.expectRun("[true,2]", "return [scrollY > 0, clicks]");
}

test "a link is found by its words, whatever space is around them, and a page without a body has no active element" {
    var client: Client = undefined;
    try client.start(.threads, &pages);
    defer client.stop();
    try client.go("/links");
    for ([_][2][]const u8{ .{ "link text", "a" }, .{ "other", "b" } }) |one| {
        const found = try client.say(.POST, "/element", try client.format("{{\"using\":\"link text\",\"value\":\"{s}\"}}", .{one[0]}));
        const value = try std.json.parseFromSliceLeaky(std.json.Value, client.arena.allocator(), found, .{});
        try client.expect(try client.format("\"{s}\"", .{one[1]}), .GET, try client.format("/element/{s}/property/id", .{value.object.values()[0].string}), "");
    }
    _ = try client.run("document.body.remove()");
    try client.expect("no such element", .GET, "/element/active", "");
}
