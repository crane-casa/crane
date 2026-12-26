//! Lane sel667 (GitHub #667, [ruling sel667-25]): every write that changes a
//! computed style moves the stamp a proven style read stands on.
//!
//! A lone style read of an unchanged document answers from the element's
//! cached style with no walk (engine.ReadProof). It may do so only while the
//! stamp of the inputs (engine.ProofStamp) holds, so a write that changes a
//! style and moves no field of the stamp is a wrong answer. Each row below
//! is one such write: the element is read until a read is proven, the write
//! is made, and the next read must
//! - give the new value, and
//! - find exactly the fields the row names moved. A write whose own move is
//!   left out fails its row, even where another write in the same turn moved
//!   something else.
//! `dom_version` leaves out the changes that no style reads (GitHub #1148):
//! an attribute of a style element, which has no style of its own, is one, and
//! what it does to the sheet moves another field.
//! `style_serial` is not compared: it moves whenever any style of the realm
//! is resolved, so it would hide a write that moves nothing of its own (its
//! own row is the last test's).
//! That the stamp compares each of its fields is a test beside it, in
//! engine.zig. sel667_proven_read_test.zig holds the answers of longer
//! sequences, and adoption; Debug builds check every proven read against a
//! full one.

const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const browser_mod = @import("browser");
const settle = @import("loop_settle.zig").settle;
const Browser = browser_mod.Browser;
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");

const ProofStamp = dom.style.engine.ProofStamp;

const base_url = "https://sel667-stamp.test/page.html";

/// The media query list gives the document's style engine its Rare state,
/// where the proof lives.
const prelude = "<!doctype html><head><script>window.mql = matchMedia('all');" ++
    "window.$ = (id) => document.getElementById(id);" ++
    "window.probe = (id, name) => getComputedStyle($(id))[name];</script><style>";

/// One write.
const Row = struct {
    /// The element read, and the property.
    id: []const u8,
    property: []const u8 = "color",
    before: []const u8,
    write: []const u8,
    after: []const u8,
    /// The stamp's fields it moves, `movedFields`' names in its order.
    moves: []const u8,
};

