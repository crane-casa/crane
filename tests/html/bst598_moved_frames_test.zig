//! Lane bst598 (GitHub #1532): a frame that leaves its place has its document hear `pagehide` and `unload` in the middle of the call that moves, removes or
//! replaces it, and a handler may change the tree under that call. A release build ended there, with every page in it.
//!
//! - Guarded: 21 calls with 14 things that a handler does, held against Firefox 162, which runs the handlers there too (moved_frames_firefox_162.txt,
//!   asked once the page had loaded: document.open() does nothing in a script that the parser runs); and
//!   trees changed at random by script and by handlers in handlers, whose links have to be those of trees after each change. A Debug build asks the counts too,
//!   and whether handlers run where nothing is asked again after them.
//! - Guarded (GitHub #1604): 400 ways in which a handler gives another document, or a fragment, the tree that is being removed, while a second frame in it is
//!   still to hear of its leaving, and moves that one, whose own handler changes the trees again. What asks whether handlers will run looked for the frame
//!   among those of the document that the tree was in by then: a release build ended there too, or went round for ever in a tree above itself.
const std = @import("std");
const helpers = @import("edges_node_holders_helpers.zig");

const a = std.testing.allocator;
const library = @embedFile("moved_frames.js");
const of_firefox = @embedFile("moved_frames_firefox_162.txt");

/// Where Crane answers otherwise. (The way and the act; what Crane says.)
///
/// Range.insertNode() removes the node (step 9) before it pre-inserts it (step 12), as DOM has it: a place that a handler gave the node in between is one more
/// place that it is moved from. Firefox and Safari ask where it is before they insert it, and throw.
const otherwise = [_]struct { line: []const u8, says: []const u8 }{
    .{ .line = "range | places the frame elsewhere | ", .says = "range | places the frame elsewhere | ok | ran | main(from(b) to(before a ref last) other) + x + y" },
    .{ .line = "range | places it before the reference | ", .says = "range | places it before the reference | ok | ran | main(from(b) to(before a ref last) other) + x + y" },
};

fn table() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    const said = try page.evaluate("table()");
    defer a.free(said);
    var failed: usize = 0;
    var lines = std.mem.splitScalar(u8, said, '\n');
    var wanted = std.mem.splitScalar(u8, std.mem.trimEnd(u8, of_firefox, "\n"), '\n');
    while (lines.next()) |line| {
        var want = wanted.next() orelse return error.TestUnexpectedResult;
        for (otherwise) |one| if (std.mem.startsWith(u8, want, one.line)) {
            want = one.says;
        };
        if (std.mem.eql(u8, line, want)) continue;
        failed += 1;
        std.debug.print("{s}\n   not: {s}\n", .{ line, want });
    }
    try std.testing.expect(wanted.next() == null);
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "a frame is moved, removed and replaced, whatever a handler of it does to the tree in that moment" {
    try helpers.onFreshThread(table);
}

/// A frame that is still to hear of its leaving, in a tree that another frame's handler gave another place: `astray()` throws where the links are not those of
/// trees after it, and every handler ran.
fn astray() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    const said = try page.evaluate("astray()");
    defer a.free(said);
    var lines = std.mem.splitScalar(u8, said, '\n');
    var ways: usize = 0;
    var unheard: usize = 0;
    while (lines.next()) |line| {
        ways += 1;
        // The second frame's handler ran, and once.
        if (std.mem.indexOf(u8, line, " | ran | ") != null or std.mem.indexOf(u8, line, "Error | ") != null) continue;
        unheard += 1;
        std.debug.print("{s}\n", .{line});
    }
    try std.testing.expectEqual(@as(usize, 400), ways);
    try std.testing.expectEqual(@as(usize, 0), unheard);
}

test "a frame that is still to leave with a tree moves out of it, whatever document has the tree by then and whatever its handler does" {
    try helpers.onFreshThread(astray);
}

test "the smallest page of it: two frames, the first one's handler has another document adopt their tree and moves the second" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            const page = try helpers.Page.open();
            defer page.close();
            const said = try page.evaluate(
                \\(() => { document.body.innerHTML = '<div id=d><iframe id=a></iframe><iframe id=b></iframe></div>'; const tree = d, first = a, second = b, place = document.createElement('p'); let said = '-';
                \\  first.contentWindow.onpagehide = () => { document.implementation.createHTMLDocument('').adoptNode(tree); try { tree.append(second); said = 'moved'; } catch (e) { said = e.name; } };
                \\  second.contentWindow.onpagehide = () => place.append(second);
                \\  tree.remove(); return [said, tree.outerHTML, place.outerHTML].join(' '); })()
            );
            defer a.free(said);
            try std.testing.expectEqualStrings("HierarchyRequestError <div id=\"d\"><iframe id=\"a\"></iframe></div> <p><iframe id=\"b\"></iframe></p>", said);
        }
    }.run);
}

/// What has gone from a parent before a handler makes the rest of the call impossible stays gone, and the parent's observer hears of it.
fn told() !void {
    const page = try helpers.Page.open();
    defer page.close();
    const said = try page.evaluate(
        \\(() => {
        \\  const told = (call, act) => {
        \\    const s = {}; for (const n of ['from', 'to', 'ref', 'last', 'x']) s[n] = document.createElement('div'); for (const n of ['a', 'b']) s[n] = document.createElement('iframe');
        \\    s.from.append(s.a); s.to.append(s.ref, s.b, s.last); document.body.append(s.from, s.to);
        \\    for (const f of [s.a, s.b]) f.contentWindow.addEventListener('pagehide', () => act(s));
        \\    const o = new MutationObserver(() => {}); o.observe(s.to, { childList: true }); let said; try { call(s); said = 'ok'; } catch (e) { said = e.name; }
        \\    return said + o.takeRecords().map((r) => ' +' + r.addedNodes.length + ' -' + r.removedNodes.length).join(',') + ', ' + s.to.childNodes.length + ' left';
        \\  };
        \\  const into = (n) => (s) => { if (!s.done) { s.done = true; s[n].append(s.to); } };
        \\  return [told((s) => s.to.replaceChildren(s.x), into('x')), told((s) => s.to.replaceChildren(s.a), into('a')), told((s) => s.to.replaceChild(s.x, s.b), into('x')), told((s) => s.to.replaceChildren(s.x), () => {})].join('; ');
        \\})()
    );
    defer a.free(said);
    try std.testing.expectEqualStrings("HierarchyRequestError +0 -3, 0 left; HierarchyRequestError +0 -3, 0 left; HierarchyRequestError +0 -1, 2 left; ok +1 -3, 1 left", said);
}

test "an observer hears of the children that went before a handler made the rest impossible" {
    try helpers.onFreshThread(told);
}

fn wander() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(library);
    var heard: usize = 0;
    for (0..60) |round| {
        const seed = std.testing.random_seed +% @as(u32, @intCast(round)) *% 7919;
        errdefer std.debug.print("seed {d}\n", .{seed});
        const script = try std.fmt.allocPrint(a, "wander({d}, 60)", .{seed});
        defer a.free(script);
        const said = try page.evaluate(script);
        defer a.free(said);
        if (!std.mem.startsWith(u8, said, "whole")) {
            std.debug.print("{s}\n", .{said});
            return error.TestUnexpectedResult;
        }
        heard += @intFromBool(std.mem.indexOf(u8, said, ", heard") != null);
    }
    // The handlers have run in most of them. (In 40 or fewer with one launch seed of 700.)
    try std.testing.expect(heard > 20);
}

test "trees with frames in them stay trees, changed at random by script and by the frames' own handlers" {
    try helpers.onFreshThread(wander);
}
