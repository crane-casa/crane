//! How far a text area and a field of one line scroll, and what brings their caret into view (GitHub
//! #1107, #1067): `scrollHeight` was the height of the box however long the text was, so that a text
//! area which a page grows to its text stayed two lines high, `scrollTop` stayed 0, and a user typed out
//! of sight.
//!
//! The rows are Chrome for Testing 160.0.8195.19's and Firefox 162's on Linux, which agree but for a
//! scroll bar that takes 15 pixels from the lines in Chrome (wpt-results/lanes/str652/1067-evidence/
//! textareas.txt, fieldclicks.txt, fieldsizes.txt); Crane has none, as Firefox. A letter is 10 pixels
//! wide here, and 9.6 there: as many are on a line.

const std = @import("std");
const testing = std.testing;
const platform = @import("platform");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

const script =
    \\document.head.innerHTML = '<style>* { margin: 0 } textarea, input { font: 10px/20px Ahem; padding: 0; border: 0; overflow: hidden } textarea { width: 200px; height: 60px } input { width: 300px; height: 40px }</style>';
    \\document.body.innerHTML = '<div id=box></div><p style="height: 3000px">';
    \\globalThis.lines = [...Array(20).keys()].map(i => 'line ' + String(i + 1).padStart(2, '0')).join('\n');
    \\globalThis.words = [...Array(24).keys()].map(i => 'word' + (i + 1)).join(' ');
    \\globalThis.long = 'abcdefghij'.repeat(6);
    \\globalThis.make = (attributes, value, kind = 'textarea') => {
    \\  box.innerHTML = '<' + kind + ' ' + attributes + '>'; globalThis.t = box.firstElementChild; if (value) t.value = value;
    \\  globalThis.said = []; for (const type of ['scroll', 'scrollend']) t.addEventListener(type, e => said.push(e.type));
    \\  return [t.scrollHeight, t.clientHeight, t.offsetHeight, 'wide', t.scrollWidth, t.clientWidth].join(' ');
    \\};
    \\globalThis.at = () => t.scrollTop + (t.scrollLeft ? ',' + t.scrollLeft : '');
;

fn open() !helpers.Page {
    const page = try helpers.Page.open();
    errdefer page.close();
    try page.run(script);
    return page;
}

fn expect(page: helpers.Page, question: []const u8, expected: []const u8) !void {
    errdefer std.debug.print("{s}\n", .{question});
    const got = try page.evaluate(question);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(expected, got);
}

const Size = struct { []const u8, []const u8, []const u8 };

