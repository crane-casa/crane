//! What reads or changes a page 65,536 elements deep (GitHub #796). Each of these steps called itself for every level of the
//! tree, so it ended the process at some depth between 8,192 and 65,536, or it stopped counting levels at a number of its own
//! and gave a wrong answer from there on.

const std = @import("std");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const deep_page = @import("sel667_deep_page.zig");

const testing = std.testing;
const Instance = runtime.Instance;
const common = html.execcommand.common;

/// `source` on a page with `deep()` and `equal()`.
const page = deep_page.run;

/// `first`, the tasks it leaves, and `second`, on one such page.
fn pageThen(comptime first: []const u8, comptime second: []const u8) !void {
    try deep_page.on(struct {
        fn steps(opened: deep_page.Page) anyerror!void {
            try opened.run(first);
            try opened.settle();
            try opened.run(second);
        }
    }.steps);
}

/// `exercise` with the document of a page that `source` has made.
fn native(comptime source: []const u8, comptime exercise: fn (document: *Instance) anyerror!void) !void {
    try deep_page.on(struct {
        fn steps(opened: deep_page.Page) anyerror!void {
            try opened.run(source);
            try exercise(opened.browser.current_context.?.document_instance.?);
        }
    }.steps);
}

fn bodyOf(document: *Instance) !*Instance {
    return (try interfaces.Document.get_body(document)) orelse error.NoBody;
}

/// The last node of the last node of the last node of `top`.
fn bottomOf(top: *Instance) !*Instance {
    var at = dom.instance_bridge.getNodeBase(top) orelse return error.NoNode;
    while (at.lastChild()) |child| at = child;
    return at.registeredInstance() orelse error.NoNode;
}

// Focus.

test "focus() of an element 8,192 deep, and :focus-within of every element around it" {
    // On a main thread's stack: focus() lays the page out, to bring the element into view (GitHub #1020).
    try deep_page.runOnMainStack(
        \\const b = deep(document.body, undefined, FEW);
        \\const field = b.appendChild(document.createElement('input'));
        \\field.focus();
        \\equal([document.activeElement === field, field.matches(':focus'), b.matches(':focus-within'), document.body.matches(':focus-within')], [true, true, true, true]);
        \\field.blur();
        \\equal([document.activeElement === document.body, document.body.matches(':focus-within')], [true, false]);
    );
}

test "what has the focus in a hundred shadow trees in one another shows as the outermost host" {
    try page(
        \\const hosts = [];
        \\let at = document.body;
        \\for (let i = 0; i < 100; i++) {
        \\  hosts.push(at.appendChild(document.createElement('div')));
        \\  at = hosts[i].attachShadow({ mode: 'open' });
        \\}
        \\const field = at.appendChild(document.createElement('input'));
        \\field.focus();
        \\equal([document.activeElement === hosts[0], hosts[0].shadowRoot.activeElement === hosts[1], at.activeElement === field], [true, true, true]);
        \\equal([hosts[0].matches(':focus'), hosts[0].matches(':focus-within')], [true, true]);
    );
}

// Text direction.

test ":dir() of an element 65,536 deep is its nearest ancestor's with a direction" {
    try page(
        \\document.body.dir = 'rtl';
        \\const b = deep(document.body);
        \\equal([b.matches(':dir(rtl)'), b.matches(':dir(ltr)')], [true, false]);
        \\document.body.dir = 'ltr';
        \\equal([b.matches(':dir(rtl)'), b.matches(':dir(ltr)')], [false, true]);
    );
}

test "the direction of a slot under dir=auto is its host's, and that host's the next one's" {
    try page(
        \\document.body.innerHTML = '<div dir=rtl></div>';
        \\let at = document.body.firstChild;
        \\for (let i = 0; i < 50; i++) {
        \\  const host = at.appendChild(document.createElement('div'));
        \\  if (i) { host.dir = 'auto'; host.appendChild(document.createElement('slot')); }
        \\  at = host.attachShadow({ mode: 'open' });
        \\}
        \\const inner = at.appendChild(document.createElement('p'));
        \\inner.dir = 'auto';
        \\inner.appendChild(document.createElement('slot'));
        \\equal([inner.matches(':dir(rtl)'), inner.matches(':dir(ltr)')], [true, false]);
        \\inner.prepend('text');
        \\equal(inner.matches(':dir(rtl)'), false);
    );
}

// Copies of a deep tree.

