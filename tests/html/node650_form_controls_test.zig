//! A button and a select are made and freed the short way (GitHub #650), as an element with no state of its own is: theirs
//! is a block made when something first asks for it (dom.plain_teardown.Level.nothing_until_made).
//!
//! What this file pins:
//! - whatever script gives such a control sends it through its whole teardown: its validity, its labels, a message, a command
//!   target or a select's lists are in that block, a popover target in its rare data;
//! - one whose activation behaviour runs is held by the dispatch, and goes after it;
//! - its form owner and the labels that point at it are found in the tree, at each reading. Nothing of either is kept at the
//!   control, so neither teardown has anything to end: freed the short way, it is in no `form.elements` and no
//!   `label.control` names it, and no later control has the form a parser gave it.
//! That every kind freed the short way leaves every book as it was: tests/html/node650_dead_wrappers_test.zig.
const h = @import("refcount_holders_helpers.zig");
const std = h.std;
const testing = h.testing;
const dom = h.dom;
const runtime = h.runtime;
const engine = h.engine;
const interfaces = @import("interfaces");
const give_up = @import("give_up");

const plain_teardown = dom.plain_teardown;
const Word = plain_teardown.Word;
const NodeBase = dom.NodeBase;

fn booksOf(page: h.Page) runtime.gc.DeferredTeardown.Books {
    return page.browser.agent_host.deferred_teardown.books;
}

/// Every collection's dead wrappers let go of, and what that left freed.
fn settle(page: h.Page) !void {
    try page.collect();
    const deadline = give_up.Deadline.default();
    while (true) {
        _ = try page.browser.runEventLoopBlocking(20);
        if (page.browser.agent_host.deferred_teardown.isEmpty()) return;
        if (deadline.expired()) return error.TestConditionNeverCame;
    }
}

const Marked = struct {
    /// What script does to `node`, a control nothing was done to; `also` keeps what it needs.
    change: []const u8,
    /// What sends it through its whole teardown once its wrapper is gone; null for nothing.
    word: ?Word,
};

const of_a_button = [_]Marked{
    .{ .change = "", .word = null },
    .{ .change = "node.textContent; node.disabled; node.form; node.type; node.popoverTargetElement; node.commandForElement; node.checkValidity()", .word = null },
    .{ .change = "node.type = 'reset'; node.name = 'n'; node.value = 'v'", .word = null },
    .{ .change = "node.setAttribute('commandfor', 'elsewhere'); node.setAttribute('popovertarget', 'elsewhere')", .word = null },
    .{ .change = "node.validity", .word = .object },
    .{ .change = "node.validationMessage", .word = .object },
    .{ .change = "node.setCustomValidity('no')", .word = .object },
    // A list with no instance, whose hold is spent (GitHub #963).
    .{ .change = "node.labels", .word = null },
    .{ .change = "globalThis.also = document.createElement('dialog'); node.commandForElement = also", .word = .object },
    .{ .change = "globalThis.also = document.createElement('div'); node.popoverTargetElement = also", .word = .rare },
};

const of_a_select = [_]Marked{
    .{ .change = "", .word = null },
    .{ .change = "node.name = 'n'; node.disabled = true; node.form", .word = null },
    .{ .change = "node.validity", .word = .object },
    .{ .change = "node.setCustomValidity('no')", .word = .object },
    // A list with no instance, whose hold is spent (GitHub #963).
    .{ .change = "node.labels", .word = null },
    .{ .change = "node.options", .word = .object },
    .{ .change = "node.selectedOptions", .word = .object },
    // The stamp of its insertion.
    .{ .change = "document.body.appendChild(node).remove()", .word = .object },
};

fn whatSendsItTheLongWay() !void {
    const page = try h.Page.open();
    defer page.close();
    inline for (.{ "button", "select" }, .{ &of_a_button, &of_a_select }) |name, cases| for (cases) |case| {
        errdefer std.debug.print("a {s}, after: {s}\n", .{ name, case.change });
        var source: [512]u8 = undefined;
        try page.run(try std.fmt.bufPrint(&source, "globalThis.node = document.createElement('{s}'); {s};", .{ name, case.change }));
        const node = try page.node("node");
        // Counted, so that it outlives its wrapper.
        dom.refcount.holderRef(node);
        try page.run("globalThis.node = null;");
        try page.collect();
        try testing.expect(node.wrapper.isEmpty());
        var words = plain_teardown.refusedBy(node);
        words.remove(.counts);
        const expected: plain_teardown.Words = if (case.word) |word| .initOne(word) else .empty;
        try testing.expectEqual(expected, words);
        const before = booksOf(page);
        dom.refcount.holderDeref(node);
        try page.run("globalThis.also = null;");
        try settle(page);
        // With what it was given: a dialog, a div.
        const freed_plain = booksOf(page).freed_plain - before.freed_plain;
        if (case.word == null) try testing.expectEqual(@as(u64, 1), freed_plain);
    };
}

test "node650: what script gives a button or a select sends it through its whole teardown, and what it only asks does not" {
    try h.onFreshThread(whatSendsItTheLongWay);
}

/// What the page's `probe()` finds of one node.
const Probe = struct {
    node: *const NodeBase,
    generation: u64,
    calls: usize = 0,
    stood: bool = false,
    wrapped: bool = false,
    words: plain_teardown.Words = .empty,

    fn steps(data: ?*anyopaque, _: []const runtime.JSValue) runtime.EngineError!runtime.JSValue {
        const self: *Probe = @ptrCast(@alignCast(data.?));
        self.calls += 1;
        self.stood = if (self.node.registeredInstance()) |instance| runtime.SlabAllocator.generationOf(instance) == self.generation else false;
        if (!self.stood) return .undefined;
        self.wrapped = !self.node.wrapper.isEmpty();
        self.words = plain_teardown.refusedBy(self.node);
        return .undefined;
    }
};