const area_sizes = [_]Size{
    .{ "", "''", "60 60 60 wide 200 200" },
    .{ "", "'a'", "60 60 60 wide 200 200" },
    .{ "", "'a\\n\\n'", "60 60 60 wide 200 200" },
    .{ "", "'a\\nb\\nc\\n'", "80 60 60 wide 200 200" },
    .{ "", "lines", "400 60 60 wide 200 200" },
    .{ "", "'\\n'.repeat(9)", "200 60 60 wide 200 200" },
    // Lines that it wraps, a word that none has room for, and spaces that hang.
    .{ "", "words", "160 60 60 wide 200 200" },
    .{ "", "'x'.repeat(100)", "100 60 60 wide 200 200" },
    .{ "", "'ab ' + 'x'.repeat(60)", "80 60 60 wide 200 200" },
    .{ "", "'word '.repeat(4) + ' '.repeat(40)", "60 60 60 wide 200 200" },
    .{ "style='overflow-wrap: normal'", "'x'.repeat(100)", "60 60 60 wide 1000 200" },
    .{ "wrap=off", "words", "60 60 60 wide 1580 200" },
    .{ "style='white-space: nowrap'", "words", "60 60 60 wide 1580 200" },
    .{ "style='padding: 5px'", "lines", "410 70 70 wide 210 210" },
    .{ "style='padding: 5px'", "'a'", "70 70 70 wide 210 210" },
    .{ "style='padding: 5px; box-sizing: border-box'", "lines", "410 60 60 wide 200 200" },
    .{ "style='padding: 10px 20px 30px 40px; width: 300px; height: 40px' wrap=off", "long", "80 80 80 wide 640 360" },
    .{ "style='padding: 10px 20px 30px 40px; width: 300px; height: 40px' wrap=off dir=rtl", "long", "80 80 80 wide 620 360" },
    .{ "style='border: 3px solid'", "lines", "400 60 66 wide 200 200" },
    .{ "style='height: auto' rows=2", "lines", "400 40 40 wide 200 200" },
    .{ "style='height: auto' rows=2", "''", "40 40 40 wide 200 200" },
    .{ "style='line-height: 30px'", "lines", "600 60 60 wide 200 200" },
    .{ "style='text-indent: 50px'", "words", "180 60 60 wide 200 200" },
    .{ "style='height: 0'", "lines", "400 0 0 wide 200 200" },
    .{ "style='overflow: auto'", "lines", "400 60 60 wide 200 200" },
    .{ "style='overflow: visible'", "lines", "400 60 60 wide 200 200" },
    .{ "dir=rtl", "words", "160 60 60 wide 200 200" },
    .{ "disabled", "lines", "400 60 60 wide 200 200" },
    .{ "style='display: none'", "lines", "0 0 0 wide 0 0" },
    // Its placeholder is what it shows while it is empty.
    .{ "placeholder=\"' + words + '\"", "''", "160 60 60 wide 200 200" },
    .{ "placeholder=\"' + words + '\"", "'a'", "60 60 60 wide 200 200" },
};

const field_sizes = [_]Size{
    .{ "", "'hello world'", "40 40 40 wide 300 300" },
    .{ "", "long", "40 40 40 wide 600 300" },
    .{ "type=password", "long", "40 40 40 wide 600 300" },
    .{ "style='text-align: right'", "long", "40 40 40 wide 600 300" },
    .{ "style='height: 10px'", "long", "10 10 10 wide 600 300" },
    // Its text is between its paddings, and so is what the page is told of it.
    .{ "style='padding: 10px 20px 30px 40px'", "long", "80 80 80 wide 600 300" },
    .{ "style='padding: 10px 20px 30px 40px'", "'a'", "80 80 80 wide 300 300" },
    .{ "placeholder=\"' + long + '\"", "''", "40 40 40 wide 300 300" },
};

fn sizes() !void {
    const page = try open();
    defer page.close();
    for ([_][]const Size{ &area_sizes, &field_sizes }, [_][]const u8{ "textarea", "input" }) |rows, kind| for (rows) |row| {
        // A placeholder is put together there, out of single quotes.
        const quote: u8 = if (std.mem.indexOf(u8, row[0], "' + ") == null) '"' else '\'';
        const question = try std.fmt.allocPrint(testing.allocator, "make({c}{s}{c}, {s}, '{s}')", .{ quote, row[0], quote, row[1], kind });
        defer testing.allocator.free(question);
        try expect(page, question, row[2]);
    };
}

test "a text area and a field scroll as far as their text goes" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(sizes);
}

fn grows() !void {
    const page = try open();
    defer page.close();
    try page.run("make('rows=1 style=\"height: auto\"', lines); t.style.height = 'auto'; t.style.height = t.scrollHeight + 'px'");
    try expect(page, "[t.offsetHeight, t.clientHeight, t.scrollHeight, t.scrollTop].join(' ')", "400 400 400 0");
    // What the user types is a line more, and goes again.
    try page.run("t.addEventListener('input', () => { t.style.height = 'auto'; t.style.height = t.scrollHeight + 'px'; }); t.focus(); t.setSelectionRange(159, 159)");
    var keyboard: user_input.Keyboard = .{};
    try press(page, &keyboard, "Enter");
    try expect(page, "[t.offsetHeight, t.scrollHeight, t.scrollTop].join(' ')", "420 420 0");
    try press(page, &keyboard, "Backspace");
    try expect(page, "[t.offsetHeight, t.scrollHeight, t.scrollTop].join(' ')", "400 400 0");
}

