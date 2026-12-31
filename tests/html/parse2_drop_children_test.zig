//! parse2 (GitHub #651, [ruling parse2-55]): "replace all" takes the children nobody holds away as ONE dead tree
//! (dom.mutation dropChildren, dom.refcount_teardown.Dropped): textContent = '', innerHTML and replaceChildren() of a list
//! ask once for all its rows what each removal asked for itself, and queue one tree where each row was one.
//!
//! - A cleared list is one item of the queue, and every figure of the document and the Browser goes back when it is freed.
//! - WHO COULD TELL, each by itself: an observer that wants the record or follows what goes, a live range, a node iterator,
//!   a holder, a custom element, a shadow host, a slot, a form control, a frame, a script, a media element, an image. The
//!   child it is about, or all of them where it is about the parent, goes the long way, and script sees what the standard
//!   says.
//! - None of these facts elsewhere in the page takes the short way away, nor does a DevTools client ([ruling ins653-46]).
//! - 300 random calls in two trees, the children of one held by script, end in the same state.
//!
//! The page is a real Browser's (native_read_page), on std.testing.allocator.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const dom = @import("dom");
const runtime = @import("runtime");
const native_read_page = @import("native_read_page.zig");

const Page = native_read_page.Page;

/// Red before: no child goes the short way.
const counts_drops = @hasDecl(dom.mutation, "dropped_children");

fn text(page: Page, source: []const u8) ![]u8 {
    return page.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
}

fn run(page: Page, source: []const u8) !void {
    const held = try page.browser.evaluateScript(source);
    held.release();
}

/// What waits - the event loop's tasks, the dead trees - runs out.
fn settle(page: Page) !void {
    _ = try page.browser.runEventLoopUntilIdle(10_000);
}

fn expectText(page: Page, expected: []const u8, source: []const u8) !void {
    const found = try text(page, source);
    defer testing.allocator.free(found);
    try testing.expectEqualStrings(expected, found);
}

/// How many children went the short way while `source` ran.
fn droppedBy(page: Page, source: []const u8) !u64 {
    var dropped: u64 = 0;
    if (counts_drops) {
        const counting = dom.mutation.dropped_children.overrideForTest(&dropped);
        defer counting.restore();
        try run(page, source);
    } else try run(page, source);
    return dropped;
}

const rows = 200;
/// `box`, in the document, with 200 rows of four nodes that no script has touched.
const list =
    \\globalThis.fill = (box, extra = '') => { box.innerHTML = Array.from({ length: 200 }, (_, i) => '<p class="x">Row <i>' + i + '</i></p>').join('') + extra; return box; };
    \\globalThis.newBox = () => document.body.appendChild(document.createElement('div'));
    \\globalThis.box = fill(newBox());
;