const Page = struct {
    browser: *Browser,

    fn open(comptime sheet: []const u8, comptime body: []const u8) !Page {
        const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
        errdefer browser.deinit();
        try browser.navigateWithOptions(base_url, .window, .{ .skip_load = true });
        const context = browser.current_context orelse return error.NoContext;
        try context.loadHTML(prelude ++ sheet ++ "</style></head><body>" ++ body ++ "</body>", .{ .base_url = base_url });
        return .{ .browser = browser };
    }

    fn close(self: *Page) void {
        self.browser.deinit();
    }

    fn document(self: *Page) *runtime.Instance {
        return self.browser.current_context.?.document_instance.?;
    }

    fn rare(self: *Page) !*dom.style.engine.StyleEngine.Rare {
        const engine = dom.style.engine.engineOf(self.document()) orelse return error.NoStyleEngine;
        return engine.rare orelse error.NoRareState;
    }

    fn element(self: *Page, id: []const u8) !*runtime.Instance {
        return (try interfaces.Document.call_getElementById(self.document(), runtime.DOMString.initInterned(id))) orelse error.NoElement;
    }

    fn eval(self: *Page, source: []const u8) ![]u8 {
        const context = self.browser.current_context orelse return error.NoContext;
        return context.evaluateScriptToString(source, testing.allocator);
    }

    fn run(self: *Page, source: []const u8) !void {
        const text = try self.eval(source);
        testing.allocator.free(text);
    }

    fn read(self: *Page, id: []const u8, property: []const u8) ![]u8 {
        const source = try std.fmt.allocPrint(testing.allocator, "probe('{s}', '{s}')", .{ id, property });
        defer testing.allocator.free(source);
        return self.eval(source);
    }

    /// The stamp the last lone read saw.
    fn stamp(self: *Page) !ProofStamp {
        return ((try self.rare()).read_proof orelse return error.NoStamp).stamp orelse error.NoStamp;
    }

    /// Reads `id` until a read is proven - so the next read takes the cached
    /// style if the write below moves nothing - and returns the stamp.
    fn prove(self: *Page, id: []const u8, property: []const u8, expected: []const u8) !ProofStamp {
        var proven: usize = 0;
        for (0..4) |_| {
            proven = if (builtin.mode == .debug) (try self.rare()).proven_reads else 0;
            const text = try self.read(id, property);
            defer testing.allocator.free(text);
            if (std.mem.eql(u8, text, expected)) continue;
            std.debug.print("before the write, #{s} {s} read '{s}', not '{s}'\n", .{ id, property, text, expected });
            return error.OtherValue;
        }
        if (builtin.mode == .debug) if ((try self.rare()).proven_reads == proven) {
            std.debug.print("#{s} {s}: the fourth read was not proven\n", .{ id, property });
            return error.NotProven;
        };
        return self.stamp();
    }

    /// After the write: one read, its answer, and the fields that moved
    /// since `was`.
    fn expectMoved(self: *Page, was: ProofStamp, id: []const u8, property: []const u8, after: []const u8, moves: []const u8) !void {
        const text = try self.read(id, property);
        defer testing.allocator.free(text);
        var buffer: [512]u8 = undefined;
        const moved = movedFields(&buffer, was, try self.stamp());
        if (std.mem.eql(u8, text, after) and std.mem.eql(u8, moved, moves)) return;
        // One line a row: a run names every write that fails.
        std.debug.print("#{s} {s}: read '{s}', expected '{s}'; moved '{s}', expected '{s}'\n", .{ id, property, text, after, moved, moves });
        return error.OtherMoves;
    }

    /// Every row runs, so one run names every write that fails.
    fn expectRows(self: *Page, rows: []const Row) !void {
        var failed: usize = 0;
        for (rows) |row| self.expectRow(row) catch |err| switch (err) {
            error.OtherValue, error.NotProven, error.OtherMoves => {
                std.debug.print("  the write: {s}\n", .{row.write});
                failed += 1;
            },
            else => return err,
        };
        try testing.expectEqual(@as(usize, 0), failed);
    }

    fn expectRow(self: *Page, row: Row) !void {
        const was = try self.prove(row.id, row.property, row.before);
        try self.run(row.write);
        try self.expectMoved(was, row.id, row.property, row.after, row.moves);
    }
};

/// The names of the fields that differ, space-separated; `style_serial` is
/// left out (the file's head).
fn movedFields(buffer: []u8, a: ProofStamp, b: ProofStamp) []const u8 {
    var w: std.Io.Writer = .fixed(buffer);
    const differ = [_]struct { []const u8, bool }{
        .{ "dom_version", a.dom_version != b.dom_version },
        .{ "tree_version", a.key.tree_version != b.key.tree_version },
        .{ "generation", a.key.generation != b.key.generation },
        .{ "slot_version", a.key.slot_version != b.key.slot_version },
        .{ "singletons", !std.mem.eql(u64, &a.key.singletons, &b.key.singletons) },
        .{ "focused", a.focused != b.focused },
        .{ "focus_matches", a.focus_matches != b.focus_matches },
        .{ "state_changes", a.state_changes != b.state_changes },
        .{ "rules_epoch", a.rules_epoch != b.rules_epoch },
        .{ "values_revision", a.values_revision != b.values_revision },
        .{ "animations", a.animations != b.animations },
    };
    for (differ) |field| if (field[1]) {
        w.print("{s}{s}", .{ if (w.end == 0) "" else " ", field[0] }) catch unreachable;
    };
    return w.buffered();
}

const red = "rgb(1, 1, 1)";
const blue = "rgb(2, 2, 2)";

