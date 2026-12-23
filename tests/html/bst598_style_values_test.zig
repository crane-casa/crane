//! A style value with a function in it, written over and over (GitHub #918): what each
//! kind of value takes of the heap, that a value which is written over where it stands
//! is nobody else's, and what the layout hears of an element whose style is written
//! many times before it is asked for a box.
const std = @import("std");
const testing = std.testing;
const browser_mod = @import("browser");
const html = @import("html");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");
const Browser = browser_mod.Browser;

const Page = struct {
    browser: *Browser,

    fn open(allocator: std.mem.Allocator) !Page {
        const browser = try Browser.init(allocator, .{ .snapshot_path = "", .general_memory = .host });
        errdefer browser.deinit();
        try browser.navigate("about:blank", .window);
        const context = browser.current_context orelse return error.NoPage;
        try context.loadHTML(
            \\<!doctype html><style>#box { width: 100px; height: 20px }</style><body><div id=box></div><div id=other>text</div>
            \\<script>globalThis.box = document.querySelector('#box'); globalThis.other = document.querySelector('#other');
            \\globalThis.s = box.style; globalThis.t = other.style;</script>
        , .{ .base_url = "https://bst598.test/values/page.html" });
        return .{ .browser = browser };
    }

    fn close(self: Page) void {
        self.browser.deinit();
    }

    fn run(self: Page, source: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        try context.runScript(source);
    }

    fn expect(self: Page, source: []const u8, expected: []const u8) !void {
        const context = self.browser.current_context orelse return error.NoPage;
        const got = try context.evaluateScriptToString(source, testing.allocator);
        defer testing.allocator.free(got);
        errdefer std.debug.print("{s}\n", .{source});
        try testing.expectEqualStrings(expected, got);
    }
};

/// Two values of a property that a script writes in turn, and how many blocks of memory
/// a write may take. Of a kind with 0 the declaration's own value is written over.
const Kind = struct { []const u8, []const u8, []const u8, usize };

const kinds = [_]Kind{
    .{ "transform", "translate(10px, 2px)", "translate(11px, 2px)", 0 },
    .{ "transform", "translate3d(1px, 2px, 0) scale(1.5)", "translate3d(2px, 2px, 0) scale(1)", 0 },
    .{ "translate", "10px 2px", "11px", 0 },
    .{ "rotate", "10deg", "11deg", 0 },
    .{ "scale", "1.5", "2", 0 },
    // A value of another form is a new one.
    .{ "transform", "translate(10px, 2px)", "rotate(4deg)", 1 },
    .{ "transform", "translateX(10px)", "none", 1 },
    .{ "filter", "blur(4px)", "blur(5px) brightness(1.2)", 1 },
    .{ "boxShadow", "0 1px 2px rgba(0, 0, 0, 0.5)", "none", 1 },
    .{ "textShadow", "1px 1px 2px black", "2px 1px 2px black, 0 0 1px red", 1 },
    .{ "width", "calc(100% - 10px)", "calc(100% - 11px)", 2 },
    .{ "color", "var(--a)", "var(--b)", 1 },
    .{ "backgroundImage", "linear-gradient(red, blue)", "none", 3 },
    .{ "fontFamily", "Arial, sans-serif", "serif", 1 },
    .{ "animationDelay", "10ms", "11ms", 1 },
};

const Counting = struct {
    allocations: std.atomic.Value(usize) = .init(0),

    fn allocator(self: *Counting) std.mem.Allocator {
        return .{ .ptr = self, .vtable = &.{ .alloc = alloc, .resize = resize, .remap = remap, .free = free } };
    }

    fn alloc(context: *anyopaque, len: usize, alignment: std.mem.Alignment, address: usize) ?[*]u8 {
        const self: *Counting = @ptrCast(@alignCast(context));
        _ = self.allocations.fetchAdd(1, .acq_rel);
        return testing.allocator.rawAlloc(len, alignment, address);
    }

    fn resize(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) bool {
        return testing.allocator.rawResize(memory, alignment, len, address);
    }

    fn remap(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, len: usize, address: usize) ?[*]u8 {
        return testing.allocator.rawRemap(memory, alignment, len, address);
    }

    fn free(_: *anyopaque, memory: []u8, alignment: std.mem.Alignment, address: usize) void {
        testing.allocator.rawFree(memory, alignment, address);
    }
};

