//! ins653 (GitHub #1075): what a text of more than eight bytes costs. Its bytes took a block of the heap for each node, a page that
//! makes and drops texts filled and emptied one for each, and a template's texts were copied for each use of it.
//!
//! - The texts that script makes of one String have its bytes together, and so have a text and its copies: one block, which goes with
//!   the last that has it (dom.character_data SharedBytes).
//! - Nobody can tell. A change to one is that one's own, whatever the others are at; V8 may move the String, flatten it or let it go.
//! - The block is in its Browser's figure once. Two Browsers have nothing of each other's, each on its thread.
//! - A document's texts and comments are made as its first was (dom.prepared_elements), and dead ones go in a loop as alike elements do
//!   (dom.plain_teardown freeAlike).
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const builtin = @import("builtin");
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const give_up = @import("give_up");

const Data = dom.character_data.Data;

/// What script dropped is found dead, and what the queue has is freed.
fn settle(page: h.Page) !void {
    try page.run("TestUtils.gc(); TestUtils.gc();");
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (h.engine.deferredTeardownOf(page.browser.getAgent().?).?.isEmpty()) return;
        try deadline.check("the queue of dead trees to empty");
    }
}

/// Where the bytes of the text that `source` is are.
fn placeOf(page: h.Page, source: []const u8) !usize {
    return @intFromPtr(Data.ofLeaf(try page.node(source)).getData().ptr);
}

/// How many places the bytes of the `count` texts of the array `list` are in.
fn placesOf(page: h.Page, comptime list: []const u8, count: usize) !usize {
    var places: std.AutoHashMapUnmanaged(usize, void) = .empty;
    defer places.deinit(testing.allocator);
    for (0..count) |i| {
        var name: [64]u8 = undefined;
        try places.put(testing.allocator, try placeOf(page, try std.fmt.bufPrint(&name, list ++ "[{d}]", .{i})), {});
    }
    return places.count();
}

fn oneBlockForAll() !void {
    const page = try h.Page.open();
    defer page.close();
    // The first two are made before the String has its place in the table, and a collection empties that.
    try page.run("globalThis.made = []; for (let i = 0; i < 40; i++) made.push(document.createTextNode('a text of some length'));");
    try testing.expect(try placesOf(page, "made", 40) <= 6);
    try page.run("globalThis.notes = []; for (let i = 0; i < 40; i++) notes.push(document.createComment('a note of some length'));");
    try testing.expect(try placesOf(page, "notes", 40) <= 6);
    // The ways a page gives a text its data.
    try page.run(
        \\globalThis.given = [];
        \\for (let i = 0; i < 40; i++) { const p = document.createElement('p'), way = i % 4;
        \\  if (way === 0) p.textContent = 'text for a paragraph'; else if (way === 1) p.append('text for a paragraph');
        \\  else { p.append('x'); if (way === 2) p.firstChild.data = 'text for a paragraph'; else p.firstChild.nodeValue = 'text for a paragraph'; }
        \\  given.push(p.firstChild); }
    );
    try testing.expect(try placesOf(page, "given", 40) <= 6);
    // The copies of a text that the parser made.
    try page.run(
        \\globalThis.pattern = document.createElement('template'); pattern.innerHTML = '<li>Add this one to the cart<!-- the place of a count --></li>';
        \\globalThis.copies = [pattern.content.firstChild.firstChild], globalThis.marks = [pattern.content.firstChild.lastChild];
        \\for (let i = 0; i < 20; i++) {
        \\  const li = (i % 2 ? document.importNode(pattern.content, true) : pattern.content.cloneNode(true)).firstChild; copies.push(li.firstChild); marks.push(li.lastChild); }
    );
    try testing.expectEqual(@as(usize, 1), try placesOf(page, "copies", 21));
    try testing.expectEqual(@as(usize, 1), try placesOf(page, "marks", 21));
}

test "the texts made of one String, and a text and its copies, have their bytes together" {
    try h.onFreshThread(oneBlockForAll);
}

fn expectNone(page: h.Page, source: []const u8) !void {
    const said = try page.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
    defer testing.allocator.free(said);
    try testing.expectEqualStrings("none", said);
}