test "a write to the DOM moves the stamp: inline style, class, attribute, id, tree, text, font size, a container's style" {
    var p = try Page.open(
        "span, i, b { color: rgb(1, 1, 1) } .on { color: rgb(2, 2, 2) } .up #r3 { color: rgb(2, 2, 2) } [data-x='1'] #r4 { color: rgb(2, 2, 2) }" ++
            "#r5b { color: rgb(2, 2, 2) } #r6:not(:first-child) { color: rgb(2, 2, 2) } #r7:empty { color: rgb(2, 2, 2) } #r8 { margin-left: 2em } #r9 { margin-left: 2rem }" ++
            "@container style(--k: 1) { #r10 { color: rgb(2, 2, 2) } } #a17 { container-type: inline-size; width: 1000px } @container (max-width: 500px) { #r17 { color: rgb(2, 2, 2) } } #a11:has(.x) #r11 { color: rgb(2, 2, 2) } #r12:lang(tr) { color: rgb(2, 2, 2) }" ++
            "#r13:dir(rtl) { color: rgb(2, 2, 2) } #b14 i { color: rgb(2, 2, 2) } #a15 { font-size: 10px } input:disabled + #r16 { color: rgb(2, 2, 2) }",
        "<span id=r1></span><span id=r2></span><div id=a3><span id=r3></span></div><div id=a4><span id=r4></span></div>" ++
            "<span class=r5 id=r5></span><div id=a6><span id=r6></span></div><span id=r7>t</span><div id=a8 style='font-size: 10px'><span id=r8></span></div><span id=r9></span>" ++
            "<div id=a10 style='--k: 0'><span id=r10></span></div><div id=a11><i id=x11></i><span id=r11></span></div><div id=a12><span id=r12></span></div>" ++
            "<div id=a13><span id=r13></span></div><div id=a14><i id=r14></i></div><div id=b14></div><div id=a15><span id=r15></span></div>" ++
            "<fieldset id=f16><input id=i16><b id=r16></b></fieldset><div id=a17><span id=r17></span></div>",
    );
    defer p.close();
    try p.expectRows(&.{
        .{ .id = "r1", .before = red, .write = "$('r1').style.color = 'rgb(2, 2, 2)'", .after = blue, .moves = "dom_version" },
        .{ .id = "r1", .before = blue, .write = "$('r1').style.setProperty('color', 'rgb(1, 1, 1)', 'important')", .after = red, .moves = "dom_version" },
        .{ .id = "r2", .before = red, .write = "$('r2').className = 'on'", .after = blue, .moves = "dom_version" },
        .{ .id = "r3", .before = red, .write = "$('a3').classList.add('up')", .after = blue, .moves = "dom_version" },
        .{ .id = "r4", .before = red, .write = "$('a4').dataset.x = '1'", .after = blue, .moves = "dom_version" },
        .{ .id = "r6", .before = red, .write = "$('a6').prepend(document.createElement('u'))", .after = blue, .moves = "dom_version" },
        .{ .id = "r6", .before = blue, .write = "$('a6').firstChild.remove()", .after = red, .moves = "dom_version" },
        // An empty text is nothing to :empty (GitHub #850).
        .{ .id = "r7", .before = red, .write = "$('r7').firstChild.data = ''", .after = blue, .moves = "dom_version" },
        .{ .id = "r7", .before = blue, .write = "$('r7').firstChild.data = 't'", .after = red, .moves = "dom_version" },
        .{ .id = "r7", .before = red, .write = "$('r7').firstChild.remove()", .after = blue, .moves = "dom_version" },
        .{ .id = "r8", .property = "marginLeft", .before = "20px", .write = "$('a8').style.fontSize = '20px'", .after = "40px", .moves = "dom_version" },
        .{ .id = "r9", .property = "marginLeft", .before = "32px", .write = "document.documentElement.style.fontSize = '10px'", .after = "20px", .moves = "dom_version" },
        .{ .id = "r10", .before = red, .write = "$('a10').style.setProperty('--k', '1')", .after = blue, .moves = "dom_version" },
        .{ .id = "r11", .before = red, .write = "$('x11').className = 'x'", .after = blue, .moves = "dom_version" },
        .{ .id = "r12", .before = red, .write = "$('a12').lang = 'tr'", .after = blue, .moves = "dom_version" },
        .{ .id = "r13", .before = red, .write = "$('a13').dir = 'rtl'", .after = blue, .moves = "dom_version" },
        .{ .id = "r14", .before = red, .write = "$('b14').appendChild($('r14'))", .after = blue, .moves = "dom_version" },
        .{ .id = "r16", .before = red, .write = "$('f16').disabled = true", .after = blue, .moves = "dom_version" },
        // A container's size: the layout that the read asks for says it, and
        // what is in the container is told as of a state (GitHub #1046).
        .{ .id = "r17", .before = red, .write = "$('a17').style.width = '400px'", .after = blue, .moves = "dom_version state_changes" },
        // The id last: the row's element is found by it.
        .{ .id = "r15", .property = "fontSize", .before = "10px", .write = "$('a15').id = 'z15'", .after = "10px", .moves = "dom_version" },
    });
}

