//! What the user types into a date and time control (HTML 4.10.5.1.7 to 4.10.5.1.11, which leave its
//! keys to the browser; GitHub #1077). Where a test does not say otherwise, Chrome 160 and Firefox
//! 162 come to the same value (wpt-results/lanes/str652/date-evidence/).

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const html = @import("html");
const helpers = @import("edges_node_holders_helpers.zig");

const user_input = html.user_input;

/// make(type, attributes): `#d` between two buttons, with the focus. said(): its value, whether it
/// says that its input is bad, its events since it was asked last, and who has the focus where that
/// is another.
const script =
    \\globalThis.make = (type, attributes) => {
    \\  document.body.innerHTML = `<form id=form><button id=before type=button>before</button><input id=d type=${type} ${attributes}><button id=after type=button>after</button></form>`;
    \\  globalThis.log = [];
    \\  for (const kind of ['beforeinput', 'input', 'change', 'selectionchange', 'submit']) document.addEventListener(kind, e => { if (e.target === d || e.target === form) log.push(e.type + ' ' + d.value); if (e.type === 'submit') e.preventDefault(); }, { capture: true });
    \\  d.focus();
    \\};
    \\globalThis.said = () => [d.value + (d.validity.badInput ? ' bad' : ''), ...new Set(log.splice(0)), ...document.activeElement === d ? [] : [document.activeElement.id || 'nobody']].join(', ');
;