const long: [300]u8 = @splat('x');

/// Each way to change a text, done to one of five that have their bytes together: `is` is what that one says after it.
const changes = [_]struct { do: []const u8, is: []const u8 }{
    .{ .do = "t.data = 'other'", .is = "other" },
    .{ .do = "t.data = 'other text of some length'", .is = "other text of some length" },
    .{ .do = "t.data = own", .is = "an own text of length" },
    .{ .do = "t.nodeValue = ''", .is = "" },
    .{ .do = "t.textContent = 'x'.repeat(300)", .is = &long },
    .{ .do = "t.appendData('!')", .is = "an own text of length!" },
    .{ .do = "t.insertData(3, 'A')", .is = "an Aown text of length" },
    .{ .do = "t.deleteData(3, 4)", .is = "an text of length" },
    .{ .do = "t.deleteData(5, 100)", .is = "an ow" },
    .{ .do = "t.replaceData(0, 2, 'my')", .is = "my own text of length" },
    .{ .do = "const p = document.createElement('p'); p.append(t); const u = t.splitText(6); if (u.data !== ' text of length') wrong.push('split: ' + u.data)", .is = "an own" },
    .{ .do = "const p = document.createElement('p'); p.append(t, ' and more'); p.normalize()", .is = "an own text of length and more" },
    .{ .do = "const p = document.createElement('p'); p.append(t); p.innerHTML = ''; for (let i = 0; i < 3; i++) t.cloneNode()", .is = "an own text of length" },
    .{ .do = "document.implementation.createHTMLDocument('').adoptNode(t)", .is = "an own text of length" },
};

fn eachItsOwn() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\globalThis.wrong = []; globalThis.own = 'an own text of length';
        \\globalThis.five = () => { for (let i = 0; i < 4; i++) document.createTextNode(own);
        \\  const a = document.createTextNode(own), b = document.createTextNode(own), c = b.cloneNode(), d = document.importNode(c), e = document.createElement('p');
        \\  e.textContent = own; return [a, b, c, d, e.firstChild]; };
        \\globalThis.trial = (at, change, is) => { const all = five(); change(all[at]);
        \\  all.forEach((t, i) => { const want = i === at ? is : own; if (t.data !== want || t.length !== want.length) wrong.push(change + ' of ' + at + ': ' + i + ' is ' + t.data); });
        \\  TestUtils.gc(); const kept = all.filter((t, i) => i !== at); all.length = 0; TestUtils.gc();
        \\  if (kept.some((t) => t.data !== own)) wrong.push(change + ' of ' + at + ', later: ' + kept.map((t) => t.data)); };
    );
    for (changes) |change| {
        const script = try std.fmt.allocPrint(testing.allocator, "for (let at = 0; at < 5; at++) trial(at, (t) => {{ {s}; }}, '{s}');", .{ change.do, change.is });
        defer testing.allocator.free(script);
        try page.run(script);
    }
    try expectNone(page, "wrong.length ? wrong.slice(0, 3).join('\\n') : 'none'");
    // What a String is to V8 is not what a text has: the String is made of pieces, moved, made one of the names V8 keeps, and let go.
    try page.run(
        \\globalThis.kept = [];
        \\for (let i = 0; i < 60; i++) { let s = 'a string ' + (i % 6) + ' of some pieces'; for (let j = 0; j < 4; j++) kept.push([document.createTextNode(s), i % 6]);
        \\  if (i % 3 === 0) ({})[s]; if (i % 5 === 0) JSON.parse('{"' + s + '": 1}'); if (i % 4 === 0) s.charCodeAt(3); if (i % 20 === 0) TestUtils.gc(); s = null; }
        \\TestUtils.gc(); for (let i = 0; i < 300; i++) document.createTextNode('another string ' + i + ' of pieces'); TestUtils.gc();
    );
    try expectNone(page, "(() => { for (const [t, i] of kept) if (t.data !== 'a string ' + i + ' of some pieces') return t.data; return 'none'; })()");
    // Letters of two and three bytes, and an own text longer than the table has room for.
    try page.run(
        \\globalThis.odd = ['\u00e9t\u00e9 comme hiver', '\u65e5\u672c\u8a9e\u306e\u6587\u7ae0', '\ud83d\ude00 and \ud83d\ude01', 'half \ud83d of a pair', '   \n          ', 'long '.repeat(90)];
        \\globalThis.all = odd.map((s) => { const list = []; for (let i = 0; i < 6; i++) { list.push(document.createTextNode(s)); list.push(list[0].cloneNode()); } return list; });
    );
    try expectNone(page, "(() => { for (let i = 0; i < odd.length; i++) for (const t of all[i]) if (t.data !== odd[i] || t.length !== odd[i].length || t.substringData(2, 3) !== odd[i].substr(2, 3)) return i + ': ' + t.data; return 'none'; })()");
}