test "a write to an element's state moves the stamp: focus, target, form controls, custom states, dialogs and popovers, hover and active" {
    var p = try Page.open(
        "span, i, b, input, x-s, x-d { color: rgb(1, 1, 1) } #r1:focus { color: rgb(2, 2, 2) } #a2:focus-within #r2 { color: rgb(2, 2, 2) } #r3:target { color: rgb(2, 2, 2) }" ++
            "#c4:checked + #r4 { color: rgb(2, 2, 2) } #c5:indeterminate + #r5 { color: rgb(2, 2, 2) } #c6:invalid + #r6 { color: rgb(2, 2, 2) } #c7:placeholder-shown + #r7 { color: rgb(2, 2, 2) }" ++
            "#r8:state(s) { color: rgb(2, 2, 2) } x-d:defined { color: rgb(2, 2, 2) } #d10:modal { color: rgb(2, 2, 2) } #d10 { color: rgb(1, 1, 1) } #p11:popover-open { color: rgb(2, 2, 2) } #p11 { color: rgb(1, 1, 1) }" ++
            "#r12:read-write { color: rgb(2, 2, 2) } #v13:muted + #r13 { color: rgb(2, 2, 2) } #r14:hover { color: rgb(2, 2, 2) } #a15:active #r15 { color: rgb(2, 2, 2) } #s16:has(option:checked:last-child) + #r16 { color: rgb(2, 2, 2) }" ++
            "#r17:focus-visible { color: rgb(2, 2, 2) }",
        "<span id=r1 tabindex=0></span><div id=a2><input id=i2><span id=r2></span></div><span id=r3></span><input type=checkbox id=c4><span id=r4></span>" ++
            "<input type=checkbox id=c5><span id=r5></span><input id=c6 required><span id=r6></span><input id=c7 placeholder=p><span id=r7></span><x-s id=r8></x-s><x-d id=r9></x-d>" ++
            "<dialog id=d10></dialog><div id=p11 popover></div><span id=r12></span><video id=v13></video><span id=r13></span><span id=r14>h</span><div id=a15><span id=r15>a</span></div>" ++
            "<select id=s16><option>a</option><option>b</option></select><span id=r16></span><span id=r17 tabindex=0></span>",
    );
    defer p.close();
    try p.run("customElements.define('x-s', class extends HTMLElement { constructor() { super(); window.internals = this.attachInternals(); } })");
    // The page is laid out: focus() and a fragment lay it out, to bring an element into view (GitHub #1019, #1020), and from then on what a state
    // reaches is told to the layout, where its rules set more than what is painted: `state_changes` counts that, and each element that a state goes to.
    try p.run("document.body.offsetHeight");
    try p.expectRows(&.{
        .{ .id = "r1", .before = red, .write = "$('r1').focus()", .after = blue, .moves = "singletons focused focus_matches state_changes" },
        .{ .id = "r1", .before = blue, .write = "$('r1').blur()", .after = red, .moves = "singletons focused focus_matches state_changes" },
        .{ .id = "r2", .before = red, .write = "$('i2').focus()", .after = blue, .moves = "singletons focused focus_matches state_changes" },
        .{ .id = "r17", .before = red, .write = "$('r17').focus({ focusVisible: true })", .after = blue, .moves = "singletons focused state_changes" },
        // The fragment's element cannot have the focus, so nothing has it from then on (GitHub #1019).
        .{ .id = "r3", .before = red, .write = "location.hash = '#r3'", .after = blue, .moves = "singletons focused focus_matches state_changes" },
        .{ .id = "r4", .before = red, .write = "$('c4').checked = true", .after = blue, .moves = "state_changes" },
        .{ .id = "r5", .before = red, .write = "$('c5').indeterminate = true", .after = blue, .moves = "state_changes" },
        .{ .id = "r6", .before = blue, .write = "$('c6').value = 'v'", .after = red, .moves = "state_changes" },
        .{ .id = "r7", .before = blue, .write = "$('c7').value = 'v'", .after = red, .moves = "state_changes" },
        .{ .id = "r8", .before = red, .write = "internals.states.add('s')", .after = blue, .moves = "state_changes" },
        .{ .id = "r9", .before = red, .write = "customElements.define('x-d', class extends HTMLElement {})", .after = blue, .moves = "state_changes" },
        .{ .id = "d10", .before = red, .write = "$('r17').focus(); $('d10').showModal()", .after = blue, .moves = "dom_version generation singletons focused focus_matches state_changes" },
        .{ .id = "d10", .before = blue, .write = "$('d10').close()", .after = red, .moves = "dom_version generation singletons focused state_changes" },
        .{ .id = "p11", .before = red, .write = "$('p11').showPopover()", .after = blue, .moves = "generation state_changes" },
        .{ .id = "p11", .before = blue, .write = "$('p11').hidePopover()", .after = red, .moves = "generation state_changes" },
        .{ .id = "r13", .before = red, .write = "$('v13').muted = true", .after = blue, .moves = "state_changes" },
        .{ .id = "r16", .before = red, .write = "$('s16').selectedIndex = 1", .after = blue, .moves = "state_changes" },
        .{ .id = "r12", .before = red, .write = "document.designMode = 'on'", .after = blue, .moves = "generation singletons state_changes" },
        .{ .id = "r12", .before = blue, .write = "document.designMode = 'off'", .after = red, .moves = "generation singletons state_changes" },
    });
    // :hover and :active, from the host's input. The press moves the focus
    // too, off the element that has it: none does here.
    try p.run("document.activeElement.blur()");
    var pointer = html.user_input.Pointer{};
    const hover = try p.prove("r14", "color", red);
    html.user_input.pointerMove(&pointer, try p.element("r14"), .{});
    try p.expectMoved(hover, "r14", "color", blue, "singletons state_changes");
    html.user_input.pointerMove(&pointer, try p.element("r15"), .{});
    const active = try p.prove("r15", "color", red);
    html.user_input.pointerDown(&pointer, 0, .{});
    // The press is the last input, which :focus-visible reads of an element that has the focus: none has.
    try p.expectMoved(active, "r15", "color", blue, "singletons state_changes");
    const released = try p.prove("r15", "color", blue);
    html.user_input.pointerUp(&pointer, 0, .{});
    try p.expectMoved(released, "r15", "color", red, "singletons state_changes");
}

