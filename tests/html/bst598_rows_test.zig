//! What a script that changes many rows of a list one by one, as a filter
//! does, makes the layout ask of the style engine when it next reads a
//! position (GitHub #847): each changed row's computed style once, whatever
//! the layout asks about it; nothing for the children of a row that holds text
//! alone; one style recalculation in the script's frame timing (Long Animation
//! Frames 3.2.3) for all of them. And the numbers by which two rows are known
//! to have one style (protocol 6.9 LayoutSource.styleNumber).
//!
//! Counted with the style engine's Debug counters (Rare.style_reads,
//! forced_recalculations) and the reports the testing platform's layout keeps
//! (layoutPendingReports). Every layout but the counted ones is compared with a
//! whole one of the same page, whose styles are read in full.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const runtime = @import("runtime");
const engine = @import("engine");
const platform = @import("platform");
const dom = @import("dom");
const html = @import("html");
const browser_mod = @import("browser");
const loop_settle = @import("loop_settle.zig");

const Browser = browser_mod.Browser;
const LayoutNode = platform.LayoutNode;
const layout_source = dom.layout_source;

const row_count = 200;

const page =
    \\<!doctype html>
    \\<style>body { font: 14px sans-serif; } .row { margin: 1px; } .marked::before { content: "> "; }</style>
    \\<body><div id=list></div><div id=after>after</div>
    \\<script>
    \\globalThis.list = document.getElementById('list');
    \\globalThis.after = document.getElementById('after');
    \\let markup = '';
    \\for (let i = 0; i < 200; i++) markup += '<div class=row>row ' + i + '</div>';
    \\list.innerHTML = markup;
    \\globalThis.rows = Array.from(list.children);
    \\globalThis.each = (change) => { rows.forEach((row, i) => { if (i % 2 === 0) change(row); }); };
    \\globalThis.done = false;
    \\</script>
;

/// The page, laid out by a first read.
fn open() !*Browser {
    const browser = try Browser.init(testing.allocator, .{});
    errdefer browser.deinit();
    try browser.current_context.?.loadHTML(page, .{ .base_url = "https://rows.test/" });
    try expectAnswer(browser, "String(after.offsetTop > 0)", "true");
    return browser;
}