fn oneDeadTree(page: Page) !void {
    try run(page, list);
    const document = dom.instance_bridge.getNodeBase(page.document) orelse return error.NoDocument;
    const books = dom.refcount_teardown.booksOf(document) orelse return error.NoQueue;
    const scope = runtime.BrowserScope.ofInstance(page.document);
    var nodes: usize = 0;
    var memory: usize = 0;
    // The first round leaves what the page keeps from then on: the box's childNodes, a query's list of the document's names.
    for (0..3) |round| for ([_][]const u8{ "box.textContent = ''", "box.innerHTML = ''", "box.replaceChildren()" }) |clear| {
        errdefer std.log.err("round {d}, {s}", .{ round, clear });
        try run(page, "fill(box)");
        try settle(page);
        const queued = books.queued;
        try testing.expectEqual(@as(u64, rows), try droppedBy(page, clear));
        try testing.expectEqual(queued + 1, books.queued);
        try expectText(page, "0,0", "[box.childNodes.length, document.querySelectorAll('i').length].join()");
        try run(page, "box.append('kept')");
        try settle(page);
        if (round != 0) {
            try testing.expectEqual(nodes, dom.instance_bridge.entryCount(scope));
            try testing.expectEqual(memory, scope.dom_memory.live);
        }
        nodes = dom.instance_bridge.entryCount(scope);
        memory = scope.dom_memory.live;
    };
    // Text among them: the first, which can have no child, is an item of its own; a parent of texts alone queues each. (Up to
    // eight children go by the direct member, one at a time: dom.mutation replaceAllDirectly.)
    try run(page, "box.innerHTML = '\\n<p>a</p>'.repeat(5) + '\\n'");
    const queued = books.queued;
    try testing.expectEqual(@as(u64, 11), try droppedBy(page, "box.textContent = ''"));
    try testing.expectEqual(queued + 2, books.queued);
    // An element's id is found no more once it went. What asks for it first holds no element: an element that was looked up,
    // or is in a list, goes the long way for as long as its object lives.
    try run(page, "document.getElementById('too'); box.innerHTML = '<p id=\"gone\">a</p><p><b id=\"too\">b</b></p>' + '<p>c</p>'.repeat(8); if (!box.matches(':has(#too)')) throw 0;");
    try testing.expectEqual(@as(u64, 9), try droppedBy(page, "globalThis.kept = document.getElementById('gone'); box.textContent = ''"));
    try expectText(page, "null,null,P", "[document.getElementById('gone'), document.getElementById('too'), kept.nodeName].map(String).join()");
}

test "a cleared list leaves as one dead tree, and every figure goes back with it" {
    try native_read_page.onPage(oneDeadTree);
}

/// How often what a list's rows have in common was asked for while `source` cleared one, and how many rows went by it.
fn askedBy(page: Page, source: []const u8) ![2]u64 {
    var asked: u64 = 0;
    const counting = dom.mutation.drops_asked.overrideForTest(&asked);
    defer counting.restore();
    const dropped = try droppedBy(page, source);
    return .{ asked, dropped };
}

fn askedOnce(page: Page) !void {
    try run(page, list);
    const clear = "box.textContent = ''";
    try testing.expectEqual([2]u64{ 1, rows }, try askedBy(page, clear));
    // Script holds each row, as in a page that has walked its list: the answers are of use to none.
    try run(page, "fill(box); globalThis.kept = [...box.children];");
    try testing.expectEqual([2]u64{ 0, 0 }, try askedBy(page, clear));
    // It holds one: no step of its removal acts, so the answers stand for the rows after it.
    try run(page, "fill(box); kept = box.children[100];");
    try testing.expectEqual([2]u64{ 1, rows - 1 }, try askedBy(page, clear));
    // One of a row with the focus does: they are asked for again.
    try run(page, "fill(box); const field = document.createElement('input'); box.children[100].append(field); field.focus(); if (document.activeElement !== field) throw new Error('no focus');");
    try testing.expectEqual([2]u64{ 2, rows - 1 }, try askedBy(page, clear));
    // And the last three.
    try run(page, "fill(box); kept = [box.lastChild, box.lastChild.previousSibling, box.lastChild.previousSibling.previousSibling];");
    try testing.expectEqual([2]u64{ 1, rows - 3 }, try askedBy(page, clear));
}

test "what a list's rows have in common is asked for once, and not for rows that script holds" {
    try native_read_page.onPage(askedOnce);
}

/// What the removal of rows that script holds asks of the tree and the ranges, where a style was read and a range is somewhere else.
fn heldAskOnce(page: Page) !void {
    if (comptime builtin.mode != .debug) return error.SkipZigTest;
    try run(page, list);
    try run(page, "document.head.appendChild(document.createElement('style')).textContent = 'p:first-child { color: rgb(1, 2, 3) }'; globalThis.range = new Range(); range.selectNode(box);");
    for ([_][]const u8{ "", "getSelection().setBaseAndExtent(box.children[3].lastChild.firstChild, 1, box, 7);" }) |also| {
        try run(page, "fill(box); globalThis.kept = [...box.children]; if (getComputedStyle(kept[0]).color !== 'rgb(1, 2, 3)') throw new Error('no style');");
        try run(page, also);
        var counts: dom.work_counts.Counts = .{};
        {
            const counting = dom.work_counts.overrideForTest(&counts);
            defer counting.restore();
            try run(page, "box.textContent = ''");
        }
        try expectText(page, "0,true,1", "[box.childNodes.length, kept.every((row) => row.parentNode === null && !row.isConnected), kept.length / 200].join()");
        errdefer std.debug.print("{d} looks for who reads the text above, {d} at a range\n", .{ counts.text_readers, counts.live_visits });
        try testing.expect(counts.text_readers <= 2);
        try testing.expect(counts.live_visits <= 8);
    }
}

