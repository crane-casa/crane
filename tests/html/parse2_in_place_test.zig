//! parse2 (GitHub #651): an element that no document holds takes the nodes innerHTML and insertAdjacentHTML('beforeend')
//! parse where they are made (html.dom_parser Into.context): no fragment, no insertion of it, no walk over what it brings.
//! A page builds its new parts so: it makes an element, gives it markup, and puts it in the document.
//!
//! - Every node of the markup is linked once, as a list's, and none is inserted: on an element with nothing in it
//!   (innerHTML) and after the children it has (insertAdjacentHTML).
//! - What reads the element's children knows of them: a NodeList and an HTMLCollection read before, ranges, firstChild.
//! - WHO COULD TELL sends the call the usual way: an observer of the element or of what holds it, a document or a shadow
//!   tree around it, a shadow root on it, a kind with a step for its children, a template. (A DOM agent is told of each
//!   new child: tests/devtools/parse2_list_under_agent_test.zig.)
//! - 300 random calls on two detached trees, one with an observer on it, end in the same state.
//!
//! The page is a real Browser's (native_read_page), on std.testing.allocator.

const std = @import("std");
const testing = std.testing;
const dom = @import("dom");
const native_read_page = @import("native_read_page.zig");

const Page = native_read_page.Page;

fn text(page: Page, source: []const u8) ![]u8 {
    return page.browser.current_context.?.evaluateScriptToString(source, testing.allocator);
}

fn run(page: Page, source: []const u8) !void {
    const held = try page.browser.evaluateScript(source);
    held.release();
}

fn expectText(page: Page, expected: []const u8, source: []const u8) !void {
    const found = try text(page, source);
    defer testing.allocator.free(found);
    try testing.expectEqualStrings(expected, found);
}

/// How many nodes were linked as a list's while `source` ran.
fn linksOf(page: Page, source: []const u8) !u64 {
    var links: u64 = 0;
    const counting = dom.mutation.cloned_appends.overrideForTest(&links);
    defer counting.restore();
    try run(page, source);
    return links;
}

fn inPlace(page: Page) !void {
    try run(page, "globalThis.box = document.createElement('div'); globalThis.kids = box.childNodes; globalThis.elements = box.children; globalThis.bolds = box.getElementsByTagName('b');");
    try expectText(page, "0,0,0", "[kids.length, elements.length, bolds.length].join()");
    // One root of four nodes: all four are linked where they belong (three of them, by way of a fragment's one child).
    try testing.expectEqual(@as(u64, 4), try linksOf(page, "box.innerHTML = '<p class=\"x\">one <b>two</b></p>'"));
    try expectText(page, "1,1,1,<p class=\"x\">one <b>two</b></p>", "[kids.length, elements.length, bolds.length, box.innerHTML].join()");
    try testing.expectEqual(@as(u64, 4), try linksOf(page, "box.insertAdjacentHTML('beforeend', '<p>three <b>four</b></p>')"));
    try expectText(page, "2,2,2,true,true", "[kids.length, elements.length, bolds.length, box.firstChild.nextSibling === box.lastChild, box.lastChild.lastChild === bolds[1]].join()");
    // Several roots, text among them; the parent of each is the element.
    try testing.expectEqual(@as(u64, 5), try linksOf(page, "box.insertAdjacentHTML('BeforeEnd', 'five<i>six</i><u></u>seven')"));
    try expectText(page, "6,true,DIV", "[kids.length, [...kids].every((n) => n.parentNode === box && n.isConnected === false), box.lastChild.parentNode.nodeName].join()");
    // A range that ends at the end of the element stays there; one more child is after it.
    try run(page, "globalThis.range = new Range(); range.setStart(box, 1); range.setEnd(box, 6); box.insertAdjacentHTML('beforeend', '<hr>');");
    try expectText(page, "1,6,7", "[range.startOffset, range.endOffset, kids.length].join()");
    // A form in no document, which was asked for its controls, has the one that comes among others.
    try expectText(page, "0,0,1,true", "(() => { const form = document.createElement('form'), found = [form.elements.length]; form.insertAdjacentHTML('beforeend', '<p id=\"n\">a</p>'); found.push(form.elements.length); form.insertAdjacentHTML('beforeend', '<input name=\"n\"><p>b</p>'); return [...found, form.elements.length, form.n === form.elements[0]].join(); })()");
    // Then it goes into the document, and its nodes with it.
    try run(page, "box.id = 'outer'; box.insertAdjacentHTML('beforeend', '<em id=\"inner\">eight</em>'); document.body.append(box);");
    try expectText(page, "eight,true,true", "[document.getElementById('inner').textContent, box.querySelector('em').isConnected, document.querySelectorAll('#outer b').length === 2].join()");
}

test "an element no document holds takes the nodes where they are made" {
    try native_read_page.onPage(inPlace);
}

const Case = struct {
    name: []const u8,
    make: []const u8,
    /// `at` is what is given `<p>a</p>`; what script finds afterwards.
    after: []const u8 = "at.innerHTML",
    finds: []const u8 = "<p>a</p>",
};

const cases = [_]Case{
    .{ .name = "an observer of the element", .make = "at = document.createElement('div'); observe(at, { childList: true })", .after = "records()", .finds = "1:0" },
    .{ .name = "an observer above it that follows", .make = "at = document.createElement('section').appendChild(document.createElement('div')); observe(at.parentNode, { childList: true, subtree: true })", .after = "records()", .finds = "1:0" },
    .{ .name = "a document around it", .make = "at = document.body.appendChild(document.createElement('div'))" },
    .{ .name = "a shadow tree around it", .make = "at = document.createElement('div').attachShadow({ mode: 'open' }).appendChild(document.createElement('div'))" },
    .{ .name = "a shadow root on it", .make = "at = document.createElement('div'); const s = at.attachShadow({ mode: 'open' }).appendChild(document.createElement('slot')); at.s = s;", .after = "at.s.assignedNodes().length", .finds = "1" },
    .{ .name = "another document's element", .make = "at = document.implementation.createHTMLDocument('').body" },
};