fn expectAnswer(browser: *Browser, script: []const u8, want: []const u8) !void {
    const context = browser.current_context orelse return error.NoPage;
    const got = try context.evaluateScriptToString(script, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

/// The platform object `source` evaluates to; script keeps it alive.
fn instanceIn(browser: *Browser, source: []const u8) !*runtime.Instance {
    const held = try browser.evaluateScript(source);
    defer held.release();
    const realm = browser.getRealm() orelse return error.NoRealm;
    return engine.convertToPlatformObject(realm, held.borrow()) orelse error.NotAPlatformObject;
}

fn browserPlatformOf(browser: *Browser) !*platform.BrowserPlatform {
    const realm = browser.getRealm() orelse return error.NoRealm;
    return html.platform_state.of(realm) orelse error.NoBrowserPlatform;
}

fn rareOf(browser: *Browser) !*dom.style.engine.StyleEngine.Rare {
    const style_engine = dom.style.hooks.engineOf(try instanceIn(browser, "document")) orelse return error.NoStyleEngine;
    return style_engine.rare orelse error.NoRareState;
}

test "a row that a script hid, showed again, resized or took out of the flow has its computed style read once by the layout (GitHub #847)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    const bp = try browserPlatformOf(browser);
    const rare = try rareOf(browser);
    const full = platform.adapter.layoutFullPasses(bp);
    // The whole layout that checks an incremental one reads every style in the same pass.
    const verified = platform.adapter.setLayoutVerification(bp, false);
    // A row whose box is made anew beside others is asked once more, by the
    // pointer its element has, when its box asks which pseudo-elements it has:
    // the rows of a level are all read before the first box of it is made.
    for ([_]struct { []const u8, usize }{
        .{ "each((row) => { row.style.display = 'none'; }); 'set'", 1 },
        .{ "each((row) => { row.style.display = ''; }); 'set'", 1 },
        .{ "each((row) => { row.style.height = '30px'; }); 'set'", 1 },
        .{ "each((row) => { row.style.float = 'left'; }); 'set'", 2 },
        .{ "each((row) => { row.removeAttribute('style'); }); 'set'", 2 },
    }) |step| {
        const change, const each = step;
        try expectAnswer(browser, change, "set");
        const before = rare.style_reads;
        try expectAnswer(browser, "String(after.offsetTop > 0)", "true");
        const reads = rare.style_reads - before;
        // The rows, and the few that hold them.
        if (reads > each * row_count / 2 + 10) {
            std.debug.print("{s}\n{d} style reads for {d} changed rows\n", .{ change, reads, row_count / 2 });
            return error.TestUnexpectedResult;
        }
    }
    try testing.expectEqual(full, platform.adapter.layoutFullPasses(bp));
    _ = platform.adapter.setLayoutVerification(bp, verified);
    // What those passes left is what a whole layout makes.
    const before = platform.adapter.layoutVerifications(bp);
    try expectAnswer(browser, "rows[1].style.height = '5px'; String(after.offsetTop > 0)", "true");
    try testing.expect(platform.adapter.layoutVerifications(bp) > before);
}

test "rows that a style attribute hides, shows or sizes take the rule matches that a row of their kind recorded (GitHub #847)" {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    const rare = try rareOf(browser);
    // Each with a height of its own: a row's own declarations are never another's.
    for ([_][]const u8{
        "rows.forEach((row, i) => { row.style.height = (i % 7 + 10) + 'px'; }); 'set'",
        "rows.forEach((row, i) => { row.style.display = i % 2 ? 'block' : 'none'; }); 'set'",
        "rows.forEach((row, i) => { row.style.cssText = `height: ${i % 7 + 10}px; ${i % 3 ? '' : 'margin-top: 4px !important'}`; }); 'set'",
        // Other values as long as the last ones, twice: a declaration block written again in place.
        "rows.forEach((row, i) => { row.setAttribute('style', `height: ${i % 7 + 20}px`); }); 'set'",
        "rows.forEach((row, i) => { row.setAttribute('style', `height: ${i % 7 + 30}px`); }); 'set'",
    }) |change| {
        errdefer std.debug.print("{s}\n", .{change});
        try expectAnswer(browser, change, "set");
        const before = rare.shared_matches;
        try expectAnswer(browser, "String(after.offsetTop > 0)", "true");
        const shared = rare.shared_matches - before;
        // All but those a walk resolves before it looks for repeats.
        errdefer std.debug.print("{d} of {d} rows took a match\n", .{ shared, row_count });
        try testing.expect(shared >= row_count / 2);
        try expectAnswer(browser,
            \\rows.map((row, i) => {
            \\  const style = getComputedStyle(row), shown = row.style.display !== 'none', height = Math.trunc(parseFloat(row.style.height) / 10) * 10 + i % 7;
            \\  const want = [`${height}px`, row.style.marginTop ? '4px' : '1px'].join();
            \\  return [style.height, style.marginTop].join() === want && row.offsetHeight === (shown ? height : 0) ? '' : `row ${i}: ${style.height} ${style.marginTop} ${row.offsetHeight}`;
            \\}).filter(Boolean).slice(0, 3).join('; ')
        , "");
    }
}

/// Whether the layout was told, since it last laid out, that what the children
/// of the element `source` evaluates to inherit moved.
fn toldOfChildren(browser: *Browser, source: []const u8) !bool {
    const document = layout_source.nodeId(try instanceIn(browser, "document"));
    const element = layout_source.nodeId(try instanceIn(browser, source));
    for (platform.adapter.layoutPendingReports(try browserPlatformOf(browser), document)) |report| {
        if (report.reason == .inherited and report.node.id == element.id) return true;
    }
    return false;
}

test "an element that holds text alone is not reported for what its children inherit; one with an element in its flat tree, or with a generated box, is (GitHub #847)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\rows[0].textContent = 'text alone';
        \\rows[1].innerHTML = 'text and <b>an element</b>';
        \\const root = rows[2].attachShadow({ mode: 'open' });
        \\root.innerHTML = '<slot></slot>';
        \\rows[2].innerHTML = '<i>slotted</i>';
        \\globalThis.slot = root.firstChild;
        \\rows[3].className = 'row marked';
        \\rows[4].innerHTML = '<!--a comment-->and text';
        \\rows[5].replaceChildren();
        \\String(after.offsetTop > 0)
    , "true");
    for ([_]struct { []const u8, bool }{
        .{ "rows[0]", false },
        .{ "rows[1]", true },
        .{ "rows[2]", true },
        .{ "slot", true },
        .{ "rows[3]", true },
        .{ "rows[4]", false },
        .{ "rows[5]", false },
    }, 0..) |case, i| {
        const element, const told = case;
        errdefer std.debug.print("{s}\n", .{element});
        var script: [160]u8 = undefined;
        var size: [8]u8 = undefined;
        // An inherited value it had not, resolved by a read of script's own.
        const own = try std.fmt.bufPrint(&size, "{d}px", .{20 + i});
        try expectAnswer(browser, try std.fmt.bufPrint(&script, "{s}.style.fontSize = '{s}'; getComputedStyle({s}).fontSize", .{ element, own, element }), own);
        try testing.expectEqual(told, try toldOfChildren(browser, element));
        // Laid out, and compared with a whole layout.
        try expectAnswer(browser, try std.fmt.bufPrint(&script, "{s}.style.display = 'none'; getComputedStyle({s}).display", .{ element, element }), "none");
        try expectAnswer(browser, "String(after.offsetTop > 0)", "true");
        try expectAnswer(browser, try std.fmt.bufPrint(&script, "{s}.style.display = ''; String(after.offsetTop > 0)", .{element}), "true");
    }
}