test "rows that script holds go with one question for all of them" {
    try native_read_page.onPage(heldAskOnce);
}

fn longList(page: Page) !void {
    try run(page, list);
    const document = dom.instance_bridge.getNodeBase(page.document) orelse return error.NoDocument;
    const queue = runtime.gc.DeferredTeardown;
    const books = dom.refcount_teardown.booksOf(document) orelse return error.NoQueue;
    // 6,000 rows, 24,000 nodes: what a return to script frees of them is in trees of at most this many bytes.
    try run(page, "box.innerHTML = Array.from({ length: 6000 }, (_, i) => '<p class=\"x\">Row <i>' + i + '</i></p>').join('')");
    try settle(page);
    const queued = books.queued;
    const bytes = books.queued_bytes;
    try testing.expectEqual(@as(u64, 6000), try droppedBy(page, "box.textContent = ''"));
    const dropped = books.queued_bytes - bytes;
    const trees = books.queued - queued;
    try testing.expect(dropped > 4 * queue.small_tree);
    // Each is as long as may be, but the last.
    try testing.expect(trees >= dropped / queue.small_tree and trees <= dropped / (queue.small_tree - 4096) + 1);
    // Script that goes on without the event loop frees them: at the end of each call that may change something, but for the
    // last few.
    try run(page, "for (let i = 0; i < 8; i++) box.title = i;");
    for (0..8) |_| try run(page, "box.title = 'x'");
    try testing.expect(books.queued_bytes - bytes == dropped and runtime.BrowserScope.ofInstance(page.document).dom_memory.dying < queue.small_tree);
    try settle(page);
}

test "a long list leaves as trees that a return to script frees" {
    try native_read_page.onPage(longList);
}

/// Something that could tell, and how much of a cleared list goes the short way with it.
const Case = struct {
    name: []const u8,
    /// Run with `box` filled: 200 rows, and what `extra` adds after them.
    extra: []const u8 = "",
    before: []const u8,
    dropped: u64,
    /// What script finds afterwards.
    after: []const u8 = "''",
    finds: []const u8 = "",
};