test "a change to a text is its own, whoever else has its bytes, and no String's life is a text's" {
    try h.onFreshThread(eachItsOwn);
}

fn countedOnce() !void {
    const page = try h.Page.open();
    defer page.close();
    // The first round makes what stays: the table of Strings and what the texts of a document are made from.
    const round =
        \\(() => { const p = document.createElement('p'); p.append(document.createTextNode('a text of some length'));
        \\  for (let i = 0; i < 200; i++) { const t = document.createTextNode('a text of some length'), c = p.firstChild.cloneNode(); if (i % 3 === 0) t.data = 'another text of some length'; if (i % 5 === 0) c.appendData(' more'); if (i % 7 === 0) p.cloneNode(true).firstChild.nodeType; } })();
    ;
    try page.run(round);
    try settle(page);
    try page.run(round);
    try settle(page);
    const scope = runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    const nodes = dom.instance_bridge.entryCount(scope);
    const held = scope.dom_memory.held();
    for (0..4) |_| try page.run(round);
    try settle(page);
    try testing.expectEqual(nodes, dom.instance_bridge.entryCount(scope));
    // The table's texts let go of theirs with the collection that empties it.
    const now = scope.dom_memory.held();
    errdefer std.debug.print("held {d} before four rounds and {d} after\n", .{ held, now });
    try testing.expectEqual(held, now);
}

test "the bytes that texts have together are counted once, and gone with the last of them" {
    try h.onFreshThread(countedOnce);
}

fn madeLikeTheFirst() !void {
    const page = try h.Page.open();
    defer page.close();
    var counts: dom.work_counts.Counts = .{};
    const counting = dom.work_counts.overrideForTest(&counts);
    defer counting.restore();
    try page.run(
        \\globalThis.kept = [];
        \\for (let i = 0; i < 40; i++) {
        \\  const t = document.createTextNode(i % 2 ? 'text' : 'a text of some length'), c = document.createComment(i % 3 ? '' : 'a comment'); kept.push([t, c, i]);
        \\  if (i % 4 === 1) document.body.append(t, c); else if (i % 4 === 2) t.addEventListener('x', () => {}); else if (i % 4 === 3) t.data = String(i);
        \\}
    );
    try testing.expectEqual(@as(u64, 2), counts.built_by_steps);
    // Another document's are its own.
    try page.run("globalThis.other = document.implementation.createHTMLDocument(''); for (let i = 0; i < 5; i++) { other.createTextNode('x'); other.createComment('x'); }");
    try testing.expectEqual(@as(u64, 4), counts.built_by_steps);
    try expectNone(page,
        \\(() => { const wrong = [], say = (what, got, wanted) => { if (got !== wanted) wrong.push(what + ': ' + got); };
        \\  for (const [t, c, i] of kept) {
        \\    say('text ' + i, t.data, i % 4 === 3 ? String(i) : i % 2 ? 'text' : 'a text of some length'); say('comment ' + i, c.data, i % 3 ? '' : 'a comment');
        \\    say('kinds', [t.nodeType, t.nodeName, c.nodeType, c.nodeName, t instanceof Text, c instanceof Comment, t.ownerDocument === document, c.ownerDocument === document].join(), '3,#text,8,#comment,true,true,true,true');
        \\    say('place', t.isConnected && c.isConnected, i % 4 === 1); say('children', [t.childNodes.length, t.firstChild, t.parentNode === (i % 4 === 1 ? document.body : null)].join(), '0,,true'); }
        \\  const o = other.createTextNode('of another'); say('its document', o.ownerDocument === other && o.getRootNode() === o, true);
        \\  const x = new DOMParser().parseFromString('<a/>', 'text/xml'); say('of XML', [x.createTextNode('one').data, x.createTextNode('two').data, x.createComment('three').data].join(), 'one,two,three');
        \\  say('each its own', new Set(kept.flat().filter((k) => typeof k === 'object')).size, 80);
        \\  return wrong.length ? wrong.slice(0, 5).join('; ') : 'none'; })()
    );
}

