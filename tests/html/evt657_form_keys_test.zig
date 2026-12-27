//! What somebody does who fills in a form by keys: a file field and a color field are pressed by Enter and Space (GitHub #1690), Enter in a checkbox, a radio button,
//! a slider and a list box submits the form (#1691), and a select has its keys (#1692). HTML leaves which keys do that to the browser; the rows are what Chrome 160,
//! Firefox 162 and WebKit 27.2 did on Linux on December 26, 2026, by Playwright's keyboard. Where they differ, the row says which it is.
const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// put(): a page, with the focus on `#a`. heard(): the events since, each by its name; a click and a submission say where. chosen(): the numbers of the options that
/// are selected, and how many changes were told.
const setup =
    \\globalThis.put = (markup) => { document.body.innerHTML = markup; globalThis.log = []; globalThis.a = document.getElementById('a'); a.focus(); };
    \\for (const type of ['keydown', 'keypress', 'keyup', 'click', 'submit', 'input', 'change']) document.addEventListener(type, (e) => { log.push(/click|submit/.test(type) ? `${type}@${e.target.id}` : type); if (type === 'submit') e.preventDefault(); }, true);
    \\globalThis.heard = () => log.splice(0).join(' ');
    \\globalThis.chosen = () => { const inputs = log.filter((t) => t === 'input').length, changes = log.filter((t) => t === 'change').length; log.length = 0; const l = [...a.options].flatMap((o, i) => o.selected ? [i] : []); return `${l.length > 12 ? `${l[0]} to ${l.at(-1)}` : l.join(' ')}, ${inputs === changes ? inputs : `${inputs} and ${changes}`}`; };
    \\globalThis.rows = (n, off = 2) => Array.from({ length: n }, (_, i) => `<option${i === off ? ' disabled' : ''}>row ${i}</option>`).join('');
;

/// Who fills the form in.
const Hands = struct { keyboard: user_input.Keyboard = .{}, mouse: user_input.Pointer = .{} };