const cases = [_]Case{
    .{ .name = "an observer of the parent's children", .before = "observe(box, { childList: true })", .dropped = 0, .after = "records().map((r) => r.removedNodes.length + '-' + r.removedNodes[7].textContent).join()", .finds = "200-Row 7" },
    .{ .name = "an observer above that follows what goes", .before = "observe(document, { attributes: true, subtree: true })", .dropped = 0, .after = "records().length", .finds = "0" },
    .{ .name = "an observer of another element", .before = "observe(newBox(), { childList: true, subtree: true })", .dropped = rows, .after = "records().length", .finds = "0" },
    .{ .name = "a range with a boundary in a row", .before = "keep.range = new Range(); keep.range.setStart(box.children[3].firstChild, 2); keep.range.setEnd(box, 9); keep.range.x = 1", .dropped = rows - 1, .after = "[keep.range.startContainer === box, keep.range.startOffset, keep.range.endOffset].join()", .finds = "true,0,0" },
    .{ .name = "the selection, from one row into another", .before = "getSelection().setBaseAndExtent(box.children[3].lastChild.firstChild, 1, box, 7)", .dropped = rows - 1, .after = "((s) => [s.anchorNode === box, s.anchorOffset, s.focusNode === box, s.focusOffset, s.isCollapsed].join())(getSelection())", .finds = "true,0,true,0,true" },
    .{ .name = "a range elsewhere", .before = "keep.range = new Range(); keep.range.selectNode(box)", .dropped = rows, .after = "keep.range.startContainer.nodeName", .finds = "BODY" },
    .{ .name = "an iterator whose reference is in a row", .before = "keep.it = document.createNodeIterator(document.body); while (keep.it.nextNode().nodeName !== 'I');", .dropped = 0, .after = "keep.it.referenceNode === box", .finds = "true" },
    .{ .name = "an iterator that stands before the list", .before = "keep.it = document.createNodeIterator(document.body); keep.it.nextNode()", .dropped = rows, .after = "keep.it.referenceNode.nodeName", .finds = "BODY" },
    .{ .name = "a row script holds", .before = "keep.row = box.children[5]", .dropped = rows - 1, .after = "[keep.row.isConnected, keep.row.parentNode, keep.row.nextSibling, keep.row.outerHTML].map(String).join()", .finds = "false,null,null,<p class=\"x\">Row <i>5</i></p>" },
    .{ .name = "a node in a row that script holds", .before = "keep.i = box.children[5].lastChild", .dropped = rows - 1, .after = "keep.i.parentNode.outerHTML", .finds = "<p class=\"x\">Row <i>5</i></p>" },
    .{ .name = "a custom element in a row", .extra = "<p><x-a></x-a></p>", .before = "log.length = 0", .dropped = rows, .after = "String(log)", .finds = "disconnected" },
    .{ .name = "a shadow host", .extra = "<p><span></span></p>", .before = "box.lastChild.firstChild.attachShadow({ mode: 'open' }).innerHTML = '<x-a></x-a>'; log.length = 0", .dropped = rows, .after = "String(log)", .finds = "disconnected" },
    .{ .name = "a form and its control", .extra = "<form id=f><input name=n></form>", .before = "0", .dropped = rows + 1, .after = "String(document.forms.length)", .finds = "0" },
    .{ .name = "a control whose form is elsewhere", .extra = "<p><input form=other name=n></p>", .before = "const f = document.createElement('form'); f.id = 'other'; document.body.append(f); keep.form = f; keep.before = f.elements.length", .dropped = rows + 1, .after = "[keep.before, keep.form.elements.length].join()", .finds = "1,0" },
    .{ .name = "a button", .extra = "<p><button>x</button></p>", .before = "0", .dropped = rows + 1, .after = "String(box.childNodes.length)", .finds = "0" },
    .{ .name = "a button whose form, elsewhere, the parser gave it", .before = "const at = new DOMParser().parseFromString('<table><form><tr><td><button>x</button></table>', 'text/html'); keep.form = at.forms[0]; box = at.querySelector('td'); keep.before = [keep.form.contains(box), keep.form.elements.length].join()", .dropped = 0, .after = "[keep.before, keep.form.elements.length].join()", .finds = "false,1,0" },
    // Its unload handler runs between two removals: it finds the range where the first left it, and gets the record of all.
    .{ .name = "a frame that listens to its end", .before = "box.insertAdjacentHTML('afterbegin', '<p><iframe></iframe></p>'); keep.range = new Range(); keep.range.setStart(box, 200); frames[0].onunload = () => { keep.offset = keep.range.startOffset; observe(box, { childList: true }); }", .dropped = 0, .after = "[keep.offset, records().map((r) => r.removedNodes.length + '-' + r.addedNodes.length).join()].join()", .finds = "199,201-0" },
    .{ .name = "a frame", .extra = "<p><iframe></iframe></p>", .before = "keep.frames = frames.length", .dropped = 0, .after = "[keep.frames, frames.length].join()", .finds = "1,0" },
    .{ .name = "a frame in a row's shadow tree", .extra = "<p><span></span></p>", .before = "box.lastChild.firstChild.attachShadow({ mode: 'open' }).innerHTML = '<iframe></iframe>'", .dropped = 0, .after = "String(box.childNodes.length)", .finds = "0" },
    .{ .name = "a frame elsewhere", .before = "newBox().innerHTML = '<iframe></iframe>'; keep.frames = frames.length", .dropped = rows, .after = "[keep.frames, frames.length].join()", .finds = "1,1" },
    .{ .name = "a script, a media element and an image", .extra = "<p><script></script></p><p><video></video></p><p><img></p>", .before = "0", .dropped = rows, .after = "String(box.childNodes.length)", .finds = "0" },
    .{ .name = "the focused element", .extra = "<p><a href=\"/x\">x</a></p>", .before = "box.lastChild.firstChild.focus(); keep.active = document.activeElement.nodeName", .dropped = rows, .after = "[keep.active, document.activeElement.nodeName].join()", .finds = "A,BODY" },
    .{ .name = "a focused row", .extra = "<p tabindex=0>x</p>", .before = "box.lastChild.focus(); keep.active = document.activeElement.nodeName", .dropped = rows, .after = "[keep.active, document.activeElement.nodeName].join()", .finds = "P,BODY" },
    .{ .name = "a popover that shows", .extra = "<p popover>x</p>", .before = "box.lastChild.showPopover(); keep.row = box.lastChild; keep.open = keep.row.matches(':popover-open')", .dropped = rows, .after = "[keep.open, keep.row.matches(':popover-open')].join()", .finds = "true,false" },
    .{ .name = "rows whose styles were computed, by a read of their text", .before = "keep.text = box.innerText.split('\\n').filter((line) => line).length", .dropped = rows, .after = "keep.text", .finds = "200" },
    .{ .name = "a form-associated element that names a row", .extra = "<p id=named>x</p>", .before = "const f = document.createElement('form'), c = document.createElement('x-c'); f.id = 'named'; c.setAttribute('form', 'named'); document.body.append(f, c); keep.before = String(c.internals.form); log.length = 0", .dropped = rows, .after = "[keep.before, log.join()].join()", .finds = "null,FORM" },
    // From here on the document counts what its forms hold (dom.form_watch): a control that goes is one of those who could tell.
    .{ .name = "a form that script asked for its control", .extra = "<form id=f><input name=n></form>", .before = "keep.input = box.lastChild.n; keep.held = document.forms.f === box.lastChild", .dropped = rows, .after = "[keep.held, keep.input.form, document.forms.f].join()", .finds = "true,[object HTMLFormElement]," },
};

