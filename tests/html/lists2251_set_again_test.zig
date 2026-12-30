//! What a list costs that a page makes anew with innerHTML at each step (GitHub #2251): what comes is gone over once, whatever else the page has.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const platform = @import("platform");
const helpers = @import("edges_node_holders_helpers.zig");

/// How often the nodes that a change brought are gone over a second time, for those with post-connection steps.
const changes = [_]struct { what: []const u8, change: []const u8, walks: u64 }{
    .{ .what = "rows with controls", .change = "list.innerHTML = rows;", .walks = 0 },
    .{ .what = "the next ones in their place, while script has these", .change = "for (const e of list.querySelectorAll('*')) e.nodeType; list.innerHTML = rows;", .walks = 0 },
    .{ .what = "one that script made", .change = "const li = document.createElement('li'); li.append(document.createElement('p')); list.append(li);", .walks = 0 },
    .{ .what = "a row that an option is in, which has such steps", .change = "list.innerHTML = '<li><select><option>a</select></li>';", .walks = 1 },
    .{ .what = "a script, whose own say so", .change = "const s = document.createElement('script'); s.textContent = 'globalThis.ran = 1'; list.append(s); if (!ran) throw new Error('it did not run');", .walks = 1 },
};

fn listsCome() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    // A style sheet with a picture: each child that comes has the pictures of the page looked for again.
    try page.run(
        \\const sheet = document.createElement('style'); sheet.textContent = '.toggle { background: url(data:image/gif;base64,R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7) }'; document.head.append(sheet);
        \\globalThis.list = document.body.appendChild(document.createElement('ul'));
        \\globalThis.rows = '<li><div class="view"><input class="toggle" type="checkbox"><label>Buy milk</label><button class="destroy"></button></div><input class="edit" value="Buy milk"></li>'.repeat(20);
        \\list.innerHTML = rows; list.offsetHeight;
    );
    try page.settle();
    for (changes) |row| {
        errdefer std.debug.print("{s}\n", .{row.what});
        var counts: dom.work_counts.Counts = .{};
        {
            const counting = dom.work_counts.overrideForTest(&counts);
            defer counting.restore();
            try page.run(row.change);
        }
        try testing.expectEqual(row.walks, counts.post_connection_walks);
    }
}

test "a list that comes to a page with pictures is not gone over again for post-connection steps that none of it has" {
    try helpers.onFreshThread(listsCome);
}

/// What a list of a hundred rows moves of its document's tree version when it comes to an element with nothing in it.
fn rowsMoveOnce() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.list = document.body.appendChild(document.createElement('ul'));
        \\globalThis.rows = '<li><b class="view">x</b></li>'.repeat(100);
        \\list.innerHTML = rows; list.textContent = '';
    );
    const document = page.browser.current_context.?.document_instance.?;
    const before = dom.refcount.treeVersion(document).?;
    try page.run("list.innerHTML = rows;");
    const moves = dom.refcount.treeVersion(document).? - before;
    errdefer std.debug.print("{d} moves\n", .{moves});
    // Each row comes, and the parser's own fragment says nothing of its going.
    try testing.expect(moves >= 100 and moves < 110);
    try page.run(
        \\const all = [...list.childNodes];
        \\if (all.length !== 100 || !all.every((row, i) => row.parentNode === list && row.isConnected && row.previousSibling === (all[i - 1] ?? null) && row.nextSibling === (all[i + 1] ?? null))) throw new Error('the rows are not in their places');
        \\if (list.innerHTML !== rows) throw new Error('they are others');
    );
}

test "the rows of a list go from the parser's fragment to the list, and are nowhere in between" {
    try helpers.onFreshThread(rowsMoveOnce);
}

/// What a page that has asked a few questions, too few for a list of what they asked for, has its changes looked at for.
fn noListNoLooks() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.rows = '<li><b class="view">x</b></li>'.repeat(100);
        \\document.body.innerHTML = '<p>x</p>'.repeat(2000) + '<ul id=list></ul>';
        \\globalThis.list = document.getElementById('list'); list.innerHTML = rows;
        \\if (list.querySelectorAll('.view').length !== 100) throw new Error('not found');
    );
    var counts: dom.work_counts.Counts = .{};
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run("list.innerHTML = rows; list.lastChild.remove(); list.append(document.createElement('li'));");
    }
    errdefer std.debug.print("{d} looks\n", .{counts.query_looks});
    try testing.expectEqual(0, counts.query_looks);
    // The question is answered as ever, and once it has paid for a list the changes are looked at, and the answers are of now.
    try page.run(
        \\for (let i = 0; i < 40; i++) { if (list.querySelectorAll('.view').length !== 99 + i) throw new Error('found ' + list.querySelectorAll('.view').length); list.insertAdjacentHTML('beforeend', '<li><b class="view">y</b></li><li></li>'); }
    );
    {
        const counting = dom.work_counts.overrideForTest(&counts);
        defer counting.restore();
        try page.run("list.lastChild.remove();");
    }
    try testing.expect(counts.query_looks > 0);
}

test "a change is looked at for the lists that queries made, and not where there is none" {
    try helpers.onFreshThread(noListNoLooks);
}

/// A name that a page asks for after each change of a row gets its list, whatever the changes: what the questions paid stands, though nobody looked at
/// the changes while there was no list.
fn paidStands() !void {
    if (comptime @import("builtin").mode != .debug) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<p>x</p>'.repeat(2000) + '<ul id=list></ul>'; globalThis.list = document.getElementById('list');
        \\globalThis.click = (name, n) => { for (let i = 0; i < n; i++) { list.innerHTML = '<li><b class="view">x</b></li>'.repeat(100 + i); if (document.querySelectorAll(name).length !== 100 + i) throw new Error(name); } };
    );
    const document = page.browser.current_context.?.document_instance.?;
    for ([_][]const u8{ "li", ".view" }) |name| {
        var buffer: [200]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&buffer, "click('{s}', 3); list.lastChild.remove();", .{name}));
        const before = dom.tree_ordered_map.queryStats(document).visited;
        try page.run(try std.fmt.bufPrint(&buffer, "for (let i = 0; i < 10; i++) {{ document.querySelectorAll('{s}'); list.lastChild.remove(); }}", .{name}));
        const visited = dom.tree_ordered_map.queryStats(document).visited - before;
        errdefer std.debug.print("{s}: {d} elements visited\n", .{ name, visited });
        // One walk may make the list; then each question reads it.
        try testing.expect(visited < 3 * 2300);
    }
}

test "what queries have paid for a list stands over changes" {
    try helpers.onFreshThread(paidStands);
}