test "a page that makes a text area as high as its scrollHeight shows all of its lines" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(grows);
}

fn scripts() !void {
    const page = try open();
    defer page.close();
    const Step = struct { []const u8, []const u8, bool };
    const runs = [_][]const Step{
        &.{
            .{ "t.scrollTop = 50", "50", true },
            .{ "t.scrollTop = 99999", "340", true },
            .{ "t.scrollTop = -5", "0", true },
            .{ "t.scrollBy(0, 30)", "30", true },
            .{ "t.scrollTo({ top: 100 })", "100", true },
            .{ "t.scrollLeft = 10", "100", false },
            .{ "t.value = 'a'", "0", true },
            .{ "t.value = lines", "0", false },
        },
        // A value that is shorter takes it to the end of what there is.
        &.{
            .{ "t.scrollTop = 200", "200", true },
            .{ "t.value += '\\nmore'", "200", false },
            .{ "t.value = t.value.slice(0, 60)", "100", true },
        },
        // The line of the caret is in the middle after focus(), and a script that puts it elsewhere scrolls nothing.
        &.{
            .{ "t.focus()", "340", true },
            .{ "t.setSelectionRange(100, 100)", "340", false },
            .{ "t.blur()", "340", false },
            .{ "t.focus()", "220", true },
            .{ "t.setSelectionRange(0, 0)", "220", false },
            .{ "t.selectionStart = t.selectionEnd = 159", "220", false },
            .{ "t.select()", "220", false },
        },
        &.{
            .{ "t.setSelectionRange(100, 100)", "0", false },
            .{ "t.focus({ preventScroll: true })", "0", false },
        },
    };
    for (runs) |steps| {
        try page.run("make('', lines)");
        for (steps) |step| {
            errdefer std.debug.print("after {s}\n", .{step[0]});
            try page.run(step[0]);
            try expect(page, "at()", step[1]);
            try page.settle();
            try expect(page, "said.splice(0).join()", if (step[2]) "scroll,scrollend" else "");
        }
    }
    // A field, sideways.
    try page.run("make('', long, 'input')");
    for ([_]Step{
        .{ "t.scrollLeft = 50; t.scrollTop = 50", "0,50", true },
        .{ "t.scrollLeft = 9999", "0,300", true },
        .{ "t.scrollLeft = 0", "0", true },
        .{ "t.focus()", "0,300", true },
        .{ "t.setSelectionRange(45, 45)", "0,300", false },
        .{ "t.value = 'a'", "0", true },
    }) |step| {
        errdefer std.debug.print("a field, after {s}\n", .{step[0]});
        try page.run(step[0]);
        try expect(page, "at()", step[1]);
        try page.settle();
        try expect(page, "said.splice(0).join()", if (step[2]) "scroll,scrollend" else "");
    }
}

test "a script scrolls a text area within its lines, and focus() brings the caret's line into view" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(scripts);
}

fn documentOf(page: helpers.Page) !*runtime.Instance {
    return (page.browser.current_context orelse return error.NoPage).document_instance orelse error.NoDocument;
}

/// One key, `a` a letter among them.
fn press(page: helpers.Page, keyboard: *user_input.Keyboard, name: []const u8) !void {
    const document = try documentOf(page);
    const letter = name.len == 1;
    const key: user_input.Key = .{ .key = name, .code = if (letter) "KeyX" else name, .text = if (letter) name else if (std.mem.eql(u8, name, "Enter")) "\r" else null };
    user_input.keyDown(keyboard, document, key, .{});
    user_input.keyUp(keyboard, document, key, .{});
}

fn theArea(page: helpers.Page) !*runtime.Instance {
    return (try interfaces.Element.get_firstElementChild((try interfaces.Document.call_getElementById(try documentOf(page), runtime.DOMString.initInterned("box"))) orelse return error.NoBox)) orelse error.NoArea;
}