fn whoCouldTell(page: Page) !void {
    try run(page, list ++
        \\
        \\globalThis.log = [];
        \\customElements.define('x-a', class extends HTMLElement { disconnectedCallback() { log.push('disconnected'); } });
        \\customElements.define('x-c', class extends HTMLElement { static formAssociated = true; internals = this.attachInternals(); formAssociatedCallback(form) { log.push(form ? form.nodeName : 'null'); } });
        \\globalThis.keep = {}; globalThis.heard = [];
        \\globalThis.observe = (node, how) => { keep.observer = new MutationObserver((r) => heard.push(...r)); keep.observer.observe(node, how); };
        \\globalThis.records = () => [...heard.splice(0), ...keep.observer.takeRecords()];
        \\// The page of the next case: nothing of the last one is left.
        \\globalThis.next = (extra) => { if (keep.observer) keep.observer.disconnect(); keep = {}; heard.length = 0; document.body.replaceChildren(); globalThis.box = fill(newBox(), extra); };
    );
    var wrong: usize = 0;
    for (cases) |case| {
        const extra = try std.fmt.allocPrint(testing.allocator, "next('{s}')", .{case.extra});
        defer testing.allocator.free(extra);
        try run(page, extra);
        try settle(page);
        // What the last case kept is let go of: a wrapper left alive would hold a row.
        try page.collect();
        const before = try std.fmt.allocPrint(testing.allocator, "{{ {s}; }}", .{case.before});
        defer testing.allocator.free(before);
        try run(page, before);
        const dropped = try droppedBy(page, "box.textContent = ''");
        const finds = try text(page, case.after);
        defer testing.allocator.free(finds);
        if (dropped == case.dropped and std.mem.eql(u8, finds, case.finds)) continue;
        wrong += 1;
        std.log.err("{s}: {d} went the short way, not {d}; script finds '{s}', not '{s}'", .{ case.name, dropped, case.dropped, finds, case.finds });
    }
    if (wrong != 0) return error.SomebodyCouldTell;
}