test "a write to a sheet moves the stamp: rules, their declarations, selectors and media, disabled, a style element's text, adopted sheets, registered properties" {
    var p = try Page.open(
        "span { color: rgb(1, 1, 1) } #r2 { color: rgb(2, 2, 2) } #r3 { color: rgb(1, 1, 1) } .r4 { color: rgb(2, 2, 2) } @media print { #r5 { color: rgb(2, 2, 2) } }" ++
            "#r11 { color: var(--p11, rgb(1, 1, 1)) } #r12 { margin-left: var(--p12, 1px) }",
        "<style id=s6>#r6 { color: rgb(2, 2, 2) }</style><style id=s7></style><style id=s13 media=print>#r13 { color: rgb(2, 2, 2) }</style>" ++
            "<span id=r1></span><span id=r2></span><span id=r3></span><span id=r4></span><span id=r5></span><span id=r6></span><span id=r7></span>" ++
            "<span id=r8></span><span id=r9></span><span id=r10></span><span id=r11></span><span id=r12></span><span id=r13></span>",
    );
    defer p.close();
    try p.run("window.sheet = document.styleSheets[0]; window.adopted = new CSSStyleSheet(); window.rule = (s) => [...sheet.cssRules].find((r) => r.selectorText == s || r.conditionText == s)");
    try p.expectRows(&.{
        .{ .id = "r1", .before = red, .write = "sheet.insertRule('#r1 { color: rgb(2, 2, 2) }', sheet.cssRules.length)", .after = blue, .moves = "rules_epoch" },
        .{ .id = "r2", .before = blue, .write = "sheet.deleteRule(1)", .after = red, .moves = "rules_epoch" },
        .{ .id = "r3", .before = red, .write = "rule('#r3').style.color = 'rgb(2, 2, 2)'", .after = blue, .moves = "rules_epoch" },
        .{ .id = "r4", .before = red, .write = "rule('.r4').selectorText = '#r4'", .after = blue, .moves = "generation" },
        .{ .id = "r5", .before = red, .write = "rule('print').media.mediaText = 'all'", .after = blue, .moves = "generation" },
        .{ .id = "r6", .before = blue, .write = "$('s6').sheet.disabled = true", .after = red, .moves = "generation" },
        .{ .id = "r6", .before = red, .write = "$('s6').sheet.disabled = false", .after = blue, .moves = "rules_epoch" },
        .{ .id = "r7", .before = red, .write = "$('s7').textContent = '#r7 { color: rgb(2, 2, 2) }'", .after = blue, .moves = "dom_version rules_epoch" },
        .{ .id = "r13", .before = red, .write = "$('s13').media = 'all'", .after = blue, .moves = "rules_epoch" },
        .{ .id = "r8", .before = red, .write = "adopted.replaceSync('#r8 { color: rgb(2, 2, 2) }'); document.adoptedStyleSheets = [adopted]", .after = blue, .moves = "rules_epoch" },
        .{ .id = "r9", .before = red, .write = "adopted.replaceSync('#r9 { color: rgb(2, 2, 2) }')", .after = blue, .moves = "generation" },
        .{ .id = "r9", .before = blue, .write = "document.adoptedStyleSheets = []", .after = red, .moves = "rules_epoch" },
        .{ .id = "r11", .before = red, .write = "CSS.registerProperty({ name: '--p11', syntax: '<color>', inherits: false, initialValue: 'rgb(2, 2, 2)' })", .after = blue, .moves = "generation" },
        .{ .id = "r12", .property = "marginLeft", .before = "1px", .write = "$('s7').textContent = '@property --p12 { syntax: \"<length>\"; inherits: false; initial-value: 7px }'", .after = "7px", .moves = "dom_version generation" },
    });
}