test "<selectedcontent> shows an option 65,536 deep" {
    try pageThen(
        \\const select = document.createElement('select');
        \\const shown = document.createElement('selectedcontent');
        \\select.appendChild(document.createElement('button')).append(shown);
        \\const option = document.createElement('option');
        \\deep(option).append('x');
        \\select.append(option);
        \\document.body.append(select);
        \\Object.assign(globalThis, { shown });
    ,
        \\equal([shown.textContent, shown.querySelectorAll('div').length, shown.querySelectorAll('div > div').length], ['x', LEVELS, LEVELS - 1]);
    );
}

test "VTTCue.getCueAsHTML() of 8,192 tags in one another" {
    try page(
        \\const made = new VTTCue(0, 1, '<b>'.repeat(FEW) + 'x').getCueAsHTML();
        \\equal([made.textContent, made.querySelectorAll('b').length, made.querySelectorAll('b > b').length], ['x', FEW, FEW - 1]);
    );
}

test "VTTCue.getCueAsHTML() keeps the order of tags beside and in one another" {
    try page(
        \\const box = document.createElement('div');
        \\box.append(new VTTCue(0, 1, 'a<b>b<i>c</i>d</b>e<u></u><v Ann>f<c.one>g</c></v>h').getCueAsHTML());
        \\equal(box.innerHTML, 'a<b>b<i>c</i>d</b>e<u></u><span title="Ann">f<span class="one">g</span></span>h');
    );
}

// Slots, frames and events.

test "assignedNodes({ flatten: true }) of 8,192 slots in one another is what is in the innermost" {
    try page(
        \\const root = document.body.appendChild(document.createElement('div')).attachShadow({ mode: 'open' });
        \\// (Each has a name of its own: among those of one name each that comes has the first of them looked for.)
        \\const first = document.createElement('slot');
        \\let bottom = first;
        \\for (let i = 1; i < FEW; i++) { bottom = bottom.appendChild(document.createElement('slot')); bottom.name = 's' + i; }
        \\const leaf = bottom.appendChild(document.createElement('i'));
        \\root.append(first);
        \\const flat = root.firstChild.assignedNodes({ flatten: true });
        \\equal([flat.length, flat[0] === leaf, root.firstChild.assignedElements({ flatten: true })[0] === leaf], [1, true, true]);
    );
}

test "assignedNodes({ flatten: true }) lists slots' nodes and slots' own children in tree order" {
    try page(
        \\const outer = document.body.appendChild(document.createElement('div'));
        \\outer.innerHTML = '<i id=a></i><i id=b slot=two></i>';
        \\const root = outer.attachShadow({ mode: 'open' });
        \\root.innerHTML = '<div><slot></slot><u id=c></u><slot name=two><s id=never></s></slot><slot name=none><s id=d></s>text<s id=e></s></slot></div>';
        \\const inner = root.firstChild.attachShadow({ mode: 'open' });
        \\inner.innerHTML = '<slot></slot>';
        \\equal(inner.firstChild.assignedNodes({ flatten: true }).map((node) => node.id || node.data), ['a', 'c', 'b', 'd', 'text', 'e']);
        \\equal(inner.firstChild.assignedElements({ flatten: true }).map((node) => node.id), ['a', 'c', 'b', 'd', 'e']);
    );
}

test "a frame 65,536 deep is one of the window's frames" {
    try page(
        \\const b = deep(document.body);
        \\const frame = b.appendChild(document.createElement('iframe'));
        \\equal([length, frames[0] === frame.contentWindow, frame.contentWindow.parent === window], [1, true, true]);
        \\document.body.lastChild.remove();
        \\equal([length, frame.contentWindow], [0, null]);
    );
}

test "an event on an element 65,536 deep reaches the document and the window" {
    try page(
        \\const b = deep(document.body);
        \\const heard = [];
        \\window.addEventListener('ping', () => heard.push('window'), true);
        \\document.body.firstChild.addEventListener('ping', () => heard.push('top'));
        \\document.addEventListener('ping', (event) => heard.push('document', event.target === b));
        \\b.dispatchEvent(new Event('ping', { bubbles: true }));
        \\equal(heard, ['window', 'top', 'document', true]);
    );
}

test "composedPath() names every target of an event 16,384 elements deep" {
    try page(
        \\const b = deep(document.body, undefined, 16384);
        \\let path = [];
        \\document.addEventListener('ping', (event) => { path = event.composedPath(); });
        \\b.dispatchEvent(new Event('ping', { bubbles: true }));
        \\equal([path.length, path[0] === b, path[16383] === document.body.firstChild, path[16386] === document, path[16387] === window], [16388, true, true, true, true]);
    );
}

// Style.