test "each who could tell that a child goes is told, and its child goes the long way" {
    try native_read_page.onPage(whoCouldTell);
}

fn parentsOfTheirOwn(page: Page) !void {
    try run(page, list);
    // A shadow host's children and a slot's fallback content are somebody's to show.
    try run(page,
        \\globalThis.host = fill(newBox()); globalThis.slot = host.attachShadow({ mode: 'open' }).appendChild(document.createElement('slot'));
        \\globalThis.heard = 0; slot.addEventListener('slotchange', () => heard++);
    );
    // The first event is of the slot's own coming.
    try settle(page);
    try run(page, "heard = 0");
    try testing.expectEqual(@as(u64, 0), try droppedBy(page, "host.textContent = ''"));
    try expectText(page, "1,0", "[heard, slot.assignedNodes().length].join()");
    try testing.expectEqual(@as(u64, 0), try droppedBy(page, "fill(slot); slot.textContent = ''"));
    // A style element's rules go with its text, a title's name with its own.
    try run(page, "globalThis.style = document.head.appendChild(document.createElement('style')); style.append('p { color: red }', ' b { color: blue }'); keepSheet = style.sheet; document.title = 'a'");
    _ = try droppedBy(page, "style.textContent = ''; document.querySelector('title').textContent = ''");
    try expectText(page, "0,", "[style.sheet.cssRules.length, document.title].join()");
    // What comes may run script that asks for the record of what went: then nothing went unseen.
    try run(page, "globalThis.records = null; globalThis.s = document.createElement('script'); s.textContent = 'const o = new MutationObserver(() => {}); o.observe(box, { childList: true }); globalThis.take = () => o.takeRecords();'; box.replaceChildren(s); records = take().map((r) => r.removedNodes.length + '+' + r.addedNodes.length).join()");
    try expectText(page, "200+1", "records");
}

test "a parent with a step for its children, and an insertion that may run script, take the long way" {
    try native_read_page.onPage(parentsOfTheirOwn);
}

fn onUsedPage(page: Page) !void {
    try run(page, list);
    try run(page,
        \\(() => {
        \\  const add = (name) => document.body.appendChild(document.createElement(name));
        \\  add('style').textContent = 'p { color: red } i:first-child { color: blue } :focus { opacity: 0.5 }';
        \\  add('input').focus();
        \\  const dialog = add('dialog'); dialog.showModal(); dialog.close();
        \\  document.body.insertAdjacentHTML('beforeend', '<svg><g id="g"><path/></g><use href="#g"/></svg>');
        \\  getComputedStyle(document.body).color;
        \\  const other = add('div'); other.append('text', document.createElement('i'));
        \\  globalThis.kept = [new MutationObserver(() => {}), new Range(), document.createNodeIterator(other)];
        \\  kept[0].observe(other, { childList: true, subtree: true, attributes: true, characterData: true });
        \\  kept[1].setStart(other.firstChild, 1); kept[1].setEnd(other, 2);
        \\  kept[2].nextNode();
        \\  customElements.define('u-sed', class extends HTMLElement { connectedCallback() {} }); add('u-sed');
        \\  other.attachShadow({ mode: 'open' }).append(document.createElement('slot'));
        \\  const form = add('form'); form.innerHTML = '<input name="n">'; form.n;
        \\})();
    );
    try testing.expectEqual(@as(u64, rows), try droppedBy(page, "box.textContent = ''"));
    // One outside the document, the perf suite's own case.
    try testing.expectEqual(@as(u64, rows), try droppedBy(page, "globalThis.out = fill(document.createElement('div')); out.textContent = ''"));
}

