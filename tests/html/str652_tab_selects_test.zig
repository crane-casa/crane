//! What the Tab key selects in the field that it brings the focus to (GitHub #1033): the
//! caret stood where it was, and what the user typed came before or into the old text.
//!
//! The cases are Chrome for Testing 160.0.8195.19's and, where its window is active, Firefox
//! 162.0's on Linux (wpt-results/lanes/str652/fields-evidence/tabselect.txt, tabselect2.txt).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const Hand = struct {
    page: helpers.Page,
    keyboard: user_input.Keyboard = .{},

    fn document(self: *const Hand) *runtime.Instance {
        return self.page.browser.current_context.?.document_instance.?;
    }

    fn press(self: *Hand, key: user_input.Key, modifiers: user_input.Modifiers) !void {
        user_input.keyDown(&self.keyboard, self.document(), key, modifiers);
        user_input.keyUp(&self.keyboard, self.document(), key, modifiers);
        try self.page.settle();
    }

    fn tab(self: *Hand) !void {
        try self.press(.{ .key = "Tab", .code = "Tab", .key_code = 9 }, .{});
    }

    fn tabBack(self: *Hand) !void {
        try self.press(.{ .key = "Tab", .code = "Tab", .key_code = 9 }, .{ .shift = true });
    }

    fn expect(self: *const Hand, expected: []const u8, comptime question: []const u8) !void {
        const got = try self.page.evaluate(question);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(expected, got);
    }
};

/// What the page hears of the fields, and `where()`: what has the focus and is selected there.
const listen =
    \\globalThis.said = [];
    \\for (const type of ['focus', 'select']) document.addEventListener(type, e => said.push(`${type} ${e.target.id}`), true);
    \\for (const field of document.querySelectorAll('input, textarea')) field.addEventListener('focus', () => said.push(`sees ${field.selectionStart}-${field.selectionEnd}`));
    \\globalThis.where = () => { const e = document.activeElement; return `${e.id} ${e.selectionStart}-${e.selectionEnd}`; };
    \\globalThis.heard = () => said.splice(0).join('; ');
;

fn opened(comptime body: []const u8) !Hand {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run("document.body.innerHTML = `" ++ body ++ "`;" ++ listen);
    return .{ .page = page };
}

test "Tab and Shift+Tab select the text of a field of one line, before its focus is heard, and what is typed takes its place" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try opened("<button id=start>s</button><input id=text value=second><input id=search type=search value=words><input id=tel type=tel value=123><input id=url type=url value='http://a/'><input id=password type=password value=secret><input id=fixed readonly value=stays><button id=end>e</button>");
            defer hand.page.close();
            try hand.page.run("start.focus(); heard()");
            inline for (.{ .{ "text", 6 }, .{ "search", 5 }, .{ "tel", 3 }, .{ "url", 9 }, .{ "password", 6 }, .{ "fixed", 5 } }) |field| {
                try hand.tab();
                const all = std.fmt.comptimePrint("0-{d}", .{field[1]});
                try hand.expect("focus " ++ field[0] ++ "; sees " ++ all ++ "; select " ++ field[0], "heard()");
                try hand.expect(field[0] ++ " " ++ all, "where()");
                try hand.press(.{ .key = "x", .code = "KeyX", .key_code = 88, .text = "x" }, .{});
                try hand.expect(if (comptime std.mem.eql(u8, field[0], "fixed")) "stays" else "x", "document.activeElement.value");
            }
            // Back over them, each selected again.
            try hand.page.run("end.focus(); text.value = 'again'; text.setSelectionRange(2, 2); start.tabIndex = -1");
            try hand.page.settle();
            for (0..5) |_| try hand.tabBack();
            try hand.page.run("heard()");
            try hand.tabBack();
            try hand.expect("focus text; sees 0-5; select text", "heard()");
        }
    }.run);
}

test "a field whose types have no selection for a script is selected by Tab too" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try opened("<button id=start>s</button><input id=email type=email value='a@b.c'><input id=number type=number value=12345>");
            defer hand.page.close();
            try hand.page.run("start.focus(); heard()");
            inline for (.{ "email", "number" }) |field| {
                try hand.tab();
                try hand.expect("focus " ++ field ++ "; sees null-null; select " ++ field, "heard()");
                try hand.press(.{ .key = "7", .code = "Digit7", .key_code = 55, .text = "7" }, .{});
                try hand.expect("7", "document.activeElement.value");
            }
        }
    }.run);
}