test "a write to a shadow tree moves the stamp: its sheet, its adopted sheets, a rule for its host or its slotted children, a slot's assignment" {
    var p = try Page.open(
        "div, span, i { color: rgb(1, 1, 1) }",
        "<div id=h1></div><div id=h2></div><div id=h3><i id=r3></i></div><div id=h4><b id=r4 slot=a></b></div><div id=h5><b id=r5></b></div><div id=h6><b id=r6></b></div><div id=h7><b id=r7></b></div>",
    );
    defer p.close();
    try p.run(
        \\const shadow = (id, markup, options = {}) => { const root = $(id).attachShadow({ mode: 'open', ...options }); root.innerHTML = markup; return root; };
        \\window.s2 = shadow('h2', '<style></style><span></span>');
        \\window.s3 = shadow('h3', '<style></style><slot></slot>');
        \\window.s4 = shadow('h4', '<div style="color: rgb(1, 1, 1)"><slot name=a></slot></div><div style="color: rgb(2, 2, 2)"><slot name=b></slot></div>');
        \\window.s5 = shadow('h5', '<div style="color: rgb(1, 1, 1)"><slot></slot></div><div style="color: rgb(2, 2, 2)"><slot></slot></div>', { slotAssignment: 'manual' });
        \\s5.querySelectorAll('slot')[0].assign($('r5'));
        \\window.adopted = new CSSStyleSheet();
        \\const find = window.$;
        \\window.$ = (id) => id == 'in2' ? s2.querySelector('span') : find(id);
        \\0
    );
    try p.expectRows(&.{
        .{ .id = "in2", .before = red, .write = "s2.querySelector('style').textContent = 'span { color: rgb(2, 2, 2) }'", .after = blue, .moves = "dom_version rules_epoch" },
        .{ .id = "in2", .before = blue, .write = "s2.querySelector('style').sheet.cssRules[0].style.color = 'rgb(1, 1, 1)'", .after = red, .moves = "rules_epoch" },
        .{ .id = "in2", .before = red, .write = "adopted.replaceSync('span { color: rgb(2, 2, 2) !important }'); s2.adoptedStyleSheets = [adopted]", .after = blue, .moves = "rules_epoch" },
        .{ .id = "in2", .before = blue, .write = "s2.adoptedStyleSheets = []", .after = red, .moves = "rules_epoch" },
        .{ .id = "h2", .before = red, .write = "s2.querySelector('style').textContent = ':host { color: rgb(2, 2, 2) !important }'", .after = blue, .moves = "dom_version rules_epoch" },
        .{ .id = "r3", .before = red, .write = "s3.querySelector('style').textContent = '::slotted(i) { color: rgb(2, 2, 2) !important }'", .after = blue, .moves = "dom_version rules_epoch" },
        .{ .id = "r4", .before = red, .write = "$('r4').slot = 'b'", .after = blue, .moves = "dom_version state_changes" },
        .{ .id = "r5", .before = red, .write = "s5.querySelectorAll('slot')[1].assign($('r5'))", .after = blue, .moves = "state_changes" },
        // A shadow root attached: the child is in no slot, so it leaves the
        // flat tree and has no style.
        .{ .id = "r6", .before = red, .write = "$('h6').attachShadow({ mode: 'open' }).innerHTML = '<slot name=none></slot>'", .after = "", .moves = "dom_version state_changes" },
        // The shadow root alone takes it out of the flat tree (GitHub #1425).
        .{ .id = "r7", .before = red, .write = "$('h7').attachShadow({ mode: 'open' })", .after = "", .moves = "state_changes" },
    });
}