fn whatAWriteTakes() !void {
    var counting: Counting = .{};
    const page = try Page.open(counting.allocator());
    defer page.close();
    try page.run("globalThis.write = (name, a, b, n) => { for (let i = 0; i < n; i++) s[name] = i & 1 ? a : b; }; write('left', '1px', '2px', 40);");
    var over: usize = 0;
    for (kinds) |kind| {
        const name, const a, const b, const most = kind;
        var room: [256]u8 = undefined;
        const warm = try std.fmt.bufPrint(&room, "s.cssText = ''; write('{s}', '{s}', '{s}', 40);", .{ name, a, b });
        try page.run(warm);
        const before = counting.allocations.load(.acquire);
        try page.run(try std.fmt.bufPrint(&room, "write('{s}', '{s}', '{s}', 1000);", .{ name, a, b }));
        const taken = counting.allocations.load(.acquire) - before;
        if (taken > most * 1000 + 40) {
            std.debug.print("{s}: 1,000 writes of '{s}' and '{s}' take {d} blocks, not {d} each\n", .{ name, a, b, taken, most });
            over += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), over);
}

test "bst598 values: a write of a value with a function in it takes one block of memory or none" {
    try helpers.onFreshThread(whatAWriteTakes);
}

test "bst598 values: a value that somebody else has too is not the one that is written over" {
    const page = try Page.open(testing.allocator);
    defer page.close();
    for ([_]struct { []const u8, []const u8, []const u8, []const u8 }{
        .{ "transform", "translate(1px, 2px)", "translate(3px, 4px)", "matrix(1, 0, 0, 1, 1, 2) matrix(1, 0, 0, 1, 3, 4)" },
        .{ "translate", "1px 2px", "3px 4px", "1px 2px 3px 4px" },
        .{ "rotate", "1deg", "2deg", "1deg 2deg" },
        .{ "scale", "1.5", "2", "1.5 2" },
        .{ "filter", "blur(1px)", "blur(2px)", "blur(1px) blur(2px)" },
    }) |row| {
        const name, const a, const b, const both = row;
        // An element copied from it, one whose text was set from its, and one whose style is
        // resolved from the same declarations; a declared value that script holds.
        const source = try std.fmt.allocPrint(testing.allocator,
            \\s.cssText = ''; s.{0s} = '{1s}'; t.cssText = s.cssText;
            \\const copy = box.cloneNode(true); document.body.append(copy);
            \\const twin = document.createElement('div'); twin.style.{0s} = '{1s}'; document.body.append(twin);
            \\const was = getComputedStyle(box).{0s}, twins = getComputedStyle(twin).{0s};
            \\const kept = box.attributeStyleMap.get('{0s}'), text = String(kept);
            \\for (let i = 0; i < 3; i++) s.{0s} = '{2s}';
            \\const said = [copy.style.{0s} === '{1s}', t.{0s} === '{1s}', twin.style.{0s} === '{1s}', s.{0s} === '{2s}', String(kept) === text, was === twins, getComputedStyle(twin).{0s} === was, was + ' ' + getComputedStyle(box).{0s}];
            \\copy.remove(); twin.remove(); said.join(' ');
        , .{ name, a, b });
        defer testing.allocator.free(source);
        const block = try std.fmt.allocPrint(testing.allocator, "{{ {s} }}", .{source});
        defer testing.allocator.free(block);
        const want = try std.fmt.allocPrint(testing.allocator, "true true true true true true true {s}", .{both});
        defer testing.allocator.free(want);
        try page.expect(block, want);
    }
}

test "bst598 values: a value written over is the one that every reader has from there on" {
    const page = try Page.open(testing.allocator);
    defer page.close();
    try page.expect(
        \\const wrong = [], read = () => [s.transform, s.cssText, box.getAttribute('style'), getComputedStyle(box).transform].join(' | ');
        \\for (let i = 0; i < 40; i++) {
        \\  s.transform = 'translate(' + i + 'px, 2px)';
        \\  const text = 'translate(' + i + 'px, 2px)', want = [text, 'transform: ' + text + ';', 'transform: ' + text + ';', 'matrix(1, 0, 0, 1, ' + i + ', 2)'].join(' | ');
        \\  if (read() !== want) wrong.push(read() + ' for ' + want);
        \\}
        \\// The same again is no change, nor is what is no value.
        \\const o = new MutationObserver(() => {}); o.observe(box, { attributes: true });
        \\s.transform = 'translate(39px, 2px)'; wrong.push(o.takeRecords().length);
        \\s.transform = 'translate(39px, 2em'; wrong.push(o.takeRecords().length, s.transform);
        \\s.transform = 'translate(39px, 2px, 3px)'; wrong.push(o.takeRecords().length, s.transform);
        \\// An important one stays; one of another form takes its place.
        \\s.setProperty('transform', 'translate(1px, 2px)', 'important'); o.takeRecords();
        \\s.transform = 'translate(5px, 2px)'; wrong.push(o.takeRecords().length, s.cssText);
        \\s.transform = 'rotate(5deg) translate(1px, 2px)'; wrong.push(s.cssText);
        \\wrong.join(', ')
    , "0, 1, translate(39px, 2em), 0, translate(39px, 2em), 1, transform: translate(5px, 2px);, transform: rotate(5deg) translate(1px, 2px);");
}