test "select is fired by Tab where the selection became another one" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try opened("<input id=one value=first><input id=empty><input id=two value=second>");
            defer hand.page.close();
            try hand.page.run("one.focus(); heard()");
            try hand.tab();
            try hand.expect("focus empty; sees 0-0", "heard()");
            try hand.tab();
            try hand.expect("focus two; sees 0-6; select two", "heard()");
            // Away and back: it is selected still.
            try hand.tabBack();
            try hand.tab();
            try hand.expect("focus empty; sees 0-0; focus two; sees 0-6", "heard()");
        }
    }.run);
}

test "what the listener of the blur writes into the next field is selected, and where a focus listener puts the caret it stays" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try opened("<input id=from value=x><input id=next value=old><input id=own value=abcdef>");
            defer hand.page.close();
            try hand.page.run("from.onblur = () => next.value = 'written'; own.addEventListener('focus', () => own.setSelectionRange(2, 2)); from.focus(); heard()");
            try hand.tab();
            try hand.expect("focus next; sees 0-7; select next", "heard()");
            try hand.expect("next 0-7", "where()");
            try hand.tab();
            try hand.expect("own 2-2", "where()");
        }
    }.run);
}

test "a text area, an editing host and a field that is focused in another way keep their caret" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try opened("<input id=one value=first><textarea id=area>third</textarea><div id=host contenteditable>words</div><label id=label for=named>l</label><input id=named value=named><dialog id=dialog><input id=inside value=inside></dialog>");
            defer hand.page.close();
            try hand.page.run("area.setSelectionRange(1, 3); named.setSelectionRange(1, 1); one.focus()");
            try hand.page.settle();
            try hand.page.run("heard()");
            try hand.tab();
            try hand.expect("focus area; sees 1-3", "heard()");
            try hand.tab();
            try hand.expect("host 0", "document.activeElement.id + ' ' + getSelection().toString().length");
            // Though the last thing that the user did was to press a key.
            try hand.page.run("heard(); label.click()");
            try hand.page.settle();
            try hand.expect("focus named; sees 1-1", "heard()");
            try hand.page.run("one.setSelectionRange(2, 3); area.focus(); one.focus()");
            try hand.expect("one 2-3", "where()");
            try hand.page.run("dialog.showModal()");
            try hand.expect("inside 0-0", "where()");
        }
    }.run);
}

test "Tab selects what is in the first field of a frame, and in a shadow tree" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try opened("<button id=start>s</button><div id=host></div><iframe id=frame></iframe>");
            defer hand.page.close();
            try hand.page.run("host.attachShadow({ mode: 'open' }).innerHTML = '<input value=deep>'; frame.contentDocument.body.innerHTML = '<input id=inner value=inner>'; start.focus()");
            try hand.tab();
            try hand.expect("0-4", "(e => e.selectionStart + '-' + e.selectionEnd)(host.shadowRoot.activeElement)");
            try hand.tab();
            try hand.expect("inner 0-5", "(e => e.id + ' ' + e.selectionStart + '-' + e.selectionEnd)(frame.contentDocument.activeElement)");
        }
    }.run);
}

test "a field hears select before selectionchange, for a script's selection as for the Tab key's" {
    try helpers.onFreshThread(struct {
        fn run() !void {
            var hand = try opened("<input id=one value=first><input id=two value=second><textarea id=area>third</textarea>");
            defer hand.page.close();
            try hand.page.run("globalThis.order = []; for (const type of ['select', 'selectionchange']) document.addEventListener(type, e => { if (e.target !== document) order.push(`${type} ${e.target.id}`); }, true); one.focus()");
            inline for (.{ "two.setSelectionRange(1, 3)", "area.select()", "two.selectionEnd = 2" }, .{ "two", "area", "two" }) |script, field| {
                try hand.page.settle();
                try hand.page.run("order.length = 0; " ++ script);
                try hand.page.settle();
                try hand.expect("select " ++ field ++ "; selectionchange " ++ field, "order.join('; ')");
            }
            // (select() has given the text area the focus.)
            try hand.page.run("one.focus()");
            try hand.page.settle();
            try hand.page.run("order.length = 0");
            try hand.tab();
            try hand.expect("two; select two; selectionchange two", "document.activeElement.id + '; ' + order.join('; ')");
        }
    }.run);
}