test "the styles that one layout resolves for a script are one style recalculation of it, and their time is the script's (GitHub #847)" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const browser = try open();
    defer browser.deinit();
    try loop_settle.settle(browser);
    const rare = try rareOf(browser);
    const verified = platform.adapter.setLayoutVerification(try browserPlatformOf(browser), false);
    defer _ = platform.adapter.setLayoutVerification(browserPlatformOf(browser) catch unreachable, verified);
    const document = try instanceIn(browser, "document");
    const frames = dom.frame_timing.completedFrames(document).len;
    const before = rare.forced_recalculations;
    _ = try browser.evaluateScript(
        \\setTimeout(function filter() {
        \\  each((row) => { row.style.display = 'none'; });
        \\  void after.offsetTop;
        \\  each((row) => { row.style.display = ''; });
        \\  void after.offsetTop;
        \\  // A read of its own, which waits for nothing else.
        \\  rows[1].style.color = 'red';
        \\  void getComputedStyle(rows[1]).color;
        \\  // wall-clock: lower bound: a frame is reported when it took 50 ms (Long Animation Frames 3.2.1), so this one takes them
        \\  for (const start = performance.now(); performance.now() - start < 60;) {}
        \\  done = true;
        \\}, 0);
    );
    while (true) {
        const held = try browser.evaluateScript("done");
        defer held.release();
        if (engine.toBoolean(browser.getRealm() orelse return error.NoRealm, held.borrow())) break;
        try loop_settle.settle(browser);
    }
    try testing.expectEqual(@as(usize, 3), rare.forced_recalculations - before);
    for (dom.frame_timing.completedFrames(document)[frames..]) |frame| for (frame.scripts) |script| {
        if (!std.mem.eql(u8, script.attribution.source_function_name, "filter")) continue;
        try testing.expect(script.forced_style_duration_ms > 0);
        return;
    };
    return error.NoFilterScript;
}