test "the steps build a document's first text and comment, and the others are made like them" {
    try h.onFreshThread(madeLikeTheFirst);
}

fn goInALoop() !void {
    if (builtin.mode != .debug) return error.SkipZigTest;
    const page = try h.Page.open();
    defer page.close();
    const queue = h.engine.deferredTeardownOf(page.browser.getAgent().?).?;
    for ([_][]const u8{
        "document.createTextNode('text')",                                "document.createTextNode('a text of some length')", "document.createTextNode('a text of a length ' + i)", "document.createComment('')", "document.createDocumentFragment()",
        // Each keeps objects that none of these was asked for: a rect its lengths, a form its relList, a link that and two more.
        "document.createElementNS('http://www.w3.org/2000/svg', 'rect')", "document.createElement('form')",                   "document.createElement('link')",
    }) |make| {
        const script = try std.fmt.allocPrint(testing.allocator, "(() => {{ let k = 0; for (let i = 0; i < 2000; i++) k += {s}.nodeType; }})();", .{make});
        defer testing.allocator.free(script);
        const before = queue.books;
        try page.run(script);
        try settle(page);
        const after = queue.books;
        errdefer std.debug.print("{s}: freed {d}, alone {d}, in a loop {d}\n", .{ make, after.freed_nodes - before.freed_nodes, after.freed_lone - before.freed_lone, after.freed_alike - before.freed_alike });
        try testing.expect(after.freed_lone - before.freed_lone >= 1990);
        try testing.expect(after.freed_alike - before.freed_alike >= 1900);
    }
}

test "what a page made of one kind and dropped is freed in a loop: texts, fragments, and elements that keep several objects" {
    try h.onFreshThread(goInALoop);
}

/// The page and its worker have a String of the same letters, each in an engine of its own on its own thread. What the worker sends is a String of the page's by
/// the time that a text is made of it, and the worker, which has no node, has no block.
fn aWorkersString() !void {
    const page = try h.Page.open();
    defer page.close();
    const make =
        \\globalThis.word = 'a word that both of them have'; globalThis.sent = ['a word of the page for its worker', word, '\u00e9 word with \u65e5\u672c in it'];
        \\globalThis.texts = []; globalThis.received = 0; globalThis.failed = null;
        \\(() => {
        \\  const source = "const word = 'a word that both of them have'; onmessage = (e) => { for (let i = 0; i < 40; i++) { if ([word + i, word, e.data].join().length > 20) postMessage(i % 2 ? word : e.data); } };";
        \\  const worker = new Worker(URL.createObjectURL(new Blob([source], { type: 'text/javascript' })));
        \\  worker.onerror = () => { failed = 'the worker failed'; };
        \\  worker.onmessage = (e) => { texts.push(document.createTextNode(e.data), document.createTextNode(word), document.createTextNode(e.data)); if (++received % 50 === 0) TestUtils.gc(); if (received === 120) worker.terminate(); };
        \\  for (const s of sent) worker.postMessage(s);
        \\})();
    ;
    const check =
        \\(() => { const count = new Map(); for (let i = 0; i < texts.length; i += 3) { if (texts[i].data !== texts[i + 2].data || texts[i + 1].data !== word) return 'text ' + i + ': ' + texts[i].data; count.set(texts[i].data, (count.get(texts[i].data) ?? 0) + 1); }
        \\  const said = sent.map((s) => count.get(s)).join(); return texts.length === 360 && said === '20,80,20' ? 'none' : texts.length + ' ' + said; })()
    ;
    const scope = runtime.BrowserScope.ofInstance((try page.node("document")).instance());
    var held: usize = 0;
    // counted wait: two rounds are the test - the first makes what stays, and the second has to leave no more.
    for (0..2) |round| {
        try page.run(make);
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the worker's 120 messages")) {
            _ = try page.browser.runEventLoopBlocking(20);
            const said = try page.browser.current_context.?.evaluateScriptToString("failed ?? String(received)", testing.allocator);
            defer testing.allocator.free(said);
            if (std.mem.eql(u8, said, "120")) break;
            if (!std.ascii.isDigit(said[0])) return error.TheWorkerFailed;
        } else return error.TestConditionNeverCame;
        try expectNone(page, check);
        try page.run("texts.length = 0;");
        try settle(page);
        if (round == 0) held = scope.dom_memory.held();
    }
    try testing.expectEqual(held, scope.dom_memory.held());
}