/// "Shift+ArrowDown" as one key with its modifier; "press 4" is the mouse on that option of `#a`. "Control+a", all of it, is Meta and A on a Mac.
fn press(page: helpers.Page, hands: *Hands, name: []const u8) !void {
    const document = (page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
    var modifiers: user_input.Modifiers = .{};
    var left = name;
    while (left.len > 1) {
        const plus = std.mem.indexOfScalar(u8, left[0 .. left.len - 1], '+') orelse break;
        if (std.mem.eql(u8, left[0..plus], "Shift")) modifiers.shift = true;
        if (std.mem.eql(u8, left[0..plus], "Control")) modifiers.ctrl = true;
        if (std.mem.eql(u8, left[0..plus], "Alt")) modifiers.alt = true;
        left = left[plus + 1 ..];
    }
    if (modifiers.ctrl and std.mem.eql(u8, left, "a") and user_input.commandKeyIsMeta()) modifiers = .{ .meta = true };
    if (std.mem.startsWith(u8, left, "press ")) {
        const select = (try interfaces.Document.call_getElementById(document, runtime.DOMString.initInterned("a"))) orelse return error.NoSelect;
        const option = (try interfaces.HTMLSelectElement.call_item(select, try std.fmt.parseInt(u32, left["press ".len..], 10))) orelse return error.NoOption;
        user_input.pointerMove(&hands.mouse, option, modifiers);
        user_input.pointerDown(&hands.mouse, 0, modifiers);
        return user_input.pointerUp(&hands.mouse, 0, modifiers);
    }
    // (Enter has a text too, as a client sends it.)
    const text: ?[]const u8 = if (std.mem.eql(u8, left, "Enter")) "\r" else if (left.len == 1) left else null;
    const key: user_input.Key = .{ .key = left, .code = left, .text = if (modifiers.ctrl or modifiers.meta) null else text };
    user_input.keyDown(&hands.keyboard, document, key, modifiers);
    user_input.keyUp(&hands.keyboard, document, key, modifiers);
}

fn expect(page: helpers.Page, source: []const u8, expected: []const u8, what: []const u8, step: []const u8) !usize {
    const got = try page.evaluate(source);
    defer testing.allocator.free(got);
    if (std.mem.eql(u8, expected, got)) return 0;
    std.debug.print("{s}, {s}: \"{s}\", and not \"{s}\"\n", .{ what, step, got, expected });
    return 1;
}

const Row = struct { []const u8, []const u8, []const u8 };

fn eventsOf(cases: []const Row) !void {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    var wrong: usize = 0;
    for (cases) |case| {
        const markup, const key, const expected = case;
        const source = try std.fmt.allocPrint(testing.allocator, "put(`{s}`)", .{markup});
        defer testing.allocator.free(source);
        try page.run(source);
        var hands: Hands = .{};
        try press(page, &hands, key);
        try page.settle();
        wrong += try expect(page, "heard()", expected, markup, key);
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

fn buttonsInFields() !void {
    try eventsOf(&.{
        .{ "<input id=a type=file>", "Enter", "keydown keypress click@a keyup" },
        .{ "<input id=a type=file>", " ", "keydown keypress keyup click@a" },
        .{ "<input id=a type=color>", "Enter", "keydown keypress click@a keyup" },
        .{ "<input id=a type=color>", " ", "keydown keypress keyup click@a" },
        // It is no field of a form that Enter would submit.
        .{ "<form id=f><input id=a type=file><button id=b>b</button></form>", "Enter", "keydown keypress click@a keyup" },
        // The page keeps the chooser shut.
        .{ "<input id=a type=file onkeydown='event.preventDefault()'>", "Enter", "keydown keyup" },
        .{ "<input id=a type=file onkeydown='event.preventDefault()'>", " ", "keydown keyup" },
        .{ "<input id=a type=file onkeypress='event.preventDefault()'>", "Enter", "keydown keypress keyup" },
    });
}

test "Enter and Space press a file field and a color field, which are buttons (GitHub #1690)" {
    try helpers.onFreshThread(buttonsInFields);
}

fn submissions() !void {
    const button = "<button id=b>b</button></form>";
    const submitted = "keydown keypress click@b submit@f keyup";
    try eventsOf(&.{
        .{ "<form id=f><input id=a type=checkbox>" ++ button, "Enter", submitted },
        .{ "<form id=f><input id=a type=radio>" ++ button, "Enter", submitted },
        // Chrome and WebKit; Firefox does nothing.
        .{ "<form id=f><input id=a type=range>" ++ button, "Enter", submitted },
        .{ "<form id=f><select id=a size=4><option>1</select>" ++ button, "Enter", submitted },
        .{ "<form id=f><select id=a multiple><option>1</select>" ++ button, "Enter", submitted },
        .{ "<form id=f><input id=a type=date>" ++ button, "Enter", submitted },
        // Space is their own.
        .{ "<form id=f><input id=a type=checkbox>" ++ button, " ", "keydown keypress keyup click@a input change" },
        // No other control does it.
        .{ "<form id=f><select id=a><option>1</select>" ++ button, "Enter", "keydown keypress keyup" },
        // They press the form's button, and submit no form without one, as a text field does.
        .{ "<form id=f><input id=a type=checkbox><button id=b disabled>b</button></form>", "Enter", "keydown keypress keyup" },
        .{ "<form id=f><input id=a type=checkbox></form>", "Enter", "keydown keypress keyup" },
        .{ "<form id=f><input><input id=a type=radio></form>", "Enter", "keydown keypress keyup" },
        .{ "<form id=f><input type=checkbox><input id=a></form>", "Enter", "keydown keypress submit@f keyup" },
        .{ "<input id=a type=checkbox>", "Enter", "keydown keypress keyup" },
        .{ "<form id=f><input id=a type=checkbox onkeypress='event.preventDefault()'>" ++ button, "Enter", "keydown keypress keyup" },
    });
}

test "Enter in a checkbox, a radio button, a slider and a list box submits the form (GitHub #1691)" {
    try helpers.onFreshThread(submissions);
}

/// One page, and what is chosen after each key: the numbers of the options, and how many times `input` and `change` were told.
fn chosenAfter(markup: []const u8, before: []const u8, steps: []const [2][]const u8) !usize {
    const page = try helpers.Page.open();
    defer page.close();
    try page.run(setup);
    const source = try std.fmt.allocPrint(testing.allocator, "put(`{s}`); {s}", .{ markup, before });
    defer testing.allocator.free(source);
    try page.run(source);
    var hands: Hands = .{};
    var wrong: usize = 0;
    for (steps, 0..) |step, i| {
        const key, const expected = step;
        if (key[0] == '!') try page.run(key[1..]) else try press(page, &hands, key);
        try page.settle();
        var place: [80]u8 = undefined;
        wrong += try expect(page, "chosen()", expected, markup[0..@min(60, markup.len)], try std.fmt.bufPrint(&place, "step {d}, {s}", .{ i + 1, key }));
    }
    return wrong;
}

/// The markup of `n` rows, the third disabled.
const few = "<option>apple<option>banana<option disabled>cherry<option>date<option>elder<option>fig<option>blueberry";

fn dropDowns() !void {
    var wrong: usize = 0;
    wrong += try chosenAfter("<select id=a>" ++ few ++ "</select>", "", &.{
        .{ "ArrowDown", "1, 1" },  .{ "ArrowDown", "3, 1" }, .{ "ArrowUp", "1, 1" },           .{ "End", "6, 1" },         .{ "End", "6, 0" },          .{ "ArrowDown", "6, 0" },          .{ "Home", "0, 1" }, .{ "ArrowUp", "0, 0" },
        // Chrome and Firefox.
        .{ "ArrowRight", "1, 1" }, .{ "ArrowLeft", "0, 1" },
        // Firefox and WebKit.
        .{ "Control+ArrowDown", "1, 1" }, .{ "Control+End", "6, 1" }, .{ "Control+Home", "0, 1" }, .{ "Control+ArrowRight", "0, 0" },
        // From the next one on.
        .{ "b", "1, 1" },    .{ "Escape", "1, 0" },
    });
    // With Alt the picker opens, and nothing is chosen (Chrome and Firefox).
    wrong += try chosenAfter("<select id=a>" ++ few ++ "</select>", "", &.{.{ "Alt+ArrowDown", "0, 0" }});
    // By the rows that a picker shows, 20 of them, but for one (Firefox's; Chrome and WebKit have three options for a page).
    wrong += try chosenAfter("<select id=a>${rows(50)}</select>", "", &.{ .{ "PageDown", "19, 1" }, .{ "PageDown", "38, 1" }, .{ "PageDown", "49, 1" }, .{ "PageDown", "49, 0" }, .{ "PageUp", "30, 1" }, .{ "PageUp", "11, 1" }, .{ "PageUp", "0, 1" } });
    // Nobody can choose what is in a disabled group, or not there to be seen.
    wrong += try chosenAfter("<select id=a><optgroup label=x><option>apple<option>banana</optgroup><optgroup label=y disabled><option>car</optgroup><option hidden>none<optgroup label=z hidden><option>dew</optgroup><option>end</select>", "", &.{ .{ "ArrowDown", "1, 1" }, .{ "ArrowDown", "5, 1" }, .{ "c", "5, 0" }, .{ "ArrowUp", "1, 1" }, .{ "End", "5, 1" }, .{ "PageUp", "0, 1" } });
    wrong += try chosenAfter("<select id=a>" ++ few ++ "</select>", "a.selectedIndex = -1", &.{ .{ "ArrowDown", "0, 1" }, .{ "!a.selectedIndex = -1", ", 0" }, .{ "End", "6, 1" } });
    wrong += try chosenAfter("<select id=a disabled>" ++ few ++ "</select><button>b</button>", "", &.{.{ "End", "0, 0" }});
    // A space opens the picker, and is no letter of the word that is typed next; in one that is begun it is a letter. (In Chrome the option is chosen by the Enter that closes the picker.)
    wrong += try chosenAfter("<select id=a><option>apple<option>new york<option>new jersey<option>nil</select>", "", &.{ .{ " ", "0, 0" }, .{ "n", "1, 1" }, .{ "e", "1, 0" }, .{ "w", "1, 0" }, .{ " ", "1, 0" }, .{ "j", "2, 1" } });
    // Nor is Enter, whatever it does. (Firefox and WebKit; in Chrome it opens the picker.)
    wrong += try chosenAfter("<select id=a>" ++ few ++ "</select>", "", &.{ .{ "Enter", "0, 0" }, .{ "f", "5, 1" } });
    // "blue" comes to one option, and is one change; the next letter of the same word none.
    wrong += try chosenAfter("<select id=a>" ++ few ++ "</select>", "a.selectedIndex = 1", &.{ .{ "b", "6, 1" }, .{ "l", "6, 0" }, .{ "u", "6, 0" }, .{ "e", "6, 0" } });
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "End, Home and the page keys go through a closed select, and each key that changes something is one change (GitHub #1692)" {
    try helpers.onFreshThread(dropDowns);
}

fn listBoxes() !void {
    var wrong: usize = 0;
    wrong += try chosenAfter("<select id=a size=5>${rows(40)}</select>", "", &.{
        .{ "ArrowDown", "0, 1" },              .{ "ArrowDown", "1, 1" },  .{ "ArrowDown", "3, 1" }, .{ "ArrowUp", "1, 1" }, .{ "PageDown", "5, 1" },        .{ "PageDown", "9, 1" },  .{ "PageUp", "5, 1" },
        .{ "End", "39, 1" },                   .{ "ArrowDown", "39, 0" }, .{ "Home", "0, 1" },      .{ "ArrowUp", "0, 0" },
        // One choice: Shift adds nothing, Control+A chooses nothing.
        .{ "Shift+ArrowDown", "1, 1" }, .{ "Control+a", "1, 0" }, .{ "ArrowRight", "1, 0" },
        // Where a script has gone, the next key goes on.
        .{ "!a.selectedIndex = 10", "10, 0" }, .{ "ArrowDown", "11, 1" },
    });
    wrong += try chosenAfter("<select id=a multiple size=5>${rows(40)}</select>", "", &.{
        .{ "ArrowDown", "0, 1" },                 .{ "ArrowDown", "1, 1" },                 .{ "Shift+ArrowDown", "1 3, 1" },                                        .{ "Shift+ArrowDown", "1 3 4, 1" },     .{ "Shift+ArrowUp", "1 3, 1" },                                          .{ "ArrowDown", "4, 1" },
        // Control goes away from what is chosen, and Space chooses there and lets go again (Chrome and Firefox; WebKit has Space alone, and not with Control).
        .{ "Control+ArrowDown", "4, 0" },         .{ "Control+ArrowDown", "4, 0" },         .{ "Control+ ", "4 6, 1" },                                              .{ "Control+ArrowDown", "4 6, 0" },     .{ " ", "4 6 7, 1" },                                                    .{ " ", "4 6, 1" },
        .{ "ArrowUp", "6, 1" },                   .{ "Shift+PageDown", "6 7 8 9 10, 1" },   .{ "PageDown", "14, 1" },                                                .{ "PageUp", "10, 1" },                 .{ "Shift+Home", "0 1 3 4 5 6 7 8 9 10, 1" },                            .{ "End", "39, 1" },
        .{ "Shift+PageUp", "35 36 37 38 39, 1" }, .{ "Control+Home", "35 36 37 38 39, 0" }, .{ "Control+ ", "0 35 36 37 38 39, 1" },                                 .{ "Control+Shift+End", "0 to 39, 1" },
        // All but the disabled one, and a key lets go of them (Firefox and WebKit; in Chrome ArrowDown stays at the last).
        .{ "Control+a", "0 to 39, 0" },                                          .{ "ArrowDown", "39, 1" },
        .{ "Escape", "39, 0" },                   .{ " ", "39, 0" },                        .{ "!a.selectedIndex = 10; a.options[20].selected = true", "10 20, 0" }, .{ "ArrowDown", "11, 1" },              .{ "!a.selectedIndex = 10; a.options[20].selected = true", "10 20, 0" }, .{ "Shift+ArrowDown", "10 11, 1" },
    });
    wrong += try chosenAfter("<select id=a multiple size=4><option>apple<option>banana<option>blueberry<option>cherry</select>", "", &.{ .{ "b", "1, 1" }, .{ "l", "2, 1" }, .{ "Shift+ArrowDown", "2 3, 1" }, .{ "Control+a", "0 1 2 3, 1" }, .{ "Control+a", "0 1 2 3, 0" } });
    // A box of many choices that does not say how many rows it shows has 4.
    wrong += try chosenAfter("<select id=a multiple>${rows(40)}</select>", "", &.{ .{ "Home", "0, 1" }, .{ "PageDown", "3, 1" } });
    wrong += try chosenAfter("<select id=a multiple disabled>${rows(9)}</select><button>b</button>", "", &.{ .{ "ArrowDown", ", 0" }, .{ "Control+a", ", 0" } });
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "the arrows, Home, End, the page keys, Shift, Control, Control+A and letters choose in a list box (GitHub #1692)" {
    try helpers.onFreshThread(listBoxes);
}

/// The mouse and the keys go on from each other, and both from what a script has chosen: a list box has one place for them.
fn pressesAndKeys() !void {
    var wrong: usize = 0;
    wrong += try chosenAfter("<select id=a multiple size=6>${rows(12)}</select>", "", &.{
        .{ "press 1", "1, 1" },     .{ "Shift+ArrowDown", "1 3, 1" },    .{ "Shift+press 4", "1 3 4, 1" }, .{ "Shift+ArrowDown", "1 3 4 5, 1" }, .{ "press 0", "0, 1" }, .{ "Shift+ArrowDown", "0 1, 1" }, .{ "ArrowDown", "3, 1" }, .{ "Shift+press 0", "0 1 3, 1" },
        .{ "press 2", "0 1 3, 0" }, .{ "!a.selectedIndex = 0", "0, 0" }, .{ "Shift+press 3", "0 1 3, 1" },
    });
    wrong += try chosenAfter("<select id=a size=6>${rows(12)}</select>", "", &.{ .{ "press 3", "3, 1" }, .{ "ArrowDown", "4, 1" }, .{ "press 0", "0, 1" }, .{ "ArrowUp", "0, 0" }, .{ "ArrowDown", "1, 1" } });
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a press and a key in a list box go on from each other (GitHub #1692)" {
    try helpers.onFreshThread(pressesAndKeys);
}

/// The page takes away the frame that a control is in as soon as it hears of a change there: nobody hears of the rest.
fn frameTakenAway() !void {
    const page = try helpers.Page.open();
    defer page.close();
    var hands: Hands = .{};
    var wrong: usize = 0;
    for ([_][2][]const u8{
        .{ "<select id=a><option>apple<option>banana</select>", "ArrowDown" },
        .{ "<select id=a><option>apple<option>banana</select>", "b" },
        .{ "<select id=a size=3><option>apple<option>banana</select>", "ArrowDown" },
        .{ "<select id=a multiple><option>apple<option>banana</select>", "Control+a" },
        .{ "<input id=a type=number value=1>", "ArrowUp" },
        .{ "<input id=a type=range value=1>", "ArrowUp" },
    }) |row| {
        const markup, const key = row;
        const source = try std.fmt.allocPrint(testing.allocator,
            \\document.body.innerHTML = '<iframe id=frame></iframe>'; globalThis.heard = [];
            \\{{ const frame = document.getElementById('frame'), d = frame.contentDocument; d.body.innerHTML = `{s}`; const a = d.getElementById('a'); a.focus();
            \\  for (const type of ['input', 'change']) a.addEventListener(type, () => {{ heard.push(type); frame.remove(); }}); }}
        , .{markup});
        defer testing.allocator.free(source);
        try page.run(source);
        try press(page, &hands, key);
        try page.settle();
        wrong += try expect(page, "heard.join() + ' ' + document.querySelectorAll('iframe').length", "input 0", markup, key);
    }
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "a listener of input that takes the control's frame away ends what the key does (GitHub #1692)" {
    try helpers.onFreshThread(frameTakenAway);
}