test "a page somebody works in clears its lists as a new one does" {
    try native_read_page.onPage(onUsedPage);
}

const two_worlds =
    \\class World {
    \\  constructor(holds) { this.holds = holds; this.seed = 4711; this.kept = []; this.states = []; this.root = document.createElement('section'); document.body.append(this.root); this.root.innerHTML = '<div></div><ul></ul><table><tbody></tbody></table>'; }
    \\  next() { let s = this.seed; s ^= s << 13; s >>>= 0; s ^= s >>> 17; s ^= s << 5; s >>>= 0; return this.seed = s; }
    \\  pick(list) { return list[this.next() % list.length]; }
    \\  row(i) { return this.pick(['<p id="r' + i % 4 + '" class="c">a<b>' + i + '</b></p>', 'text ' + i, '<ul><li>x</li><li name="n">y</li></ul>', '<div><span style="color: red">s</span></div>', '<!--c-->', '<table><tr><td>1</td></tr></table>', '<label for="q">l</label>', '<input id="q">']); }
    \\  call() {
    \\    const parents = [this.root.children[0], this.root.children[1], this.root.children[2].firstChild, this.root.children[0].querySelector('*') || this.root.children[0]];
    \\    const parent = this.pick(parents), n = this.next() % 12; let html = ''; for (let i = 0; i < n; i++) html += this.row(i);
    \\    if (this.next() % 4 === 0) { this.range = new Range(); const at = this.pick([...this.root.querySelectorAll('*')]); this.range.setStart(at, 0); this.range.setEnd(at, at.childNodes.length); }
    \\    // Every child held: each goes by itself.
    \\    if (this.holds) { const walk = document.createTreeWalker(parent); this.kept = []; while (walk.nextNode()) this.kept.push(walk.currentNode); }
    \\    switch (this.next() % 5) { case 0: parent.textContent = ''; break; case 1: parent.textContent = 't'; break; case 2: parent.replaceChildren(); break; default: parent.innerHTML = html; }
    \\    if (this.next() % 3 === 0) parent.insertAdjacentHTML('beforeend', html);
    \\    this.states.push([this.root.innerHTML, ['r0', 'r1', 'r2', 'r3', 'q'].map((id) => !!this.root.querySelector('#' + id)).join(), this.root.getElementsByTagName('li').length, this.range ? this.path(this.range.startContainer) + '@' + this.range.startOffset + this.path(this.range.endContainer) + '@' + this.range.endOffset : ''].join('\n'));
    \\  }
    \\  path(node) { let way = ''; for (let at = node; at && at !== this.root; at = at.parentNode) way = '/' + (at.parentNode ? [...at.parentNode.childNodes].indexOf(at) : '-') + way; return way; }
    \\}
    \\globalThis.free = new World(false); globalThis.held = new World(true);
    \\globalThis.differs = () => { const a = free.states.splice(0), b = held.states.splice(0); for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return a[i] + '\n--- held:\n' + b[i]; return ''; };
;

fn sameAsHeld(page: Page) !void {
    try run(page, two_worlds);
    var dropped: u64 = 0;
    for (0..30) |round| {
        dropped += try droppedBy(page, "for (let i = 0; i < 10; i++) free.call();");
        _ = try droppedBy(page, "for (let i = 0; i < 10; i++) held.call();");
        const difference = try text(page, "differs()");
        defer testing.allocator.free(difference);
        if (difference.len != 0) {
            std.log.err("round {d}: {s}", .{ round, difference });
            return error.SeenByScript;
        }
        // What the calls dropped is freed while the next ones run.
        if (round % 3 == 0) try settle(page);
        if (round % 7 == 0) try page.collect();
    }
    if (dropped <= 300) std.log.err("{d} children went the short way in 300 calls", .{dropped});
    try testing.expect(dropped > 300);
}

test "300 random calls: script sees of a parent's dropped children what it sees of held ones" {
    try native_read_page.onPage(sameAsHeld);
}