fn whoCouldTell(page: Page) !void {
    try run(page,
        \\globalThis.at = null; globalThis.heard = []; globalThis.observer = new MutationObserver((r) => heard.push(...r));
        \\globalThis.observe = (node, how) => observer.observe(node, how);
        \\globalThis.records = () => { const all = [...heard.splice(0), ...observer.takeRecords()]; observer.disconnect(); return all.map((r) => r.addedNodes.length + ':' + r.removedNodes.length).join(' '); };
    );
    var wrong: usize = 0;
    for (cases) |case| for ([_][]const u8{ "at.innerHTML = '<p>a</p>'", "at.insertAdjacentHTML('beforeend', '<p>a</p>')" }) |call| {
        const make = try std.fmt.allocPrint(testing.allocator, "{{ {s} }}", .{case.make});
        defer testing.allocator.free(make);
        try run(page, make);
        // The one link is the text's, under the fragment's one child.
        const links = try linksOf(page, call);
        const finds = try text(page, case.after);
        defer testing.allocator.free(finds);
        if (links == 1 and std.mem.eql(u8, finds, case.finds)) continue;
        wrong += 1;
        std.log.err("{s}, {s}: {d} nodes were linked as a list's, not 1; script finds '{s}', not '{s}'", .{ case.name, call, links, finds, case.finds });
    };
    if (wrong != 0) return error.SomebodyCouldTell;
    // Kinds with a step for their children, and a template, whose innerHTML is its contents'.
    try expectText(page, "2,v,0,1,1",
        \\(() => { const select = document.createElement('select'); select.innerHTML = '<option>a</option><option selected>b</option>';
        \\const area = document.createElement('textarea'); area.innerHTML = 'v';
        \\const template = document.createElement('template'); template.innerHTML = '<p>a</p>'; const inner = template.childNodes.length;
        \\template.insertAdjacentHTML('beforeend', '<p>b</p>');
        \\return [select.options.length, area.value, inner, template.content.childNodes.length, template.childNodes.length].join(); })()
    );
}

test "whoever could tell sends the nodes by way of a fragment" {
    try native_read_page.onPage(whoCouldTell);
}

const two_worlds =
    \\class World {
    \\  constructor(watched) { this.seed = 90210; this.states = []; this.root = document.createElement('section'); this.root.innerHTML = '<div></div><ul></ul><table></table>'; this.lists = [...this.root.children].flatMap((n) => [n.childNodes, n.children, n.getElementsByTagName('li')]); if (watched) { this.observer = new MutationObserver(() => {}); this.observer.observe(this.root, { childList: true, subtree: true }); } }
    \\  next() { let s = this.seed; s ^= s << 13; s >>>= 0; s ^= s >>> 17; s ^= s << 5; s >>>= 0; return this.seed = s; }
    \\  pick(list) { return list[this.next() % list.length]; }
    \\  call() {
    \\    const all = [...this.root.children, ...this.root.querySelectorAll('div, li, p')], at = this.pick(all);
    \\    let html = ''; for (let n = this.next() % 4; n > 0; n--) html += this.pick(['<p class="c">a<b>b</b></p>', 'text', '<ul><li>x</li><li id="i">y</li></ul>', '<div><span style="color: red">s</span></div>', '<li name="n">z</li>', '<br>', '&amp;', ' ']);
    \\    if (this.next() % 3 === 0) { this.range = new Range(); const to = this.pick(all); this.range.setStart(to, 0); this.range.setEnd(to, to.childNodes.length); }
    \\    if (this.next() % 4 === 0) at.textContent = '';
    \\    if (this.next() % 2) at.innerHTML = html; else at.insertAdjacentHTML('beforeend', html);
    \\    this.states.push([this.root.innerHTML, this.lists.map((l) => l.length).join(), this.range ? this.path(this.range.startContainer) + this.range.startOffset + this.path(this.range.endContainer) + this.range.endOffset : ''].join('\n'));
    \\  }
    \\  path(node) { let way = ''; for (let at = node; at && at !== this.root; at = at.parentNode) way = '/' + (at.parentNode ? [...at.parentNode.childNodes].indexOf(at) : '-') + way; return way + '@'; }
    \\}
    \\globalThis.alone = new World(false); globalThis.watched = new World(true);
    \\globalThis.differs = () => { const a = alone.states.splice(0), b = watched.states.splice(0); for (let i = 0; i < a.length; i++) if (a[i] !== b[i]) return a[i] + '\n--- watched:\n' + b[i]; return ''; };
;

fn sameAsWatched(page: Page) !void {
    try run(page, two_worlds);
    var links: [2]u64 = .{ 0, 0 };
    for (0..30) |round| {
        links[0] += try linksOf(page, "for (let i = 0; i < 10; i++) alone.call();");
        links[1] += try linksOf(page, "for (let i = 0; i < 10; i++) watched.call();");
        const difference = try text(page, "differs()");
        defer testing.allocator.free(difference);
        if (difference.len != 0) {
            std.log.err("round {d}: {s}", .{ round, difference });
            return error.SeenByScript;
        }
        if (round % 7 == 0) try page.collect();
    }
    // The roots of the lists are what the watched tree's fragments bring.
    try testing.expect(links[0] > links[1] and links[1] > 0);
}

test "300 random calls: a detached tree is the same whether its nodes were made in place or came by a fragment" {
    try native_read_page.onPage(sameAsWatched);
}
