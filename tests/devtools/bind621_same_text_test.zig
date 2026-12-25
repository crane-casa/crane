//! GitHub #1129: the style elements of a document that have the same text have one set of rules, and DevTools says of each rule which sheet it is
//! in. So a page that a client drives shares them like any other, until the client asks for the sheets or for the rules of an element: from there
//! each has its own (dom/style/text_sheets.zig), with an id, ranges and edits that are nobody else's.

const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const dom = @import("dom");
const interfaces = @import("interfaces");
const Harness = @import("cdpd1_harness.zig").Harness;

const component = "<div><template shadowrootmode=open><style>.a { z-index: 1; position: relative }%0A@media all { .a { top: 3px } }</style><b class=a>x</b></template></div>";
const page = "data:text/html,<!doctype html><style>p { top: 0; left: 0; right: 0 }</style>" ++ component ++ component ++ component;

/// How many indexes the document's styles are matched by.
fn indexes(h: *Harness) !usize {
    const Look = struct {
        tab: u64,
        seen: [16]*const anyopaque = undefined,
        count: usize = 0,

        fn run(context: ?*anyopaque, b: *browser_mod.Browser) void {
            const self: *@This() = @ptrCast(@alignCast(context.?));
            const document = interfaces.Window.get_document(b.traversableWindow(self.tab) orelse return) catch return;
            const its = dom.style.engine.engineOf(document) orelse return;
            const active = &(its.active orelse return);
            for (active.sheets.items) |*sheet| self.note(sheet.contents);
            if (active.scopes.held) |held| for (held.map.values()) |*scope| for (scope.sheets.items) |*sheet| self.note(sheet.contents);
        }

        fn note(self: *@This(), contents: *const anyopaque) void {
            if (std.mem.indexOfScalar(*const anyopaque, self.seen[0..self.count], contents) != null or self.count == self.seen.len) return;
            self.seen[self.count] = contents;
            self.count += 1;
        }
    };
    var look: Look = .{ .tab = h.tab };
    try h.host.call(&look, Look.run);
    return look.count;
}

/// What `expression` is in the page, as JSON has it.
fn valueOf(h: *Harness, expression: []const u8) !std.json.Value {
    const answer = try h.call("Runtime.evaluate", try std.fmt.allocPrint(h.arena(), "{{\"expression\":{f},\"returnByValue\":true}}", .{std.json.fmt(expression, .{})}));
    return answer.object.get("result").?.object.get("value") orelse error.NoValue;
}

const Node = struct { id: i64, backend: i64 };

/// The node that `expression` is.
fn nodeOf(h: *Harness, expression: []const u8) !Node {
    const found = try h.call("Runtime.evaluate", try std.fmt.allocPrint(h.arena(), "{{\"expression\":{f}}}", .{std.json.fmt(expression, .{})}));
    const params = try std.fmt.allocPrint(h.arena(), "{{\"objectId\":{f}}}", .{std.json.fmt(found.object.get("result").?.object.get("objectId").?.string, .{})});
    const id = (try h.call("DOM.requestNode", params)).object.get("nodeId").?.integer;
    return .{ .id = id, .backend = (try h.call("DOM.describeNode", params)).object.get("node").?.object.get("backendNodeId").?.integer };
}

/// The sheets that the client was told of from message `from` on, by the backend node ids of their elements.
fn sheetsAdded(h: *Harness, from: usize) !std.AutoArrayHashMapUnmanaged(i64, []const u8) {
    h.drain();
    var added: std.AutoArrayHashMapUnmanaged(i64, []const u8) = .empty;
    for (h.seen.items[from..]) |message| {
        const method = message.value.object.get("method") orelse continue;
        if (!std.mem.eql(u8, method.string, "CSS.styleSheetAdded")) continue;
        const header = message.value.object.get("params").?.object.get("header").?.object;
        try testing.expectEqual(false, header.get("isMutable").?.bool);
        try added.put(h.arena(), header.get("ownerNode").?.integer, header.get("styleSheetId").?.string);
    }
    for (added.values(), 0..) |id, i| for (added.values()[i + 1 ..]) |other| try testing.expect(!std.mem.eql(u8, id, other));
    return added;
}