const Typist = struct {
    page: helpers.Page,
    keyboard: user_input.Keyboard = .{},

    fn open() !Typist {
        const self: Typist = .{ .page = try helpers.Page.open() };
        errdefer self.page.close();
        try self.page.run(script);
        return self;
    }

    fn press(self: *Typist, key: []const u8, shift: bool) !void {
        const document = (self.page.browser.current_context orelse return error.NoPage).document_instance orelse return error.NoDocument;
        const pressed: user_input.Key = .{ .key = key, .code = key, .text = if (key.len == 1) key else null };
        user_input.keyDown(&self.keyboard, document, pressed, .{ .shift = shift });
        user_input.keyUp(&self.keyboard, document, pressed, .{ .shift = shift });
    }

    /// Each word of `keys` is a key where it is the name of one, `!` and a script to run, or
    /// characters to type one by one. `_` stands for a space.
    fn work(self: *Typist, keys: []const u8) !void {
        const names = [_][]const u8{ "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "Backspace", "Delete", "Tab", "Enter" };
        var words = std.mem.tokenizeScalar(u8, keys, ' ');
        while (words.next()) |word| {
            if (word[0] == '!') {
                try self.page.run(word[1..]);
            } else if (std.mem.eql(u8, word, "Shift+Tab")) {
                try self.press("Tab", true);
            } else for (names) |name| {
                if (std.mem.eql(u8, word, name)) break try self.press(name, false);
            } else for (0..word.len) |i| {
                try self.press(if (word[i] == '_') " " else word[i .. i + 1], false);
            }
        }
    }

    const Case = struct { []const u8, []const u8, []const u8, []const u8 };

    /// A control of a type, with attributes: what it says once the keys have been typed.
    fn expectAll(cases: []const Case) !void {
        var typist: Typist = try .open();
        defer typist.page.close();
        for (cases) |case| {
            const kind, const attributes, const keys, const expected = case;
            errdefer std.debug.print("{s} {s}: {s}\n", .{ kind, attributes, keys });
            const source = try std.fmt.allocPrint(testing.allocator, "make('{s}', '{s}')", .{ kind, attributes });
            defer testing.allocator.free(source);
            try typist.page.run(source);
            typist.keyboard = .{};
            try typist.work(keys);
            const got = try typist.page.evaluate("said()");
            defer testing.allocator.free(got);
            try testing.expectEqualStrings(expected, got);
        }
    }
};

/// Three ways to write one date, and Tab behind a year that is full: one part on.
fn sameDate() !void {
    const expected = "2021-01-02, input 2021-01-02, change 2021-01-02";
    try Typist.expectAll(&.{
        .{ "date", "", "01/02/2021", expected },
        .{ "date", "", "01022021", expected },
        .{ "date", "", "1/2/2021", expected },
        .{ "datetime-local", "", "01/02/2021 Tab 11/22", "2021-01-02T11:22, input 2021-01-02T11:22, change 2021-01-02T11:22" },
    });
}

test "a date is the same with separators and without, and Tab goes from the year to the hour" {
    try helpers.onFreshThread(sameDate);
}

fn digits() !void {
    try Typist.expectAll(&.{
        // The value changes once, as in Firefox. Chrome's is 0002-01-02 after the first digit of the
        // year, and so on, each with its events.
        .{ "date", "", "01022021", "2021-01-02, input 2021-01-02, change 2021-01-02" },
        // A digit that no other can follow is the whole part, and what is too much is the most.
        .{ "date", "", "3452021", "5202-03-04, input 5202-03-04, change 5202-03-04" },
        .{ "date", "", "342021", "2021-03-04, input 2021-03-04, change 2021-03-04" },
        .{ "date", "", "13312021", "2021-12-31, input 2021-12-31, change 2021-12-31" },
        .{ "date", "", "00002021", "2021-01-01, input 2021-01-01, change 2021-01-01" },
        // February has no 31st: the control says so, and has no value.
        .{ "date", "", "02312021", " bad" },
        .{ "date", "", "0102", " bad" },
        .{ "date", "value=2021-05-06", "03042022", "2022-03-04, input 2021-03-06, change 2021-03-06, input 2021-03-04, change 2021-03-04, input 2022-03-04, change 2022-03-04" },
        // Outside min and max too: the constraints tell the page.
        .{ "date", "min=2020-06-10 max=2020-09-20", "01022021", "2021-01-02, input 2021-01-02, change 2021-01-02" },
        .{ "month", "", "022021", "2021-02, input 2021-02, change 2021-02" },
        .{ "month", "", "jul Tab 2021", "2021-07, input 2021-07, change 2021-07" },
        .{ "week", "", "052021", "2021-W05, input 2021-W05, change 2021-W05" },
        .{ "datetime-local", "", "010220210304p", "2021-01-02T15:04, input 2021-01-02T03:04, change 2021-01-02T03:04, input 2021-01-02T15:04, change 2021-01-02T15:04" },
        // As a script has it that was written for Chrome, whose year takes six digits.
        .{ "datetime-local", "", "01022021 Tab 0304p", "2021-01-02T15:04, input 2021-01-02T03:04, change 2021-01-02T03:04, input 2021-01-02T15:04, change 2021-01-02T15:04" },
        .{ "datetime-local", "", "01022021 ArrowRight 0304p", "2021-01-02T15:04, input 2021-01-02T03:04, change 2021-01-02T03:04, input 2021-01-02T15:04, change 2021-01-02T15:04" },
    });
}

test "digits typed into a date fill its parts one after another" {
    try helpers.onFreshThread(digits);
}

fn hours() !void {
    try Typist.expectAll(&.{
        // Firefox's reading of an hour: as it is written where no AM and PM is typed. In Chrome the
        // first and the third have no value.
        .{ "time", "", "1122", "11:22, input 11:22, change 11:22" },
        .{ "time", "", "1530", "15:30, input 15:30, change 15:30" },
        .{ "time", "", "2130", "21:30, input 21:30, change 21:30" },
        .{ "time", "", "1230", "12:30, input 12:30, change 12:30" },
        .{ "time", "", "0030", "00:30, input 00:30, change 00:30" },
        .{ "time", "", "1122a", "11:22, input 11:22, change 11:22" },
        .{ "time", "", "0122p", "13:22, input 01:22, change 01:22, input 13:22, change 13:22" },
        .{ "time", "", "1230AM", "00:30, input 12:30, change 12:30, input 00:30, change 00:30" },
        .{ "time", "", "359P", "15:59, input 03:59, change 03:59, input 15:59, change 15:59" },
        // Chrome's reading of a two: no hour of twelve begins with it.
        .{ "time", "", "245PM", "14:45, input 02:45, change 02:45, input 14:45, change 14:45" },
        .{ "time", "", "230p", "14:30, input 14:30, change 14:30" },
        .{ "time", "step=1", "010203p", "13:02:03, input 01:02:03, change 01:02:03, input 13:02:03, change 13:02:03" },
        .{ "time", "step=0.001", "010203456p", "13:02:03.456, input 01:02:03.456, change 01:02:03.456, input 13:02:03.456, change 13:02:03.456" },
    });
}

test "an hour is read as it is written, in twelve hours and in twenty-four" {
    try helpers.onFreshThread(hours);
}

fn separators() !void {
    try Typist.expectAll(&.{
        // In both browsers a separator is no key: 1/2/2021 comes to 0021-12-20.
        .{ "date", "", "1/2/2021", "2021-01-02, input 2021-01-02, change 2021-01-02" },
        .{ "date", "", "01/02/2021", "2021-01-02, input 2021-01-02, change 2021-01-02" },
        .{ "date", "", "1-2.2021", "2021-01-02, input 2021-01-02, change 2021-01-02" },
        .{ "time", "", "1:30_PM", "13:30, input 01:30, change 01:30, input 13:30, change 13:30" },
        .{ "time", "", "21:05", "21:05, input 21:05, change 21:05" },
        // One digit, and away: the part has it.
        .{ "time", "", "1 Tab 5 Tab p", "13:05, input 01:05, change 01:05, input 13:05, change 13:05" },
        .{ "date", "value=2021-05-06", "1 !after.focus()", "2021-01-06, input 2021-01-06, change 2021-01-06, after" },
        .{ "date", "value=2021-05-06", "1 Enter", "2021-01-06, input 2021-01-06, change 2021-01-06, submit 2021-01-06" },
        .{ "date", "", "010221 !after.focus()", "0021-01-02, input 0021-01-02, change 0021-01-02, after" },
    });
}

test "a separator goes to the next part, and a part that is left has what was typed" {
    try helpers.onFreshThread(separators);
}

fn otherKeys() !void {
    try Typist.expectAll(&.{
        // Chrome's: an empty part begins at its first number, or its last. Firefox's begins at today's.
        .{ "date", "", "ArrowUp ArrowRight ArrowUp ArrowRight 2021", "2021-01-01, input 2021-01-01, change 2021-01-01" },
        .{ "date", "", "ArrowDown ArrowRight ArrowDown ArrowRight 2021", "2021-12-31, input 2021-12-31, change 2021-12-31" },
        .{ "date", "min=2020-06-10 max=2020-09-20", "ArrowUp ArrowRight ArrowUp ArrowRight ArrowUp ArrowDown", "2020-06-01, input 2020-06-01, change 2020-06-01" },
        .{ "date", "value=2021-11-30", "ArrowUp ArrowUp", "2021-01-30, input 2021-12-30, change 2021-12-30, input 2021-01-30, change 2021-01-30" },
        .{ "date", "value=2021-12-31", "ArrowUp ArrowUp", " bad, input 2021-01-31, change 2021-01-31, input , change " },
        .{ "date", "value=2021-05-06", "ArrowLeft ArrowRight ArrowRight ArrowRight ArrowUp", "2022-05-06, input 2022-05-06, change 2022-05-06" },
        .{ "date", "value=2021-05-06 step=7", "ArrowRight ArrowUp", "2021-05-07, input 2021-05-07, change 2021-05-07" },
        // Past the hours of one half it is the other.
        .{ "time", "value=23:59", "ArrowUp ArrowRight ArrowUp ArrowRight ArrowUp", "12:00, input 00:59, change 00:59, input 00:00, change 00:00, input 12:00, change 12:00" },
        .{ "time", "value=10:15 step=900", "ArrowRight ArrowUp ArrowUp", "10:45, input 10:30, change 10:30, input 10:45, change 10:45" },
        .{ "date", "value=2021-05-06", "Backspace", " bad, input , change " },
        .{ "date", "value=2021-05-06", "Delete 7", "2021-07-06, input , change , input 2021-07-06, change 2021-07-06" },
        .{ "date", "", "1 Backspace", "" },
        // Tab goes through the parts, and back.
        .{ "date", "value=2021-05-06", "Tab 9 Tab Tab", "2021-05-09, input 2021-05-09, change 2021-05-09, after" },
        .{ "date", "value=2021-05-06", "Tab Tab Tab Shift+Tab ArrowUp Shift+Tab ArrowUp Shift+Tab Shift+Tab", "2022-05-07, input 2022-05-06, change 2022-05-06, input 2022-05-07, change 2022-05-07, before" },
        // The button behind the parts, a stop of the Tab key: no other key works there.
        .{ "date", "value=2021-05-06", "Tab Tab Tab 34 ArrowUp Backspace ArrowLeft Enter", "2021-05-06" },
        .{ "date", "value=2021-05-06", "!after.focus() Shift+Tab Shift+Tab ArrowUp", "2022-05-06, input 2022-05-06, change 2022-05-06" },
        .{ "date", "value=2021-05-06 readonly", "01 ArrowUp Backspace", "2021-05-06" },
        .{ "date", "value=2021-05-06 readonly", "Tab Tab Tab", "2021-05-06, after" },
    });
}

test "the arrows, Backspace, Delete and Tab work on a part" {
    try helpers.onFreshThread(otherKeys);
}

/// An empty year begins at the present one, by the clock that the page has (Chrome 160).
fn present() !void {
    var typist: Typist = try .open();
    defer typist.page.close();
    for ([_][]const u8{ "ArrowUp", "ArrowDown" }) |arrow| {
        try typist.page.run("make('date', ''); globalThis.year = new Date().getFullYear()");
        try typist.work("0102");
        try typist.press(arrow, false);
        const got = try typist.page.evaluate("d.value === new Date().getFullYear() + '-01-02' || d.value === year + '-01-02'");
        defer testing.allocator.free(got);
        try testing.expectEqualStrings("true", got);
    }
}

test "an empty year begins at the present one" {
    try helpers.onFreshThread(present);
}

fn scripts() !void {
    try Typist.expectAll(&.{
        // The page writes the value between two digits, and takes a key for itself.
        .{ "date", "", "03 !d.value='2020-02-03' 09", "2020-02-09, input 2020-02-09, change 2020-02-09" },
        .{ "date", "", "0102 !d.value=''", "" },
        .{ "date", "", "!d.onkeydown=e=>{if(e.key==='5')e.preventDefault()} 0510522021", "2021-01-02, input 2021-01-02, change 2021-01-02" },
        // The focus begins at the first part again.
        .{ "date", "", "03 !after.focus() !d.focus() 04052021", "2021-04-05, input 2021-04-05, change 2021-04-05" },
        .{ "date", "value=2021-05-06", "0 !form.reset()", "2021-05-06" },
        // Parts without a value do not keep the page from giving it one.
        .{ "date", "", "01 !d.setAttribute('value','2000-01-01')", "2000-01-01" },
    });
}

test "a page writes the value while the user types, and the focus begins at the first part" {
    try helpers.onFreshThread(scripts);
}

fn languages() !void {
    const page = try helpers.Page.open();
    defer page.close();
    // The engine's language data say it as well: what Chrome lays its control out by.
    try page.run(
        \\globalThis.of = tag => { const f = new Intl.DateTimeFormat(tag, { dateStyle: 'short', timeStyle: 'short', timeZone: 'UTC', calendar: 'gregory' }), parts = f.formatToParts(0).map(p => p.type);
        \\  return parts.map(t => ({ year: 'y', month: 'm', day: 'd' })[t] ?? '').join('') + (f.resolvedOptions().hour12 ? ' 12' : ' 24') + (parts.includes('dayPeriod') && parts.indexOf('dayPeriod') < parts.indexOf('hour') ? ' first' : ''); };
    );
    const date_parts = html.forms.date_parts;
    for ([_][]const u8{ "en-US", "en-GB", "en-CA", "en-AU", "en-IE", "en-ZA", "de-DE", "fr-FR", "fr-CA", "es-ES", "es-MX", "it-IT", "pt-BR", "pt-PT", "nl-NL", "sv-SE", "nb-NO", "da-DK", "fi-FI", "pl-PL", "cs-CZ", "hu-HU", "ro-RO", "ru-RU", "uk-UA", "tr-TR", "el-GR", "he-IL", "ar-EG", "ar-SA", "hi-IN", "bn-BD", "th-TH", "vi-VN", "id-ID", "ja-JP", "ko-KR", "zh-CN", "zh-TW", "zh-HK", "zh-Hant", "lt-LT" }) |tag| {
        errdefer std.debug.print("{s}\n", .{tag});
        const source = try std.fmt.allocPrint(testing.allocator, "of('{s}')", .{tag});
        defer testing.allocator.free(source);
        const said = try page.evaluate(source);
        defer testing.allocator.free(said);
        const format = date_parts.formatOf(tag);
        const mine = try std.fmt.allocPrint(testing.allocator, "{t} {s}{s}", .{ format.order, if (format.halves) "12" else "24", if (format.half_first) " first" else "" });
        defer testing.allocator.free(mine);
        try testing.expectEqualStrings(said, mine);
    }
}

test "the parts have the order that the engine's data have for each language" {
    try helpers.onFreshThread(languages);
}