test "a text of a String that a worker sent has its bytes from the page's own" {
    try h.onFreshThread(aWorkersString);
}

/// One Browser on its thread, with an allocator of its own that says what was left.
const Side = struct {
    failure: ?anyerror = null,
    /// Where the bytes of its texts are.
    places: std.AutoHashMapUnmanaged(usize, void) = .empty,
    debug_allocator: @import("root").poisoning.DebugAllocator(.{ .stack_trace_frames = 0 }) = .init,

    /// `stand`: how many have read their places, or have failed.
    fn run(self: *Side, stand: *std.atomic.Value(u32)) void {
        self.steps(stand) catch |err| {
            self.failure = err;
            _ = stand.fetchAdd(1, .acq_rel);
        };
        if (self.debug_allocator.deinit() == .leak and self.failure == null) self.failure = error.Leaked;
    }

    fn steps(self: *Side, stand: *std.atomic.Value(u32)) !void {
        const browser = try h.browser_mod.Browser.init(self.debug_allocator.allocator(), .{ .snapshot_path = "", .enable_test_utils = true });
        defer browser.deinit();
        try browser.navigate("about:blank", .window);
        try browser.current_context.?.loadHTML("<!doctype html><body></body>", .{ .base_url = "about:blank" });
        const page: h.Page = .{ .browser = browser };
        try page.run(
            \\globalThis.made = [];
            \\for (let round = 0; round < 20; round++) {
            \\  for (let i = 0; i < 100; i++) { const t = document.createTextNode('one text of two pages'); if (i % 10 === 0) made.push(t, t.cloneNode()); else t.cloneNode().data = 'its own'; }
            \\  if (round % 5 === 4) TestUtils.gc(); }
        );
        for (0..400) |i| {
            var name: [32]u8 = undefined;
            const text = Data.ofLeaf(try page.node(try std.fmt.bufPrint(&name, "made[{d}]", .{i})));
            try testing.expectEqualStrings("one text of two pages", text.getData());
            try self.places.put(std.heap.page_allocator, @intFromPtr(text.getData().ptr), {});
        }
        // The texts of both stand until both have been read: what one gave back could be the other's by then.
        _ = stand.fetchAdd(1, .acq_rel);
        const deadline = give_up.Deadline.default();
        while (stand.load(.acquire) != 2) {
            std.Thread.yield() catch {};
            try deadline.check("the other Browser to read its texts");
        }
    }
};

test "two Browsers on two threads have no byte of a text together" {
    var sides = [_]Side{ .{}, .{} };
    defer for (&sides) |*side| side.places.deinit(std.heap.page_allocator);
    var stand: std.atomic.Value(u32) = .init(0);
    var threads: [2]std.Thread = undefined;
    for (&threads, &sides) |*thread, *side| thread.* = try std.Thread.spawn(.{}, Side.run, .{ side, &stand });
    for (threads) |thread| thread.join();
    for (sides) |side| if (side.failure) |err| return err;
    var places = sides[0].places.keyIterator();
    while (places.next()) |place| try testing.expect(!sides[1].places.contains(place.*));
}