/// A layout source of the test's own over the page's document, its passes
/// begun and ended by the test.
const Source = struct {
    source: layout_source.Source,

    fn number(self: *Source, node: LayoutNode) !u32 {
        const reads = self.source.layoutSource();
        const ask = reads.styleNumber orelse return error.NoNumbers;
        return ask(reads.context, node);
    }

    fn begin(self: *Source, document: LayoutNode) void {
        const reads = self.source.layoutSource();
        reads.beginPass.?(reads.context, document);
    }

    fn end(self: *Source, document: LayoutNode) void {
        const reads = self.source.layoutSource();
        reads.endPass.?(reads.context, document);
    }
};

test "the elements that match the same declarations have one style number in a pass; any value a box reads, HTML's state among them, makes another; outside a pass there is none (GitHub #847)" {
    const browser = try open();
    defer browser.deinit();
    try expectAnswer(browser,
        \\rows[10].style.height = '9px';
        \\rows[11].style.height = '9px';
        \\rows[12].replaceChildren();
        \\rows[12].contentEditable = 'true';
        \\rows[13].className = 'row marked';
        \\globalThis.apart = document.createElement('div');
        \\'ok'
    , "ok");
    const document_instance = try instanceIn(browser, "document");
    const document = layout_source.nodeId(document_instance);
    var source: Source = .{ .source = .init(testing.allocator, document_instance.ctx.browserScope() orelse return error.NoScope) };
    defer source.source.deinit();
    var rows: [row_count]LayoutNode = undefined;
    for (&rows, 0..) |*row, i| {
        var name: [16]u8 = undefined;
        row.* = layout_source.nodeId(try instanceIn(browser, try std.fmt.bufPrint(&name, "rows[{d}]", .{i})));
    }
    const text = layout_source.nodeId(try instanceIn(browser, "rows[0].firstChild"));
    const apart = layout_source.nodeId(try instanceIn(browser, "apart"));
    const list = layout_source.nodeId(try instanceIn(browser, "list"));
    // A pass before the ones below, so that the styles are shared: the first
    // element of a kind makes what the others take.
    for (0..3) |pass| {
        errdefer std.debug.print("pass {d}\n", .{pass});
        try testing.expectEqual(@as(u32, 0), try source.number(rows[0]));
        source.begin(document);
        defer source.end(document);
        // The first is 1, and each new one is one more.
        try testing.expectEqual(@as(u32, 1), try source.number(list));
        try testing.expectEqual(@as(u32, 1), try source.number(list));
        var seen: u32 = 1;
        var of: [row_count]u32 = undefined;
        for (rows, &of) |row, *number| {
            number.* = try source.number(row);
            try testing.expect(number.* >= 1 and number.* <= seen + 1);
            seen = @max(seen, number.*);
        }
        // Few for 200 rows, and the same for the most of them.
        errdefer std.debug.print("{any}\n", .{of});
        try testing.expect(seen <= 8);
        for (of[20..]) |number| try testing.expectEqual(of[row_count - 1], number);
        try testing.expect(of[11] != of[row_count - 1]);
        // An editing host with nothing in it keeps a line: a box's state that
        // its computed style does not say.
        try testing.expect(of[12] != of[row_count - 1]);
        // What a pseudo-element, a Text node and an element out of the document
        // have is none.
        var children: [4]LayoutNode = undefined;
        const reads = source.source.layoutSource();
        const count = reads.children(reads.context, rows[13], &children, children.len);
        try testing.expectEqual(@as(u32, 2), count);
        try testing.expectEqual(platform.LayoutNodeKind.before, reads.kind(reads.context, children[0]));
        for ([_]LayoutNode{ children[0], text, apart, document, .none }) |node| try testing.expectEqual(@as(u32, 0), try source.number(node));
        // The values are the ones the style read answers.
        for (rows, of) |row, number| {
            var own: platform.LayoutStyle = .{};
            var same: platform.LayoutStyle = .{};
            try testing.expect(reads.style(reads.context, row, &own));
            const first = std.mem.indexOfScalar(u32, &of, number).?;
            try testing.expect(reads.style(reads.context, rows[first], &same));
            try testing.expect(std.meta.eql(own.height, same.height) and own.line_if_empty == same.line_if_empty and own.font_size == same.font_size);
        }
    }
}