fn keys() !void {
    const page = try open();
    defer page.close();
    const Step = struct { []const u8, []const u8 };
    const Run = struct { make: []const u8, before: []const u8, steps: []const Step };
    for ([_]Run{
        .{ .make = "make('', lines)", .before = "t.focus(); t.setSelectionRange(0, 0)", .steps = &.{ .{ "ArrowDown", "20" }, .{ "ArrowDown", "20" }, .{ "ArrowDown", "20" }, .{ "ArrowDown", "40" } } },
        .{ .make = "make('', lines)", .before = "t.focus(); t.setSelectionRange(159, 159)", .steps = &.{ .{ "ArrowUp", "340" }, .{ "ArrowUp", "340" }, .{ "ArrowUp", "320" }, .{ "ArrowUp", "300" }, .{ "PageDown", "340" }, .{ "PageDown", "340" } } },
        // By a page of its two lines what is seen goes along with the caret (GitHub #1137).
        .{ .make = "make('', lines)", .before = "t.focus(); t.setSelectionRange(0, 0)", .steps = &.{ .{ "PageDown", "40" }, .{ "PageDown", "80" }, .{ "ArrowUp", "60" }, .{ "PageUp", "20" }, .{ "PageUp", "0" }, .{ "ArrowDown", "0" } } },
        .{ .make = "make('', lines)", .before = "t.focus(); t.scrollTop = 0", .steps = &.{ .{ "Shift", "0" }, .{ "x", "340" }, .{ "Enter", "360" }, .{ "Enter", "380" }, .{ "x", "380" }, .{ "Backspace", "380" }, .{ "Backspace", "360" } } },
        .{ .make = "make('', lines)", .before = "t.focus(); t.scrollTop = 0", .steps = &.{.{ "ArrowLeft", "340" }} },
        .{ .make = "make('wrap=off', words)", .before = "t.focus(); t.setSelectionRange(0, 0)", .steps = &.{ .{ "End", "0,1380" }, .{ "Home", "0" }, .{ "End", "0,1380" }, .{ "x", "0,1390" } } },
        .{ .make = "make('', long, 'input')", .before = "t.focus(); t.setSelectionRange(0, 0)", .steps = &.{ .{ "End", "0,300" }, .{ "x", "0,310" }, .{ "Backspace", "0,300" }, .{ "Home", "0" }, .{ "x", "0" } } },
    }) |run| {
        try page.run(run.make);
        try page.run(run.before);
        try page.settle();
        var keyboard: user_input.Keyboard = .{};
        try page.run("said.length = 0; globalThis.was = at()");
        for (run.steps) |step| {
            errdefer std.debug.print("{s}; {s}: {s}\n", .{ run.make, run.before, step[0] });
            try press(page, &keyboard, step[0]);
            // The page that listens hears of it, whether it asks or not.
            try page.settle();
            try expect(page, "(moved => { was = at(); return at() + (moved === (said.splice(0).join() === 'scroll,scrollend') ? '' : ' unheard'); })(was !== at())", step[1]);
        }
    }
    // What is pasted, and what is undone.
    try page.run("make('', lines); t.focus(); t.scrollTop = 0");
    user_input.pasteIntoTextControl(try theArea(page), "\n\n\npasted");
    try expect(page, "at()", "400");
    // The key that puts nothing in leaves the user where he looks.
    try page.run("make('readonly', lines); t.focus(); t.scrollTop = 0");
    var keyboard: user_input.Keyboard = .{};
    try press(page, &keyboard, "x");
    try expect(page, "at()", "0");
}

test "what a key does to the caret of a field leaves it in view" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(keys);
}

