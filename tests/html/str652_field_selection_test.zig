//! Where the page's own selection is once a text field has the focus (GitHub #1032): at the point
//! before the field, whatever brought the focus there. Only focus() and the Tab key moved it, and
//! a page's toolbar beside selected words stayed when the user clicked into a field.
//!
//! The cases are Chrome for Testing 160.0.8195.19's and Firefox 162.0's on Linux, the latter with
//! its window active (wpt-results/lanes/str652/fields-evidence/fieldselection.txt,
//! fieldselection2.txt). Who hears selectionchange is as in Firefox, which has the Selection API's
//! letter: the document when its selection moved, and the field when its own did.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const setup =
    \\document.body.innerHTML = '<p id=text>some words</p><button id=button>b</button><input id=one value=first><input id=two value=second><textarea id=area>third</textarea><label id=label for=two>l</label><dialog id=dialog><input id=inside value=words></dialog><div id=host contenteditable>before <input id=in value=inside> after</div><input type=checkbox id=check>';
    \\globalThis.said = [];
    \\globalThis.where = () => { const s = getSelection(); return `${s.type}${s.anchorNode ? ` ${s.anchorNode.id || s.anchorNode.nodeName} ${s.anchorOffset}-${s.focusOffset}` : ''} <${s}>`; };
    \\for (const type of ['focus', 'blur', 'select', 'selectionchange']) document.addEventListener(type, e => said.push(`${type} ${e.target === document ? 'document' : e.target.id}${type === 'focus' ? ` at ${where()}` : ''}`), true);
    \\globalThis.heard = () => said.splice(0).join('; ');
    \\// The words are selected while the button has the focus.
    \\globalThis.words = () => { button.focus(); getSelection().setBaseAndExtent(text.firstChild, 0, text.firstChild, 4); };
;

const Hand = struct {
    page: helpers.Page,
    mouse: user_input.Pointer = .{},
    keyboard: user_input.Keyboard = .{},

    fn open() !Hand {
        const page = try helpers.Page.open();
        errdefer page.close();
        try page.run(setup);
        return .{ .page = page };
    }

    fn document(self: *const Hand) *runtime.Instance {
        return self.page.browser.current_context.?.document_instance.?;
    }

    fn click(self: *Hand, id: []const u8) !void {
        const element = (try interfaces.Document.call_getElementById(self.document(), runtime.DOMString.initInterned(id))).?;
        user_input.pointerMove(&self.mouse, element, .{});
        user_input.pointerDown(&self.mouse, 0, .{});
        user_input.pointerUp(&self.mouse, 0, .{});
    }

    fn tab(self: *Hand) !void {
        const key: user_input.Key = .{ .key = "Tab", .code = "Tab", .key_code = 9 };
        user_input.keyDown(&self.keyboard, self.document(), key, .{});
        user_input.keyUp(&self.keyboard, self.document(), key, .{});
    }

    fn quietly(self: *Hand, script: []const u8) !void {
        try self.page.run(script);
        try self.page.settle();
        try self.page.run("heard()");
    }

    fn expect(self: *Hand, expected: []const u8, comptime question: []const u8) !void {
        try self.page.settle();
        const got = try self.page.evaluate(question);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

test "whatever gives a field the focus puts the selection before it, and its focus listener finds it there" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try Hand.open();
            defer hand.page.close();
            try hand.quietly("words()");
            try hand.expect("Range #text 0-4 <some>", "where()");
            try hand.page.run("one.focus()");
            try hand.expect("blur button; focus one at Caret BODY 2-2 <>; selectionchange document", "heard()");
            try hand.quietly("words()");
            try hand.click("one");
            try hand.expect("blur button; focus one at Caret BODY 2-2 <>; selectionchange document", "heard()");
            try hand.quietly("words()");
            try hand.click("label");
            try hand.expect("blur button; focus two at Caret BODY 3-3 <>; selectionchange document", "heard()");
            try hand.quietly("words(); area.setSelectionRange(1, 1)");
            try hand.click("area");
            try hand.expect("blur button; focus area at Caret BODY 4-4 <>; selectionchange document", "heard()");
            try hand.quietly("words()");
            try hand.page.run("dialog.showModal()");
            try hand.expect("blur button; focus inside at Caret dialog 0-0 <>; selectionchange document", "heard()");
            try hand.quietly("dialog.close(); one.focus(); words(); one.focus()");
            try hand.tab();
            // The field's own selection first.
            try hand.expect("blur one; focus two at Range BODY 3-3 <second>; select two; selectionchange two; selectionchange document", "heard().replace('Caret', 'Range')");
        }
    }.run);
}

test "what is no text field leaves the selection where it is" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try Hand.open();
            defer hand.page.close();
            inline for (.{ "check", "button" }) |id| {
                try hand.quietly("words(); document.activeElement.blur()");
                try hand.click(id);
                try hand.expect("focus " ++ id ++ " at Range #text 0-4 <some>", "heard()");
            }
            // Nor does the end of the focus move it.
            try hand.quietly("one.focus()");
            try hand.page.run("one.blur()");
            try hand.expect("blur one; Caret BODY 2-2 <>", "heard() + '; ' + where()");
        }
    }.run);
}

test "a field that has the focus already keeps its hands off the selection, and the words that a script selected are its text" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try Hand.open();
            defer hand.page.close();
            try hand.quietly("one.focus(); one.select()");
            try hand.expect("<first>", "where().slice(-7)");
            try hand.quietly("getSelection().setBaseAndExtent(text.firstChild, 0, text.firstChild, 4)");
            try hand.expect("one Range #text 0-4 <some>", "document.activeElement.id + ' ' + where()");
            try hand.page.run("one.focus()");
            try hand.expect("; Range #text 0-4 <some>", "heard() + '; ' + where()");
            // A press in it does take the selection there.
            try hand.click("one");
            try hand.expect("selectionchange document; one Caret BODY 2-2 <first>", "heard() + '; ' + document.activeElement.id + ' ' + where()");
            // What comes before the field is no other selection; an end that a script moves is.
            try hand.page.run("one.before(document.createElement('i'))");
            try hand.expect("<first>", "where().slice(-7)");
            try hand.page.run("getSelection().getRangeAt(0).setEnd(area.parentNode, 9)");
            try hand.expect("false", "where().includes('first')");
        }
    }.run);
}

test "a field in an editing host gets the focus itself, and the host hears of nothing" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try Hand.open();
            defer hand.page.close();
            try hand.quietly("words()");
            try hand.page.run("document.getElementById('in').focus()");
            try hand.expect("blur button; focus in at Caret host 1-1 <>; selectionchange document", "heard()");
            try hand.quietly("host.focus()");
            try hand.tab();
            try hand.expect("blur host; focus in; select in; selectionchange in", "heard().replace(/ at .*?>/, '').replace('; selectionchange document', '')");
            try hand.expect("in", "document.activeElement.id");
        }
    }.run);
}