const Click = struct {
    button: *runtime.Instance,
    failure: ?anyerror = null,

    fn run(data: ?*anyopaque) void {
        const self: *Click = @ptrCast(@alignCast(data.?));
        interfaces.HTMLElement.call_click(self.button) catch |err| {
            self.failure = err;
        };
    }
};

fn whileItsActivationRuns() !void {
    const page = try h.Page.open();
    defer page.close();
    // No script ever has the button. Its form drops it while the button's activation behaviour resets the form.
    try page.run(
        \\globalThis.form = document.createElement('form');
        \\form.innerHTML = '<button type="reset"></button>';
        \\form.addEventListener('reset', () => { form.textContent = ''; TestUtils.gc(); probe(); });
    );
    try settle(page);
    const button = (try page.node("form")).firstChild() orelse return error.NoButton;
    try testing.expect(button.wrapper.isEmpty());
    var probe: Probe = .{ .node = button, .generation = runtime.SlabAllocator.generationOf(button.instance()) };
    const realm = page.browser.getRealm() orelse return error.NoRealm;
    var callback: engine.BuiltinFunction = .{ .steps = Probe.steps, .data = &probe };
    try engine.defineBuiltinFunction(realm, "probe", 0, &callback);

    const live = dom.instance_bridge.entryCount(page.browser.scope);
    var click: Click = .{ .button = button.instance() };
    try engine.runInRealm(realm, Click.run, &click);
    if (click.failure) |err| return err;
    try testing.expectEqual(@as(usize, 1), probe.calls);
    try testing.expect(probe.stood);
    try testing.expect(probe.words.contains(.counts));
    try settle(page);
    try testing.expectEqual(live - 1, dom.instance_bridge.entryCount(page.browser.scope));
}

test "node650: a button whose activation behaviour runs is held by the dispatch, and goes after it" {
    try h.onFreshThread(whileItsActivationRuns);
}

fn ownersAndLabelsAreInTheTree() !void {
    const page = try h.Page.open();
    defer page.close();
    try page.run(
        \\document.body.innerHTML = '<form id="f"><button id="b" name="n"></button></form><label id="l" for="b"></label><label id="around"><button id="c"></button></label>';
        \\// Script has neither button: in a tree it reaches, the wrapper of one it had stays (dom.wrapper_tracing).
        \\if (f.elements.length !== 1) throw new Error('before');
    );
    try settle(page);
    for ([_][]const u8{ "f", "around" }) |parent| {
        const button = (try page.node(parent)).firstChild() orelse return error.NoButton;
        errdefer std.debug.print("in {s}\n", .{parent});
        try testing.expect(button.wrapper.isEmpty());
        try testing.expectEqual(plain_teardown.Words.empty, plain_teardown.refusedBy(button));
    }
    const before = booksOf(page);
    try page.run("f.textContent = ''; around.textContent = '';");
    try settle(page);
    const after = booksOf(page);
    try testing.expectEqual(@as(u64, 2), after.freed_nodes - before.freed_nodes);
    try testing.expectEqual(@as(u64, 2), after.freed_plain - before.freed_plain);
    try page.run(
        \\if (f.elements.length !== 0 || f.elements.n !== undefined || l.control !== null || around.control !== null) throw new Error('they are gone');
        \\const next = document.createElement('button');
        \\if (next.form !== null || next.labels.length !== 0) throw new Error('a new one has neither');
        \\next.id = 'b'; next.name = 'n'; f.appendChild(next);
        \\if (f.elements.length !== 1 || f.elements.n !== next || l.control !== next || next.labels[0] !== l || next.form !== f) throw new Error('the next one has both');
    );
}

test "node650: a button's form owner and labels are found in the tree: freed the short way, it is in neither" {
    try h.onFreshThread(ownersAndLabelsAreInTheTree);
}

fn theParsersOwnFormGoes() !void {
    const page = try h.Page.open();
    defer page.close();
    // In a table a form takes no children: the parser gives the button its form ("create an element for a token" step 15).
    try page.run(
        \\document.open();
        \\document.write('<table><form id="f"><tr><td id="cell"><button></button></td></tr></form></table>');
        \\document.close();
        \\// It is listed by the form it was given, which it is not in; script never has it.
        \\if (f.elements.length !== 1 || f.contains(cell)) throw new Error('not the form of the parser');
    );
    try settle(page);
    const button = (try page.node("cell")).firstChild() orelse return error.NoButton;
    try testing.expect(button.wrapper.isEmpty());
    try testing.expectEqual(plain_teardown.Words.empty, plain_teardown.refusedBy(button));
    const before = booksOf(page);
    try page.run("cell.textContent = '';");
    try settle(page);
    try testing.expectEqual(before.freed_plain + 1, booksOf(page).freed_plain);
    // Whichever storage a later one is made in, in the same cell too.
    try page.run(
        \\if (f.elements.length !== 0) throw new Error('still listed');
        \\for (let i = 0; i < 400; i++) {
        \\  const next = document.createElement('button');
        \\  if (next.form !== null) throw new Error('made with a form: ' + i);
        \\  cell.appendChild(next);
        \\  if (next.form !== null) throw new Error('given a form by the cell: ' + i);
        \\  if (i % 100 === 99) cell.textContent = '';
        \\}
    );
}

test "node650: no control made after it has the form the parser gave a button that is gone" {
    try h.onFreshThread(theParsersOwnFormGoes);
}