fn lines() !void {
    const page = try open();
    defer page.close();
    const Step = struct { []const u8, []const u8 };
    const Run = struct { value: []const u8, caret: []const u8, steps: []const Step };
    for ([_]Run{
        // A word of three lines of 20 letters: End goes to the end of the line that it wraps, and Home knows which that is.
        .{ .value = "long", .caret = "5", .steps = &.{ .{ "End", "20" }, .{ "End", "20" }, .{ "Home", "0" }, .{ "ArrowDown", "20" }, .{ "End", "40" }, .{ "ArrowDown", "60" }, .{ "ArrowUp", "40" }, .{ "Home", "20" }, .{ "ArrowLeft", "19" }, .{ "End", "20" }, .{ "ArrowRight", "21" }, .{ "Home", "20" } } },
        .{ .value = "words", .caret = "30", .steps = &.{ .{ "End", "36" }, .{ "ArrowDown", "54" }, .{ "Home", "36" }, .{ "End", "54" }, .{ "ArrowDown", "72" }, .{ "Home", "54" } } },
        // The arrows keep the column that they came from over a line that is shorter. A page goes on by two lines, and at the
        // last one to its end.
        .{ .value = "'a line of its own\\nab\\n' + long", .caret = "8", .steps = &.{ .{ "ArrowDown", "20" }, .{ "ArrowDown", "29" }, .{ "ArrowDown", "49" }, .{ "PageUp", "20" }, .{ "PageUp", "0" }, .{ "PageDown", "29" }, .{ "PageDown", "81" } } },
    }) |run| {
        const make = try std.fmt.allocPrint(testing.allocator, "make('', {s}); t.focus(); t.setSelectionRange({s}, {s})", .{ run.value, run.caret, run.caret });
        defer testing.allocator.free(make);
        try page.run(make);
        var keyboard: user_input.Keyboard = .{};
        for (run.steps, 1..) |step, i| {
            errdefer std.debug.print("{s} from {s}, step {d}: {s}\n", .{ run.value, run.caret, i, step[0] });
            try press(page, &keyboard, step[0]);
            try expect(page, "String(t.selectionStart)", step[1]);
        }
    }
}

test "the keys go by the lines that a text area shows, those that it wraps among them" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(lines);
}

fn asksNothing() !void {
    const page = try open();
    defer page.close();
    const browser = html.platform_state.of((try documentOf(page)).ctx) orelse return error.NoPlatform;
    // One that nobody listens to: what a window hears of its own scroll is not this.
    try page.run("addEventListener('scroll', () => said.push('window')); make('', lines); t.replaceWith(t.cloneNode(true)); globalThis.t = box.firstElementChild; t.setSelectionRange(159, 159); t.focus(); t.scrollTop = 0");
    const before = platform.adapter.layoutControlTexts(browser);
    var keyboard: user_input.Keyboard = .{};
    for ([_][]const u8{ "x", "Enter", "ArrowLeft", "ArrowRight", "Backspace", "x" }) |key| {
        try press(page, &keyboard, key);
        // The page lays itself out, and asks where the text area is.
        try page.run("box.style.marginTop = (parseInt(box.style.marginTop) || 0) + 1 + 'px'; t.getBoundingClientRect().top; t.offsetHeight; t.selectionStart");
        try page.settle();
    }
    for (0..1000) |_| try press(page, &keyboard, "x");
    try page.settle();
    try testing.expectEqual(before, platform.adapter.layoutControlTexts(browser));
    // "line" on a line of its own, and what follows it on 51.
    try expect(page, "at()", "1360");
    try expect(page, "t.scrollHeight + ' ' + at()", "1420 1360");
    try testing.expectEqual(before + 1, platform.adapter.layoutControlTexts(browser));
    // One that captures hears of the text area's.
    try page.run("t.scrollTop = 0");
    try page.settle();
    try page.run("said.length = 0; addEventListener('scroll', e => said.push(e.target.localName + ' ' + e.target.scrollTop), true)");
    try press(page, &keyboard, "x");
    try page.settle();
    try expect(page, "said.join()", "textarea 1360");
}

test "a page that asks nothing of a text area's text pays nothing for what is typed there" {
    if (comptime platform.capabilities.layout == .unsupported) return error.SkipZigTest;
    try helpers.onFreshThread(asksNothing);
}