test "::selection and ::highlight() of an element 8,192 deep inherit from the body's" {
    try page(
        \\document.head.appendChild(document.createElement('style')).textContent = 'body::selection { color: rgb(1, 2, 3) } body::highlight(mark) { color: rgb(4, 5, 6) } i::selection { background-color: rgb(7, 8, 9) }';
        \\const b = deep(document.body, undefined, FEW).appendChild(document.createElement('i'));
        \\equal([getComputedStyle(b, '::selection').color, getComputedStyle(b, '::selection').backgroundColor, getComputedStyle(b, '::highlight(mark)').color], ['rgb(1, 2, 3)', 'rgb(7, 8, 9)', 'rgb(4, 5, 6)']);
    );
}

test "style sheets 300 elements deep apply in the order of the tree, whichever came first" {
    try page(
        \\const seen = document.body.appendChild(document.createElement('p'));
        \\const first = deep(document.body, undefined, 300);
        \\const second = deep(document.body, undefined, 300);
        \\const sheet = (color) => { const style = document.createElement('style'); style.textContent = 'p { color: ' + color + ' }'; return style; };
        \\second.append(sheet('rgb(1, 2, 3)'));
        \\first.append(sheet('rgb(4, 5, 6)'));
        \\equal(getComputedStyle(seen).color, 'rgb(1, 2, 3)');
        \\second.parentNode.append(sheet('rgb(7, 8, 9)'));
        \\second.parentNode.parentNode.prepend(sheet('rgb(9, 9, 9)'));
        \\equal(getComputedStyle(seen).color, 'rgb(7, 8, 9)');
        \\equal(Array.from(document.styleSheets, (sheet) => sheet.cssRules[0].style.color), ['rgb(4, 5, 6)', 'rgb(9, 9, 9)', 'rgb(1, 2, 3)', 'rgb(7, 8, 9)']);
    );
}

test "Tab follows reading-flow through a hundred elements with display: contents" {
    try native(
        \\document.head.appendChild(document.createElement('style')).textContent = '.flow { display: flex; reading-flow: flex-visual } .none { display: contents }';
        \\const flow = document.body.appendChild(document.createElement('div'));
        \\flow.className = 'flow';
        \\const b = deep(flow, () => { const none = document.createElement('div'); none.className = 'none'; return none; }, 100);
        \\b.innerHTML = '<button id=second style="order: 2">2</button><button id=first style="order: 1">1</button>';
    , struct {
        fn exercise(document: *Instance) anyerror!void {
            for ([_][]const u8{ "first", "second" }) |id| {
                html.focus.navigateSequentially(document, .forward);
                const focused = (try interfaces.Document.get_activeElement(document)) orelse return error.NothingFocused;
                try testing.expectEqualStrings(id, dom.accessibility.attribute(focused, "id") orelse "");
            }
        }
    }.exercise);
}

test "an element a thousand levels under one with the hidden attribute is not being rendered" {
    try native("deep(document.body, undefined, 1000);", struct {
        fn exercise(document: *Instance) anyerror!void {
            const body = try bodyOf(document);
            const bottom = try bottomOf(body);
            try testing.expect(html.embedded_content.isBeingRendered(bottom));
            try interfaces.HTMLElement.set_hidden(body, .{ .boolean = true });
            try testing.expect(!html.embedded_content.isBeingRendered(bottom));
        }
    }.exercise);
}

// Accessibility.

fn notFocusable(_: *Instance) bool {
    return false;
}

test "a button's accessible name takes the text within 256 levels of it, of a page of any depth" {
    try native(
        \\const button = document.body.appendChild(document.createElement('button'));
        \\const b = deep(button, () => document.createElement('span'));
        \\b.append('far');
        \\let at = button;
        \\for (let i = 0; i < 200; i++) at = at.firstChild;
        \\at.append(' near');
    , struct {
        fn exercise(document: *Instance) anyerror!void {
            const button = (dom.instance_bridge.getNodeBase(try bodyOf(document)) orelse return error.NoNode).firstChild().?.registeredInstance().?;
            const name = try dom.accessibility.computedName(testing.allocator, button, .{ .is_focusable = &notFocusable });
            defer testing.allocator.free(name);
            try testing.expectEqualStrings("near", name);
        }
    }.exercise);
}