test "a change the host makes moves the stamp: the colour scheme, the window's size for a media query and a unit, an environment variable" {
    var p = try Page.open(
        "span { color: rgb(1, 1, 1) } @media (prefers-color-scheme: dark) { #r1 { color: rgb(2, 2, 2) } } @media (max-width: 500px) { #r2 { color: rgb(2, 2, 2) } }" ++
            "#r4 { margin-left: env(safe-area-inset-top, 3px) } #r5 { color: light-dark(rgb(1, 1, 1), rgb(2, 2, 2)) } #r6 { margin-left: 10vw }",
        "<span id=r1></span><span id=r2></span><span id=r4></span><meta name=color-scheme id=m5 content=light><span id=r5></span><span id=r6></span>",
    );
    defer p.close();
    const tab = p.browser.hostTraversableId() orelse return error.NoTab;
    const navigables = dom.browser_state.existingNavigablesIn(p.browser.scope) orelse return error.NoNavigables;
    const top = navigables.byId(tab) orelse return error.NoTab;
    // The page's own supported schemes (HTML 4.2.5.1).
    try p.expectRow(.{ .id = "r5", .before = red, .write = "$('m5').content = 'dark'", .after = blue, .moves = "dom_version tree_version generation" });
    // The host's emulated media (CDP Emulation.setEmulatedMedia's path).
    const scheme = try p.prove("r1", "color", red);
    top.host_overrides.setMedia(1, .{ .color_scheme = .dark });
    try p.expectMoved(scheme, "r1", "color", blue, "generation");
    top.host_overrides.setMedia(1, null);
    // The window's size: a media query, a unit.
    try browser_mod.viewport.setWindowBounds(p.browser.scope, tab, .{ .width = 1000, .height = 768 });
    for ([_]struct { []const u8, []const u8, []const u8, []const u8 }{
        .{ "r2", "color", red, blue },
        .{ "r6", "marginLeft", "100px", "40px" },
    }) |case| {
        const size = try p.prove(case[0], case[1], case[2]);
        try browser_mod.viewport.setWindowBounds(p.browser.scope, tab, .{ .width = 400, .height = 768 });
        try p.expectMoved(size, case[0], case[1], case[3], "generation");
        try browser_mod.viewport.setWindowBounds(p.browser.scope, tab, .{ .width = 1000, .height = 768 });
    }
    // An environment variable the platform sets.
    const environment = try p.prove("r4", "marginLeft", "0px");
    const host = html.platform_state.of(p.document().ctx) orelse return error.NoPlatform;
    try platform.adapter.setCssEnvironmentVariable(host, 0, .safe_area_inset_top, 0, 0, 32);
    try p.expectMoved(environment, "r4", "marginLeft", "32px", "generation");
}