/// The rules of `sheet` that match the element of component `index`, each with its place in the sheet's text: the plain one's declarations.
fn expectRulesOf(h: *Harness, index: usize, sheet: []const u8) !std.json.Value {
    const element = try nodeOf(h, try std.fmt.allocPrint(h.arena(), "document.querySelectorAll('div')[{d}].shadowRoot.lastElementChild", .{index}));
    const answer = try h.call("CSS.getMatchedStylesForNode", try std.fmt.allocPrint(h.arena(), "{{\"nodeId\":{d}}}", .{element.id}));
    var plain: ?std.json.Value = null;
    var found: usize = 0;
    for (answer.object.get("matchedCSSRules").?.array.items) |match| {
        const rule = match.object.get("rule").?.object;
        if (!std.mem.eql(u8, rule.get("origin").?.string, "regular")) continue;
        found += 1;
        try testing.expectEqualStrings(sheet, rule.get("styleSheetId").?.string);
        const style = rule.get("style").?.object;
        try testing.expectEqualStrings(sheet, style.get("styleSheetId").?.string);
        const range = style.get("range") orelse return error.NoRange;
        const media = rule.get("media").?.array.items;
        try testing.expectEqual(@as(i64, @intCast(media.len)), range.object.get("startLine").?.integer);
        if (media.len == 0) plain = range else try testing.expectEqualStrings(sheet, media[0].object.get("styleSheetId").?.string);
    }
    try testing.expectEqual(2, found);
    return plain orelse error.NoPlainRule;
}

test "the components of a page that a client drives have one set of rules until it asks for their sheets, each of which is one of its own" {
    var h: Harness = undefined;
    try h.init(testing.allocator);
    defer h.deinit();
    try h.load(page);
    _ = try h.call("DOM.enable", "{}");
    _ = try h.call("DOM.getDocument", "{\"depth\":-1,\"pierce\":true}");
    const styles = "[...document.querySelectorAll('div')].map((host) => getComputedStyle(host.shadowRoot.lastElementChild).zIndex).join()";
    try testing.expectEqualStrings("1,1,1", (try valueOf(&h, styles)).string);
    try testing.expectEqual(2, try indexes(&h));

    const from = h.seen.items.len;
    _ = try h.call("CSS.enable", "{}");
    const added = try sheetsAdded(&h, from);
    try testing.expectEqual(4, added.count());
    var ids: [3][]const u8 = undefined;
    var ranges: [3]std.json.Value = undefined;
    for (&ids, &ranges, 0..) |*id, *range, i| {
        const style = try nodeOf(&h, try std.fmt.allocPrint(h.arena(), "document.querySelectorAll('div')[{d}].shadowRoot.firstElementChild", .{i}));
        id.* = added.get(style.backend) orelse return error.NoSheetOfTheElement;
        range.* = try expectRulesOf(&h, i, id.*);
        const text = try h.call("CSS.getStyleSheetText", try std.fmt.allocPrint(h.arena(), "{{\"styleSheetId\":\"{s}\"}}", .{id.*}));
        try testing.expectEqualStrings(".a { z-index: 1; position: relative }\n@media all { .a { top: 3px } }", text.object.get("text").?.string);
    }
    try testing.expectEqual(4, try indexes(&h));

    // An edit is that one sheet's.
    _ = try h.call("CSS.setStyleTexts", try std.fmt.allocPrint(h.arena(), "{{\"edits\":[{{\"styleSheetId\":\"{s}\",\"range\":{f},\"text\":\" z-index: 5; position: relative \"}}]}}", .{ ids[1], std.json.fmt(ranges[1], .{}) }));
    try testing.expectEqualStrings("1,5,1", (try valueOf(&h, styles)).string);

    // Two that come later are told of as two, and what was looked at before is as it was.
    const later = h.seen.items.len;
    try testing.expectEqualStrings("1,5,1,1,1", (try valueOf(&h, "for (let i = 0; i < 2; i++) { const host = document.createElement('div'); host.attachShadow({ mode: 'open' }).innerHTML = document.querySelector('div').shadowRoot.innerHTML; document.body.append(host); } " ++ styles)).string);
    try h.settle();
    _ = try h.waitEvent("CSS.styleSheetAdded", try h.waitEvent("CSS.styleSheetAdded", later) + 1);
    const two = try sheetsAdded(&h, later);
    try testing.expectEqual(2, two.count());
    for (0..2) |i| {
        const style = try nodeOf(&h, try std.fmt.allocPrint(h.arena(), "document.querySelectorAll('div')[{d}].shadowRoot.firstElementChild", .{3 + i}));
        _ = try expectRulesOf(&h, 3 + i, two.get(style.backend) orelse return error.NoSheetOfTheElement);
    }
    _ = try expectRulesOf(&h, 0, ids[0]);
    for (h.seen.items[from..]) |message| {
        const method = message.value.object.get("method") orelse continue;
        if (std.mem.eql(u8, method.string, "CSS.styleSheetChanged")) try testing.expectEqualStrings(ids[1], message.value.object.get("params").?.object.get("styleSheetId").?.string);
        try testing.expect(!std.mem.eql(u8, method.string, "CSS.styleSheetRemoved"));
    }
}