test "the accessibility tree of a page 65,536 deep has the nodes within 1,024 levels" {
    try native(
        \\const b = deep(document.body);
        \\b.append('far');
        \\let at = document.body;
        \\for (let i = 0; i < 1000; i++) at = at.firstChild;
        \\at.prepend('near');
    , struct {
        fn exercise(document: *Instance) anyerror!void {
            var arena: std.heap.ArenaAllocator = .init(testing.allocator);
            defer arena.deinit();
            var tree = try dom.accessibility_tree.Tree.build(arena.allocator(), document, html.accessibility_host.options);
            defer tree.deinit();
            const body = try bodyOf(document);
            try testing.expect(tree.indexOf(body) != null);
            var at = dom.instance_bridge.getNodeBase(body).?;
            for (0..1000) |_| at = at.firstChild().?;
            try testing.expect(tree.indexOf(at.firstChild().?.registeredInstance().?) != null);
            try testing.expectEqual(@as(?dom.accessibility_tree.Index, null), tree.indexOf(try bottomOf(body)));
        }
    }.exercise);
}

// The editing commands' questions of a tree.

test "a node 65,536 levels under an editing host is editable" {
    try native("document.body.contentEditable = 'true'; deep(document.body).append('text');", struct {
        fn exercise(document: *Instance) anyerror!void {
            const body = try bodyOf(document);
            const text = try bottomOf(body);
            try testing.expect(try common.isEditable(text));
            try testing.expectEqual(@as(?*Instance, body), try common.editingHostOf(text));
            try interfaces.HTMLElement.set_contentEditable(body, .initInterned("false"));
            try testing.expect(!try common.isEditable(text));
        }
    }.exercise);
}

// Each node a command asks about reads the style of its ancestors, so a command costs the square of the depth: these are the
// answers of the loops, at a depth of 64.

test "a line's text and breaks are found in 64 inline elements in one another" {
    try native(
        \\const line = document.body.appendChild(document.createElement('div'));
        \\deep(line, () => document.createElement('span'), 64);
    , struct {
        fn exercise(document: *Instance) anyerror!void {
            const line = (dom.instance_bridge.getNodeBase(try bodyOf(document)) orelse return error.NoNode).firstChild().?;
            const top = line.firstChild().?.registeredInstance().?;
            const bottom = try bottomOf(top);
            // Nothing in it: no part of a line.
            try testing.expect(try common.isInvisible(top));
            try testing.expect(!try common.isCollapsedBlockProp(top));
            // A line break alone in the line holds the line open.
            const line_break = (try interfaces.Document.call_createElement(document, .initInterned("br"), .notPassed()));
            _ = try interfaces.Node.call_appendChild(bottom, line_break);
            try testing.expect(try common.isVisible(top));
            try testing.expect(try common.isCollapsedBlockProp(top));
            // With text beside it the line is there without it.
            const text = try interfaces.Document.call_createTextNode(document, .initInterned("text"));
            _ = try interfaces.Node.call_insertBefore(bottom, text, line_break);
            try testing.expect(try common.isVisible(top));
            try testing.expect(!try common.isCollapsedBlockProp(top));
        }
    }.exercise);
}

test "a walk that passes over a node leaves out what is under it, its shadow tree too, and nothing else" {
    try native(
        \\const grow = (parent, depth) => {
        \\  for (let i = 0; i < 3; i++) {
        \\    const child = parent.appendChild(document.createElement('div'));
        \\    if (depth === 0) continue;
        \\    if (i !== 1) grow(child.attachShadow({ mode: 'open' }), depth - 1);
        \\    if (i !== 0) grow(child, depth - 1);
        \\  }
        \\};
        \\grow(document.body, 3);
    , struct {
        const Seen = struct { node: *dom.NodeBase, in_shadow: bool };

        fn walkBut(from: *dom.NodeBase, over: ?*dom.NodeBase, out: *std.ArrayList(Seen)) !void {
            var walk = dom.tree_helpers.ShadowIncludingWalk.init(from);
            while (walk.next()) |node| {
                try out.append(testing.allocator, .{ .node = node, .in_shadow = walk.in_shadow });
                if (node == over) walk.passOver(node);
            }
            try testing.expectEqual(0, walk.shadows);
        }

        fn exercise(document: *Instance) anyerror!void {
            const body = dom.instance_bridge.getNodeBase(try bodyOf(document)).?;
            var all: std.ArrayList(Seen) = .empty;
            defer all.deinit(testing.allocator);
            try walkBut(body, null, &all);
            try testing.expect(all.items.len > 200);
            for (all.items, 0..) |seen, i| {
                var under: std.ArrayList(Seen) = .empty;
                defer under.deinit(testing.allocator);
                try walkBut(seen.node, null, &under);
                var left: std.ArrayList(Seen) = .empty;
                defer left.deinit(testing.allocator);
                try walkBut(body, seen.node, &left);
                try testing.expectEqualSlices(Seen, all.items[0 .. i + 1], left.items[0 .. i + 1]);
                try testing.expectEqualSlices(Seen, all.items[i + under.items.len ..], left.items[i + 1 ..]);
            }
        }
    }.exercise);
}