test "an animation moves the stamp: started, its time set, its keyframes and target changed, canceled, an SVG timeline's time set" {
    var p = try Page.open(
        "span { opacity: 1 } rect { fill: rgb(1, 1, 1) }",
        "<span id=r1></span><span id=r2></span><svg id=g3><rect id=r3><set attributeName=fill to='rgb(2, 2, 2)' begin=5s /></rect></svg>",
    );
    defer p.close();
    // The SVG timeline begins once the document has loaded; a time set
    // before is only kept for its start.
    try settle(p.browser);
    try p.run("$('g3').pauseAnimations(); $('g3').setCurrentTime(0)");
    try p.expectRows(&.{
        .{ .id = "r1", .property = "opacity", .before = "1", .write = "window.a = $('r1').animate([{ opacity: 0 }, { opacity: 1 }], 1000); a.pause(); a.currentTime = 250", .after = "0.25", .moves = "values_revision animations" },
        .{ .id = "r1", .property = "opacity", .before = "0.25", .write = "a.currentTime = 500", .after = "0.5", .moves = "values_revision" },
        .{ .id = "r1", .property = "opacity", .before = "0.5", .write = "a.effect.setKeyframes([{ opacity: 0.2 }, { opacity: 0.4 }])", .after = "0.3", .moves = "values_revision" },
        .{ .id = "r2", .property = "opacity", .before = "1", .write = "a.effect.target = $('r2')", .after = "0.3", .moves = "values_revision" },
        .{ .id = "r2", .property = "opacity", .before = "0.3", .write = "a.cancel()", .after = "1", .moves = "values_revision" },
        // A new value of an SVG animation is told to its target alone, as a state is (GitHub #1479).
        .{ .id = "r3", .property = "fill", .before = red, .write = "$('g3').setCurrentTime(6)", .after = blue, .moves = "state_changes" },
    });
}