test "bst598 values: an element whose style is written thousands of times is one change to the layout" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open(testing.allocator);
    defer page.close();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const layout = html.platform_state.of(realm) orelse return error.NoPlatform;
    try page.expect("String(box.offsetWidth)", "100");
    const whole = platform.adapter.layoutFullPasses(layout);
    const passes = platform.adapter.layoutPasses(layout);
    try page.expect("for (let i = 0; i < 3000; i++) s.width = (i % 90) + 'px'; String(box.offsetWidth)", "29");
    // Every other write after a read is told again, of one element and of two in turn.
    try page.expect("const seen = []; for (let i = 0; i < 5; i++) { s.width = 50 + i + 'px'; seen.push(box.offsetWidth); } seen.join()", "50,51,52,53,54");
    try page.expect("const of = []; for (let i = 0; i < 4; i++) { s.width = 60 + i + 'px'; t.width = 70 + i + 'px'; s.height = i + 'px'; of.push(box.offsetWidth, other.offsetWidth, box.offsetHeight); } of.join()", "60,70,0,61,71,1,62,72,2,63,73,3");
    // One that leaves the document and comes back, written in between and after.
    try page.expect("s.width = '80px'; box.remove(); s.width = '81px'; document.body.append(box); s.width = '82px'; String(box.offsetWidth)", "82");
    try page.expect("s.width = '83px'; const taken = document.createElement('div'); box.replaceWith(taken); taken.style.width = '84px'; const w = [taken.offsetWidth, box.offsetWidth]; taken.replaceWith(box); [...w, box.offsetWidth].join()", "84,0,83");
    try testing.expectEqual(whole, platform.adapter.layoutFullPasses(layout));
    try testing.expect(platform.adapter.layoutPasses(layout) > passes + 10);
}

test "bst598 values: what a page builds outside the document is nothing to its layout, and what it inserts is laid out as it is" {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try Page.open(testing.allocator);
    defer page.close();
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    const layout = html.platform_state.of(realm) orelse return error.NoPlatform;
    try page.expect("String(box.offsetWidth)", "100");
    const whole = platform.adapter.layoutFullPasses(layout);
    const passes = platform.adapter.layoutPasses(layout);
    try page.run(
        \\globalThis.below = () => box.getBoundingClientRect().top - document.body.getBoundingClientRect().top;
        \\globalThis.rows = document.createElement('section');
        \\for (let i = 0; i < 800; i++) {
        \\  const row = document.createElement('div'), text = document.createTextNode('row');
        \\  row.style.width = i + 'px'; row.style.height = '1px'; row.className = 'row'; row.title = 'row ' + i;
        \\  row.append(text); text.data = 'row ' + i; rows.append(row);
        \\}
    );
    try page.expect("String(box.offsetWidth)", "100");
    // An element of the document is one of it still when another moves outside.
    try page.expect("s.width = '99px'; rows.firstChild.style.width = '7px'; String(box.offsetWidth)", "99");
    try testing.expectEqual(passes + 1, platform.adapter.layoutPasses(layout));
    try page.expect("document.body.append(rows); [rows.firstChild.offsetWidth, rows.lastChild.offsetWidth, rows.offsetHeight].join()", "7,799,800");
    // Changed while it was out, and in the document again.
    try page.expect("rows.remove(); rows.firstChild.style.width = '8px'; rows.lastChild.remove(); document.body.prepend(rows); [rows.firstChild.offsetWidth, rows.offsetHeight, below()].join()", "8,799,799");
    try page.expect("rows.remove(); rows.firstChild.firstChild.data = 'x'; rows.firstChild.style.width = ''; String(below())", "0");
    try page.expect("other.append(rows.firstChild); String(other.firstElementChild.offsetWidth === other.offsetWidth)", "true");
    try testing.expectEqual(whole, platform.adapter.layoutFullPasses(layout));
}
