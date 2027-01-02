//! What a list costs that a page makes anew with innerHTML at each step (GitHub #2251): what comes is gone over once, whatever else the page has.
const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const platform = @import("platform");
const runtime = @import("runtime");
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

/// How many of a list's rows leave with what one question answers for all of them, where every third has a box that its markup checked.
fn checkedRowsLeaveWithTheRest() !void {
    if (comptime !std.mem.eql(u8, platform.name, "testing")) return error.SkipZigTest;
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.list = document.body.appendChild(document.createElement('ul'));
        \\globalThis.rows = Array.from({ length: 99 }, (_, i) => '<li><input type="checkbox"' + (i % 3 ? '' : ' checked') + '><label>' + i + '</label></li>').join('');
        \\list.innerHTML = rows;
    );
    const scope = runtime.BrowserScope.ofInstance(page.browser.current_context.?.document_instance.?);
    var nodes: usize = 0;
    var memory: usize = 0;
    for (0..4) |round| {
        var dropped: u64 = 0;
        {
            const counting = dom.mutation.dropped_children.overrideForTest(&dropped);
            defer counting.restore();
            try page.run("list.innerHTML = rows;");
        }
        try testing.expectEqual(@as(u64, 99), dropped);
        // And all that they had comes back when they are freed.
        try page.settle();
        if (round > 1) {
            try testing.expectEqual(nodes, dom.instance_bridge.entryCount(scope));
            try testing.expectEqual(memory, scope.dom_memory.live);
        }
        nodes = dom.instance_bridge.entryCount(scope);
        memory = scope.dom_memory.live;
    }
    try page.run("if (list.querySelectorAll(':checked').length !== 33 || list.querySelectorAll('input:not(:checked)').length !== 66) throw new Error('other boxes are checked');");
}

test "a row whose box is checked by its markup leaves a list as any other does" {
    try helpers.onFreshThread(checkedRowsLeaveWithTheRest);
}

/// What an input's `checked` attribute says of it while nothing else has, and what it does not say any more once something has.
const checks = [_]struct { what: []const u8, script: []const u8, says: []const u8 }{
    .{ .what = "the attribute comes and goes", .script = "const i = one('<input type=checkbox>'); const a = []; for (const on of [true, false, true]) { i.toggleAttribute('checked', on); a.push(says(i)); } a", .says = "on,off,on" },
    .{ .what = "and not once script has said so", .script = "const i = one('<input type=checkbox checked>'); i.checked = false; i.removeAttribute('checked'); i.setAttribute('checked', ''); says(i)", .says = "off" },
    .{ .what = "script says what it is already, and the attribute goes", .script = "const i = one('<input type=checkbox checked>'); i.checked = true; i.removeAttribute('checked'); says(i)", .says = "on" },
    .{ .what = "something else is written first", .script = "const i = one('<input type=checkbox checked>'); i.indeterminate = true; const a = says(i); i.removeAttribute('checked'); [a, says(i)]", .says = "on,off" },
    .{ .what = "a copy", .script = "const i = one('<input type=checkbox checked>'), c = document.body.appendChild(i.cloneNode()); i.removeAttribute('checked'); const a = [says(i), says(c)]; c.checked = false; const d = c.cloneNode(); [...a, d.checked, d.hasAttribute('checked')]", .says = "off,on,false,true" },
    .{ .what = "a reset", .script = "const f = one('<form><input type=checkbox checked><input type=checkbox></form>'), [a, b] = f.elements; f.reset(); const x = [says(a), says(b)]; a.checked = false; b.checked = true; const y = [says(a), says(b)]; f.reset(); [...x, ...y, says(a), says(b)]", .says = "on,off,off,on,on,off" },
    .{ .what = "a required box", .script = "const i = one('<input type=checkbox required checked>'); const a = [i.checkValidity()]; i.removeAttribute('checked'); [...a, i.checkValidity()]", .says = "true,false" },
    // (Two that come checked in one insertion: the steps of the first, in tree order, turn off the second.)
    .{ .what = "two of a group that come together, and a third", .script = "const g = one('<p><input type=radio name=g checked><input type=radio name=g checked><input type=radio name=g></p>'); const a = [...g.children].map(says); g.children[2].setAttribute('checked', ''); [...a, ...[...g.children].map(says)]", .says = "on,off,off,off,off,on" },
    .{ .what = "a group that script chose in", .script = "const g = one('<p><input type=radio name=g checked><input type=radio name=g></p>'), [a, b] = g.children; b.checked = true; a.removeAttribute('checked'); a.setAttribute('checked', ''); [says(a), says(b)]", .says = "on,off" },
    .{ .what = "a required group", .script = "const g = one('<p><input type=radio name=g required><input type=radio name=g checked></p>'), [a, b] = g.children; const x = a.checkValidity(); b.removeAttribute('checked'); [x, a.checkValidity()]", .says = "true,false" },
    .{ .what = "a box that becomes one of a group", .script = "const g = one('<p><input type=radio name=g checked><input type=checkbox name=g checked></p>'), [a, b] = g.children; const x = [says(a), says(b)]; b.type = 'radio'; [...x, says(a), says(b)]", .says = "on,on,off,on" },
    .{ .what = "a name that brings one into a group", .script = "const g = one('<p><input type=radio name=g checked><input type=radio name=h checked></p>'), [a, b] = g.children; b.name = 'g'; [says(a), says(b)]", .says = "off,on" },
    .{ .what = "a button that comes to a group", .script = "const g = one('<p><input type=radio name=g checked></p>'); g.insertAdjacentHTML('beforeend', '<input type=radio name=g checked>'); [...g.children].map(says)", .says = "off,on" },
    .{ .what = "a click, and one that is taken back", .script = "const i = one('<input type=checkbox checked>'); i.click(); const a = says(i); i.onclick = (e) => e.preventDefault(); i.click(); [a, says(i)]", .says = "off,off" },
    .{ .what = "a button's click that is taken back", .script = "const g = one('<p><input type=radio name=g checked><input type=radio name=g></p>'), [a, b] = g.children; b.onclick = (e) => e.preventDefault(); b.click(); [says(a), says(b)]", .says = "on,off" },
};

fn attributeSaysIt() !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(
        \\const sheet = document.createElement('style'); sheet.textContent = 'input { width: 10px } input:checked { width: 20px }'; document.head.append(sheet);
        \\globalThis.one = (markup) => { document.body.innerHTML = markup; const e = document.body.firstChild; for (const i of document.querySelectorAll('input')) getComputedStyle(i).width; return e; };
        \\// Of its member, of a selector and of its style alike.
        \\globalThis.says = (i) => { const all = [i.checked, i.matches(':checked'), getComputedStyle(i).width === '20px']; return all.every((x) => x === all[0]) ? (all[0] ? 'on' : 'off') : 'split ' + all; };
    );
    for (checks) |row| {
        errdefer std.debug.print("{s}\n", .{row.what});
        // (In a block: each has names of its own.)
        const source = try std.fmt.allocPrint(testing.allocator, "{{ {s} }}", .{row.script});
        defer testing.allocator.free(source);
        const found = try page.evaluate(source);
        defer testing.allocator.free(found);
        try testing.expectEqualStrings(row.says, found);
    }
}

test "an input is checked as its attribute says, until something else has said it" {
    try helpers.onFreshThread(attributeSaysIt);
}
