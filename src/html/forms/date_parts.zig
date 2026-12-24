//! What the user types into a date and time control: the input element's Date, Month, Week, Time and
//! Local Date and Time states (HTML 4.10.5.1.7 to 4.10.5.1.11, which leave "the user interface" to
//! the browser; GitHub #1077).
//!
//! The control has a part for each number of it, in the order of the machine's language, and the
//! keys work in the one that the user is in: as in Chrome 160 and in Firefox 162, asked of both
//! (wpt-results/lanes/str652/date-evidence/dateparts.txt, dateparts-firefox.txt, dateparts2.txt),
//! where they agree. Else ([ruling str652-74]):
//!
//! - The value is another one when a part is full or left, as in Firefox. Chrome's is with every
//!   digit: 0002, 0020, 0202 and 2021.
//! - An hour of 13 to 23 is an afternoon's, and one with no AM or PM counts as it stands, as in
//!   Firefox. A field that Chrome leaves empty has a value then. An hour that no clock has is two
//!   numbers, as in Chrome: 245 is a quarter to three.
//! - A year is full after four digits, as in Firefox, but the next part begins with the next digit
//!   only, so that Tab goes one part on, as in Chrome.
//! - A separator behind a digit goes to the next part, in neither browser.
//! - An empty part begins at its first number for the arrow up and at its last for the one down, a
//!   year at the present one, as in Chrome. Firefox's begin at today's.
//! - A month and a week have parts, as in Chrome.
//!
//! Behind the parts is the button that opens a picker, for the Tab key alone, as in both: a script
//! that goes from field to field counts it. No picker opens here.
//!
//! What he has typed is the control's editor text (dom.form_controls.UserEdit): the value's own
//! text, with nothing for a part that is empty.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const platform = @import("platform");
const form_associated = @import("../form_associated.zig");
const host_overrides = @import("html_core").window.host_overrides;
const platform_state = @import("../platform_state.zig");
const user_input = @import("../user_input.zig");

const Instance = runtime.Instance;
const Caret = dom.form_controls.PartsCaret;

/// `key` went down on `control`: whether it is one of a date and time control's. Its default action
/// is done then, the Tab key's among them, which goes through the parts.
pub fn keyDown(control: *Instance, key: user_input.Key, modifiers: user_input.Modifiers) bool {
    const kind = kindOf(control) orelse return false;
    if (modifiers.ctrl or modifiers.alt or modifiers.meta or form_associated.isDisabled(control)) return false;
    const caret = dom.form_controls.partsCaret(control) orelse return false;
    var state = State.of(control, kind, caret.*) catch return false;
    // One that is read-only has its parts to go through, and no button.
    const mutable = state.shape.has_button;
    const Named = enum { ArrowUp, ArrowDown, ArrowLeft, ArrowRight, Backspace, Delete, Tab, Enter };
    var is_done = true;
    const named = std.meta.stringToEnum(Named, key.key);
    if (state.isAtButton() and named != .Tab) return named != null or key.text != null;
    if (named) |name| switch (name) {
        .Tab => is_done = state.tab(!modifiers.shift),
        .Enter => return false,
        .ArrowLeft, .ArrowRight => _ = state.go(name == .ArrowRight),
        .ArrowUp, .ArrowDown => if (mutable) state.turn(name == .ArrowUp, presentYear(control)),
        .Backspace, .Delete => if (mutable) state.empty(),
    } else {
        const text = key.text orelse return false;
        if (text.len != 1) return false;
        switch (text[0]) {
            '0'...'9' => |c| if (mutable) state.digit(c - '0'),
            '/', '-', '.', ':', ',', ' ' => if (mutable) state.separate(),
            'a'...'z', 'A'...'Z' => |c| if (mutable) state.letter(std.ascii.toLower(c)),
            else => return false,
        }
    }
    state.store(control, caret);
    return is_done;
}

/// The focus comes to `element`: a date and time control is entered at its first part.
pub fn enter(element: *Instance) void {
    if (kindOf(element) == null) return;
    (dom.form_controls.partsCaret(element) orelse return).* = .{};
}

/// Shift and Tab brought the focus to `element`: at its button, or its last part.
pub fn enterFromEnd(element: *Instance) void {
    const caret = dom.form_controls.partsCaret(element) orelse return;
    const state = State.of(element, kindOf(element) orelse return, .{}) catch return;
    caret.* = .{ .part = if (state.shape.has_button) state.shape.count else state.shape.count - 1 };
}

/// The focus leaves `element`, or Enter was pressed in it: what has been typed into a part counts.
/// False for anything but a date and time control.
pub fn leave(element: *Instance) bool {
    const kind = kindOf(element) orelse return false;
    const caret = dom.form_controls.partsCaret(element) orelse return true;
    if (caret.digits == 0 and caret.letters == 0) return true;
    var state = State.of(element, kind, caret.*) catch return true;
    state.settle();
    state.store(element, caret);
    return true;
}

const Kind = enum { date, month, week, time, @"datetime-local" };

fn kindOf(element: *Instance) ?Kind {
    if (!form_associated.isInput(element)) return null;
    var buffer: [16]u8 = undefined;
    return std.meta.stringToEnum(Kind, form_associated.inputType(element, &buffer));
}

/// By the page's clock, where it is.
fn presentYear(control: *Instance) u32 {
    return @intCast(@max(platform.localDateTime(platform_state.clockOf(control.ctx).wallNow()).year, 1));
}

/// A part of the control: a number, or AM and PM.
const Part = enum {
    year,
    month,
    day,
    week,
    hour,
    minute,
    second,
    millisecond,
    half,

    /// How many digits fill it.
    fn width(self: Part) u8 {
        return switch (self) {
            .year => 4,
            .millisecond => 3,
            else => 2,
        };
    }

    /// The most that its digits can say. An hour is read as one of twenty-four.
    fn most(self: Part) u32 {
        return switch (self) {
            .year => 9999,
            .hour => 23,
            else => self.ends(false).last,
        };
    }

    fn ends(self: Part, halves: bool) Ends {
        return switch (self) {
            .year => .{ .first = 1, .last = 275_760 },
            .month => .{ .first = 1, .last = 12 },
            .day => .{ .first = 1, .last = 31 },
            .week => .{ .first = 1, .last = 53 },
            .hour => if (halves) .{ .first = 1, .last = 12 } else .{ .first = 0, .last = 23 },
            .minute, .second => .{ .first = 0, .last = 59 },
            .millisecond => .{ .first = 0, .last = 999 },
            .half => .{ .first = 0, .last = 1 },
        };
    }
};

const Ends = struct { first: u32, last: u32 };

/// The numbers of the parts, as they are shown: an hour is one of 1 to 12 where the day has halves,
/// whose number is 0 for AM. Null for an empty part.
const Numbers = std.EnumArray(Part, ?u32);

/// How a language writes a date and a time.
pub const Format = struct {
    order: enum { mdy, dmy, ymd },
    /// Its clock has twelve hours, and the time AM or PM.
    halves: bool = false,
    /// Those are before the hour.
    half_first: bool = false,
};

/// The format of the language `tag` (BCP 47), by CLDR as ICU 78 has it in Chrome 160, which lays its
/// controls out by the short format (wpt-results/lanes/str652/date-evidence/orders.txt). As in the
/// engine, what is no language is English of the United States.
pub fn formatOf(tag: []const u8) Format {
    var subtags = std.mem.splitScalar(u8, tag, '-');
    const language = subtags.first();
    var region: []const u8 = "";
    while (subtags.next()) |subtag| {
        if (subtag.len == 2) {
            region = subtag;
            break;
        }
        if (std.ascii.eqlIgnoreCase(subtag, "Hant")) region = "TW";
    }
    for ([_]bool{ true, false }) |with_region| for (formats) |row| {
        const format, const tags = row;
        var each = std.mem.tokenizeScalar(u8, tags, ' ');
        while (each.next()) |one| {
            const at = std.mem.indexOfScalar(u8, one, '-');
            if ((at != null) != with_region) continue;
            if (!std.ascii.eqlIgnoreCase(one[0 .. at orelse one.len], language)) continue;
            if (at == null or std.ascii.eqlIgnoreCase(one[at.? + 1 ..], region)) return format;
        }
    };
    return .{ .order = .mdy, .halves = true };
}

/// The languages by their format, and the regions where one has another.
const formats = [_]struct { Format, []const u8 }{
    .{ .{ .order = .mdy, .halves = true }, "en fil es-PA es-PR sd-IN" },
    .{ .{ .order = .dmy, .halves = true }, "ak am ar bn el gu hi kn ml mr ms ta te ur " ++
        "en-AE en-AG en-AU en-BB en-BM en-BS en-CY en-DM en-ER en-FJ en-FM en-GD en-GH en-GM en-GY en-HK en-IN en-JM en-KI en-KN en-KY en-LC en-LR en-LS en-MO en-MW en-MY en-NA en-NZ en-PG en-PK en-PW en-SB en-SD en-SG en-SL en-SS en-SZ en-TC en-TO en-TT en-VC en-VG en-VU en-WS en-ZM " ++
        "es-AR es-BO es-CL es-CO es-CR es-CU es-DO es-EC es-GT es-HN es-MX es-NI es-PE es-PH es-PY es-SV es-US es-UY es-VE fr-DJ fr-DZ fr-MR fr-SY fr-TD fr-TN fr-VU pa-PK pt-MO tr-CY" },
    .{ .{ .order = .dmy, .halves = true, .half_first = true }, "zh-HK zh-MO zh-SG" },
    .{ .{ .order = .dmy }, "bg ca cs da de es et fi fr he hr id it lv nb nl no pl pt ro ru sk sl sr sw th tr uk vi ar-IL ar-KM ar-MA " ++
        "en-AI en-AT en-BE en-BW en-BZ en-CC en-CH en-CK en-CM en-CX en-CZ en-DE en-DG en-DK en-EE en-ES en-FI en-FK en-FR en-GB en-GE en-GG en-GI en-GS en-HU en-ID en-IE en-IL en-IM en-IO en-IT en-JE en-KE en-LT en-LV en-MG en-MS en-MT en-MU en-MV en-NF en-NG en-NL en-NO en-NR en-NU en-PL en-PN en-PT en-RO en-RW en-SC en-SH en-SI en-SK en-SX en-TK en-TV en-TZ en-UA en-UG en-ZW " ++
        "kk-CN ms-ID sv-AX sv-FI ta-LK" },
    .{ .{ .order = .ymd, .halves = true }, "pa sd kok af-NA en-CA" },
    .{ .{ .order = .ymd, .halves = true, .half_first = true }, "ko zh-MY zh-TW" },
    .{ .{ .order = .ymd }, "af az bs fa hu ja kk lt sv uz zh en-JP en-SE en-ZA fr-CA ko-CN" },
    .{ .{ .order = .mdy }, "en-BI" },
};

/// The parts that a control shows, in the order in which the user goes through them.
const Shape = struct {
    kind: Kind,
    format: Format,
    list: [8]Part = undefined,
    count: u8 = 0,
    /// Behind them.
    has_button: bool = false,
    /// How far an arrow goes in the minutes and in the seconds.
    minutes: u32 = 1,
    seconds: u32 = 1,
    /// The numbers of `min` and `max`.
    low: Numbers = .initFill(null),
    high: Numbers = .initFill(null),

    /// `step`: the allowed value step, in milliseconds, where `kind` has a time.
    fn of(kind: Kind, format: Format, step: u64, low: []const u8, high: []const u8) Shape {
        var self: Shape = .{ .kind = kind, .format = format };
        self.low = self.read(low);
        self.high = self.read(high);
        if (kind == .date or kind == .@"datetime-local") self.add(&@as([3]Part, switch (format.order) {
            .mdy => .{ .month, .day, .year },
            .dmy => .{ .day, .month, .year },
            .ymd => .{ .year, .month, .day },
        }));
        if (kind == .month or kind == .week) {
            const part: Part = if (kind == .month) .month else .week;
            self.add(&@as([2]Part, if (format.order == .ymd) .{ .year, part } else .{ part, .year }));
        }
        if (!self.hasTime()) return self;
        if (format.halves and format.half_first) self.add(&.{.half});
        self.add(&.{ .hour, .minute });
        // Seconds that no step moves are the value's own, and no part to go to.
        if (step % 60_000 != 0) self.add(&.{.second});
        if (step % 1000 != 0) self.add(&.{.millisecond});
        if (format.halves and !format.half_first) self.add(&.{.half});
        if (step % 60_000 == 0 and step < 3_600_000 and 3_600_000 % step == 0) self.minutes = @intCast(step / 60_000);
        if (step % 1000 == 0 and step < 60_000 and 60_000 % step == 0) self.seconds = @intCast(step / 1000);
        return self;
    }

    fn add(self: *Shape, parts: []const Part) void {
        for (parts) |part| {
            self.list[self.count] = part;
            self.count += 1;
        }
    }

    fn has(self: *const Shape, part: Part) bool {
        return std.mem.indexOfScalar(Part, self.list[0..self.count], part) != null;
    }

    fn hasTime(self: *const Shape) bool {
        return self.kind == .time or self.kind == .@"datetime-local";
    }

    /// The numbers of `text`: a value of the control, or its parts as `write` has them.
    fn read(self: *const Shape, text: []const u8) Numbers {
        var numbers: Numbers = .initFill(null);
        if (text.len == 0) return numbers;
        var time = text;
        if (self.kind != .time) {
            const end = std.mem.indexOfScalar(u8, text, 'T') orelse text.len;
            time = text[@min(end + 1, text.len)..];
            var fields = std.mem.splitScalar(u8, text[0..end], '-');
            numbers.set(.year, numberOf(fields.first()));
            const next = fields.next() orelse "";
            if (self.kind == .week) numbers.set(.week, numberOf(std.mem.trimStart(u8, next, "W"))) else numbers.set(.month, numberOf(next));
            numbers.set(.day, numberOf(fields.next() orelse ""));
        }
        if (!self.hasTime()) return numbers;
        var fields = std.mem.splitScalar(u8, time, ':');
        self.readHour(&numbers, fields.first());
        numbers.set(.minute, numberOf(fields.next() orelse ""));
        var seconds = std.mem.splitScalar(u8, fields.next() orelse "", '.');
        numbers.set(.second, numberOf(seconds.first()));
        const fraction = seconds.next() orelse "";
        if (numberOf(fraction)) |n| numbers.set(.millisecond, switch (fraction.len) {
            1 => n * 100,
            2 => n * 10,
            else => n,
        });
        return numbers;
    }

    /// `text`: an hour of the value's twenty-four, or one as it is shown, with its half behind it.
    fn readHour(self: *const Shape, numbers: *Numbers, text: []const u8) void {
        const digits = std.mem.trimEnd(u8, text, "ap?");
        const hour = numberOf(digits);
        if (digits.len != text.len) {
            numbers.set(.hour, hour);
            numbers.set(.half, switch (text[text.len - 1]) {
                'a' => 0,
                'p' => 1,
                else => null,
            });
        } else if (self.format.halves) {
            if (hour) |h| self.setHourOfDay(numbers, h);
        } else numbers.set(.hour, hour);
    }

    fn setHourOfDay(self: *const Shape, numbers: *Numbers, hour: u32) void {
        if (!self.format.halves) return numbers.set(.hour, hour);
        numbers.set(.hour, (hour + 11) % 12 + 1);
        numbers.set(.half, hour / 12);
    }

    /// Null while an hour or its half is missing.
    fn hourOfDay(self: *const Shape, numbers: *const Numbers) ?u32 {
        const hour = numbers.get(.hour) orelse return null;
        return if (self.format.halves) hour % 12 + 12 * (numbers.get(.half) orelse return null) else hour;
    }

    /// The parts as a text for `read`, or (`is_value`) the value that they are. Empty where every part
    /// is, and for a value that lacks one.
    fn write(self: *const Shape, numbers: *const Numbers, is_value: bool, buffer: *[64]u8) []const u8 {
        var filled: usize = 0;
        for (self.list[0..self.count]) |part| filled += @intFromBool(numbers.get(part) != null);
        if (filled == 0 or (is_value and filled != self.count)) return "";
        var writer: std.Io.Writer = .fixed(buffer);
        self.writeTo(&writer, numbers, is_value) catch return "";
        return writer.buffered();
    }

    fn writeTo(self: *const Shape, writer: *std.Io.Writer, numbers: *const Numbers, is_value: bool) !void {
        if (self.kind != .time) {
            try put(writer, numbers.get(.year), 4);
            try writer.writeAll(if (self.kind == .week) "-W" else "-");
            try put(writer, numbers.get(if (self.kind == .week) .week else .month), 2);
            if (self.kind == .date or self.kind == .@"datetime-local") {
                try writer.writeByte('-');
                try put(writer, numbers.get(.day), 2);
            }
        }
        if (!self.hasTime()) return;
        if (self.kind != .time) try writer.writeByte('T');
        if (is_value) {
            try put(writer, self.hourOfDay(numbers), 2);
        } else {
            try put(writer, numbers.get(.hour), 2);
            if (self.format.halves) try writer.writeByte(if (numbers.get(.half)) |half| if (half == 0) 'a' else 'p' else '?');
        }
        try writer.writeByte(':');
        try put(writer, numbers.get(.minute), 2);
        // As in Chrome, seconds that are none are not said.
        const second, const millisecond = .{ numbers.get(.second), numbers.get(.millisecond) };
        const fraction = if (is_value) (millisecond orelse 0) != 0 else millisecond != null;
        if (!(if (is_value) fraction or (second orelse 0) != 0 else fraction or second != null)) return;
        try writer.writeByte(':');
        try put(writer, if (is_value) second orelse 0 else second, 2);
        if (!fraction) return;
        try writer.writeByte('.');
        try put(writer, millisecond, 3);
    }

    /// Where the arrows go in `part`: `min` and `max` bound a year, and what is below it where they
    /// are in the same one.
    fn arrowEnds(self: *const Shape, part: Part) Ends {
        const usual = part.ends(self.format.halves);
        const low, const high = .{ &self.low, &self.high };
        const bounded: Ends = switch (part) {
            .year => .{ .first = low.get(.year) orelse usual.first, .last = high.get(.year) orelse usual.last },
            .month, .week, .day => bounded: {
                if (low.get(.year) == null or low.get(.year) != high.get(.year)) return usual;
                if (part == .day and low.get(.month) != high.get(.month)) return usual;
                break :bounded .{ .first = low.get(part) orelse return usual, .last = high.get(part) orelse return usual };
            },
            else => return usual,
        };
        return if (bounded.first <= bounded.last) bounded else usual;
    }
};

fn numberOf(text: []const u8) ?u32 {
    return if (text.len == 0) null else std.fmt.parseInt(u32, text, 10) catch null;
}

fn put(writer: *std.Io.Writer, number: ?u32, width: usize) !void {
    if (number) |n| try writer.print("{[n]d:0>[width]}", .{ .n = n, .width = width });
}

/// What the control shows, and where the user is in it.
const State = struct {
    shape: Shape,
    numbers: Numbers,
    caret: Caret,

    fn of(control: *Instance, kind: Kind, caret: Caret) !State {
        const allocator = control.ctx.allocator;
        var languages = try host_overrides.platformLanguages(allocator);
        defer languages.deinit(allocator);
        var text = (try dom.form_controls.editorText(control)) orelse return error.NoText;
        defer text.deinit(allocator);
        var shape: Shape = .of(kind, formatOf(languages.first()), stepOf(control), attribute(control, "min"), attribute(control, "max"));
        shape.has_button = !form_associated.hasAttribute(control, "readonly");
        // The type may have changed since.
        const kept: Caret = if (caret.part < shape.count + @intFromBool(shape.has_button)) caret else .{};
        var state: State = .{ .shape = shape, .numbers = shape.read(text.asSlice()), .caret = kept };
        // Parts that make no value, of a control that has one: its value attribute gave it that since.
        var value = try interfaces.HTMLInputElement.get_value(control);
        defer value.deinit(allocator);
        var buffer: [64]u8 = undefined;
        if (value.asSlice().len != 0 and shape.write(&state.numbers, true, &buffer).len == 0) state.numbers = shape.read(value.asSlice());
        return state;
    }

    /// Give the control what the state is by now, and the page the events of a value that is another
    /// one: `input` and `change`, as in both browsers.
    fn store(self: *const State, control: *Instance, caret: *Caret) void {
        const allocator = control.ctx.allocator;
        caret.* = self.caret;
        var before = (dom.form_controls.editorText(control) catch return) orelse return;
        defer before.deinit(allocator);
        var old = interfaces.HTMLInputElement.get_value(control) catch return;
        defer old.deinit(allocator);
        var text_buffer: [64]u8 = undefined;
        var value_buffer: [64]u8 = undefined;
        const text = self.shape.write(&self.numbers, false, &text_buffer);
        const value = if (self.isTyping()) old.asSlice() else self.shape.write(&self.numbers, true, &value_buffer);
        // What a key has not changed is no edit.
        const shown = self.shape.read(before.asSlice());
        if (std.meta.eql(shown, self.numbers) and (std.mem.eql(u8, value, old.asSlice()) or self.isTyping())) return;
        if (!(dom.form_controls.userEdit(control, .{ .text = text, .selection_start = 0, .selection_end = 0, .value = value }) catch return)) return;
        var new = interfaces.HTMLInputElement.get_value(control) catch return;
        defer new.deinit(allocator);
        if (std.mem.eql(u8, new.asSlice(), old.asSlice())) return;
        form_associated.fireSimpleEvent(control, "input", .{ .bubbles = true, .composed = true }) catch {};
        dom.form_controls.setUserValidity(control, true) catch {};
        form_associated.fireSimpleEvent(control, "change", .{ .bubbles = true }) catch {};
    }

    fn isAtButton(self: *const State) bool {
        return self.caret.part == self.shape.count;
    }

    fn part(self: *const State) Part {
        return self.shape.list[self.caret.part];
    }

    /// The part has less than it takes, or a month that more letters may change: the value waits.
    fn isTyping(self: *const State) bool {
        return self.caret.letters != 0 or (self.caret.digits != 0 and self.caret.digits < self.part().width());
    }

    /// Go to the next part, or the one before: whether there is one.
    fn go(self: *State, forward: bool) bool {
        self.settle();
        if (if (forward) self.caret.part + 1 == self.shape.count else self.caret.part == 0) return false;
        self.caret = .{ .part = if (forward) self.caret.part + 1 else self.caret.part - 1 };
        return true;
    }

    /// `go` for the Tab key: to the button behind the last part too, and back.
    fn tab(self: *State, forward: bool) bool {
        if (self.isAtButton()) {
            if (forward) return false;
            self.caret = .{ .part = self.shape.count - 1 };
            return true;
        }
        if (self.go(forward)) return true;
        if (!forward or !self.shape.has_button) return false;
        self.caret = .{ .part = self.shape.count };
        return true;
    }

    /// What was typed into the part is its number now, as near as it has one.
    fn settle(self: *State) void {
        const digits = self.caret.digits;
        self.caret.digits = 0;
        self.caret.letters = 0;
        if (digits == 0) return;
        const at = self.part();
        const typed = self.numbers.get(at) orelse return;
        if (at == .hour) return self.setHour(typed);
        const ends = at.ends(self.shape.format.halves);
        self.numbers.set(at, if (typed >= ends.first) @min(typed, ends.last) else if (digits == at.width()) ends.first else null);
    }

    /// `hour` as it was typed. One of 1 to 12 stays in the half that it is in, and is one of the day's
    /// where there is none.
    fn setHour(self: *State, hour: u32) void {
        const has_half = self.numbers.get(.half) != null;
        if (self.shape.format.halves and has_half and hour >= 1 and hour <= 12) return self.numbers.set(.hour, hour);
        self.shape.setHourOfDay(&self.numbers, hour);
    }

    fn digit(self: *State, typed: u32) void {
        // Before the hour, as in Korean, AM and PM are passed over.
        if (self.part() == .half and !(self.shape.format.half_first and self.go(true))) return;
        // A year of four digits, and one more: the next part's, or another year's.
        if (self.caret.digits == self.part().width() and !self.go(true)) self.caret.digits = 0;
        if (self.caret.letters != 0) self.settle();
        const at = self.part();
        const number = if (self.caret.digits == 0) typed else self.numbers.get(at).? * 10 + typed;
        if (at == .hour and number > at.most()) {
            // 2 and 4: the hour is two.
            return if (self.go(true)) self.digit(typed);
        }
        self.numbers.set(at, number);
        self.caret.digits += 1;
        if (self.caret.digits < at.width() and number * 10 <= at.most()) return;
        if (at == .year) return;
        self.caret.digits = at.width();
        _ = self.go(true);
        self.caret.from_two = at == .hour and self.shape.format.halves and number >= 20;
    }

    /// A separator: behind a digit or a letter, to the next part.
    fn separate(self: *State) void {
        if (self.caret.digits != 0 or self.caret.letters != 0) _ = self.go(true);
    }

    fn letter(self: *State, typed: u8) void {
        if (self.shape.kind == .month and self.part() == .month) return self.monthLetter(typed);
        if ((typed != 'a' and typed != 'p') or !self.shape.has(.half)) return;
        switch (self.part()) {
            .hour, .minute, .second, .millisecond, .half => {},
            else => return,
        }
        if (self.caret.from_two and self.part() == .minute and self.caret.digits == 1) {
            // 2, 3, 0 and p: no half has an hour of 23. It is half past two.
            const hour = self.shape.hourOfDay(&self.numbers).?;
            self.numbers.set(.minute, (hour - 20) * 10 + self.numbers.get(.minute).?);
            self.numbers.set(.hour, 2);
        }
        self.settle();
        self.numbers.set(.half, @intFromBool(typed == 'p'));
        self.caret = .{ .part = @intCast(std.mem.indexOfScalar(Part, self.shape.list[0..self.shape.count], .half).?) };
    }

    /// The month whose English name has the letters typed so far and this one, or begins with it.
    fn monthLetter(self: *State, typed: u8) void {
        const names = [_][]const u8{ "january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december" };
        const letters = self.caret.letters;
        const so_far = if (letters == 0) "" else names[self.numbers.get(.month).? - 1][0..letters];
        for ([_][]const u8{ so_far, "" }) |prefix| for (names, 1..) |name, month| {
            if (name.len <= prefix.len or !std.mem.startsWith(u8, name, prefix) or name[prefix.len] != typed) continue;
            self.numbers.set(.month, @intCast(month));
            self.caret.digits = 0;
            self.caret.letters = @intCast(prefix.len + 1);
            return;
        };
    }

    fn empty(self: *State) void {
        self.numbers.set(self.part(), null);
        self.caret = .{ .part = self.caret.part };
    }

    /// An arrow: up, or down. `year`: the present one, at which an empty year begins.
    fn turn(self: *State, up: bool, year: u32) void {
        self.settle();
        const at = self.part();
        const halves = self.shape.format.halves;
        const ends = self.shape.arrowEnds(at);
        const now = self.numbers.get(at) orelse {
            const first = if (at == .year) std.math.clamp(year, ends.first, ends.last) else if (up) ends.first else ends.last;
            return if (at == .hour) self.setHour(first) else self.numbers.set(at, first);
        };
        self.numbers.set(at, switch (at) {
            .year => if (up) @min(@max(now + 1, ends.first), ends.last) else @max(@min(now -| 1, ends.last), ends.first),
            // Past the hours of one half it is the other, as in Chrome.
            .hour => return if (halves and self.numbers.get(.half) == null) self.numbers.set(at, around(now, up, ends)) else self.shape.setHourOfDay(&self.numbers, around(self.shape.hourOfDay(&self.numbers).?, up, .{ .first = 0, .last = 23 })),
            .minute => stepped(now, up, self.shape.minutes, self.shape.low.get(.minute) orelse 0),
            .second => stepped(now, up, self.shape.seconds, self.shape.low.get(.second) orelse 0),
            else => around(now, up, ends),
        });
    }
};

/// One on from `now`, or back, and from an end to the other.
fn around(now: u32, up: bool, ends: Ends) u32 {
    if (up) return if (now >= ends.last) ends.first else @max(now + 1, ends.first);
    return if (now <= ends.first) ends.last else @min(now - 1, ends.last);
}

/// The next of the numbers under 60 that are `step` from one another, one of them being `base`; or
/// the one before.
fn stepped(now: u32, up: bool, step: u32, base: u32) u32 {
    const first = base % step;
    if (up) {
        const next = if (now < first) first else now + step - (now - first) % step;
        return if (next > 59) first else next;
    }
    return if (now <= first) 59 - (59 - first) % step else now - 1 - (now - 1 - first) % step;
}

/// The allowed value step in milliseconds (HTML 4.10.5.3.8): a minute by default.
fn stepOf(control: *Instance) u64 {
    const step = dom.reflection.parseFloatingPoint(attribute(control, "step")) orelse return 60_000;
    return if (step > 0 and step < 1e9) @max(@as(u64, @intFromFloat(@round(step * 1000))), 1) else 60_000;
}

/// Borrowed: read before anything of the page runs.
fn attribute(control: *Instance, comptime name: []const u8) []const u8 {
    const data = dom.element_data.of(control) orelse return "";
    return (data.attributeAt(data.indexOfLocal(name) orelse return "") orelse return "").value;
}

test "State: digits, separators and letters, in the order of three languages" {
    const Row = struct { Kind, []const u8, []const u8, []const u8 };
    for ([_]Row{
        .{ .date, "en-US", "01022021", "2021-01-02" },
        .{ .date, "en-US", "01/02/2021", "2021-01-02" },
        .{ .date, "en-US", "1/2/2021", "2021-01-02" },
        .{ .date, "en-GB", "01022021", "2021-02-01" },
        .{ .date, "de", "1.2.2021", "2021-02-01" },
        .{ .date, "sv-SE", "2021-02-01", "2021-02-01" },
        .{ .date, "en-US", "0102", "" },
        .{ .date, "en-US", "02312021", "2021-02-31" },
        .{ .date, "en-US", "010220212022", "2022-01-02" },
        .{ .month, "en-US", "mar-2021", "2021-03" },
        .{ .month, "en-US", "jul-2021", "2021-07" },
        .{ .month, "ja", "202107", "2021-07" },
        .{ .week, "en-US", "92021", "2021-W09" },
        .{ .week, "en-US", "552021", "2021-W53" },
        .{ .time, "en-US", "1122", "11:22" },
        .{ .time, "en-US", "0:30a", "00:30" },
        .{ .time, "en-US", "2130", "21:30" },
        .{ .time, "en-US", "230p", "14:30" },
        .{ .time, "en-US", "245pm", "14:45" },
        .{ .time, "en-US", "22:05", "22:05" },
        .{ .time, "de", "2130", "21:30" },
        .{ .time, "de", "0:5:", "00:05" },
        .{ .time, "ko", "0330p", "15:30" },
        .{ .@"datetime-local", "en-US", "010220210304p", "2021-01-02T15:04" },
        .{ .@"datetime-local", "sv", "2021-01-02 15:04", "2021-01-02T15:04" },
    }) |row| {
        const kind, const language, const keys, const expected = row;
        errdefer std.debug.print("{t} {s} {s}\n", .{ kind, language, keys });
        const shape: Shape = .of(kind, formatOf(language), 60_000, "", "");
        var state: State = .{ .shape = shape, .numbers = shape.read(""), .caret = .{} };
        for (keys) |key| {
            switch (key) {
                '0'...'9' => state.digit(key - '0'),
                'a'...'z' => state.letter(key),
                else => state.separate(),
            }
            // What a control keeps between two keys is the text.
            var buffer: [64]u8 = undefined;
            try std.testing.expectEqualDeep(state.numbers, shape.read(shape.write(&state.numbers, false, &buffer)));
        }
        var buffer: [64]u8 = undefined;
        try std.testing.expectEqualStrings(expected, shape.write(&state.numbers, true, &buffer));
    }
}

test "State: the arrows of a part, by its ends, by the step, and by min and max" {
    const Row = struct { Kind, u64, []const u8, []const u8, []const u8, u8, bool, []const u8 };
    for ([_]Row{
        .{ .date, 0, "", "", "2021-12-06", 0, true, "2021-01-06" },
        .{ .date, 0, "", "", "2021-01-06", 0, false, "2021-12-06" },
        .{ .date, 0, "", "", "-01-06", 2, false, "2026-01-06" },
        .{ .date, 0, "2020-06-10", "2020-09-20", "-07-06", 2, true, "2020-07-06" },
        .{ .date, 0, "2020-06-10", "2020-09-20", "2020-09-06", 0, true, "2020-06-06" },
        .{ .date, 0, "2020-06-10", "2020-06-20", "2020-06-20", 1, true, "2020-06-10" },
        .{ .date, 0, "2030-06-10", "", "-06-20", 2, true, "2030-06-20" },
        .{ .time, 60_000, "", "", "23:59", 0, true, "00:59" },
        .{ .time, 60_000, "", "", "00:00", 0, false, "23:00" },
        .{ .time, 60_000, "", "", "10:59", 1, true, "10:00" },
        .{ .time, 900_000, "", "", "10:15", 1, true, "10:30" },
        .{ .time, 900_000, "", "", "10:50", 1, true, "10:00" },
        .{ .time, 900_000, "", "", "10:00", 1, false, "10:45" },
        .{ .time, 900_000, "09:05", "", "10:05", 1, false, "10:50" },
        .{ .time, 10_000, "", "", "10:00:55", 2, true, "10:00" },
        .{ .time, 60_000, "", "", "10:00", 2, true, "22:00" },
        .{ .time, 60_000, "", "", "10:11:12", 1, true, "10:12:12" },
    }) |row| {
        const kind, const step, const low, const high, const before, const part, const up, const expected = row;
        errdefer std.debug.print("{s} {d} {}\n", .{ before, part, up });
        const shape: Shape = .of(kind, formatOf("en-US"), step, low, high);
        var state: State = .{ .shape = shape, .numbers = shape.read(before), .caret = .{ .part = part } };
        state.turn(up, 2026);
        var buffer: [64]u8 = undefined;
        try std.testing.expectEqualStrings(expected, shape.write(&state.numbers, true, &buffer));
    }
}

test "formatOf: by the region, by the language, and as in the United States" {
    for ([_]struct { []const u8, Format }{
        .{ "en-US", .{ .order = .mdy, .halves = true } },
        .{ "en-gb", .{ .order = .dmy } },
        .{ "zh-Hant-HK", .{ .order = .dmy, .halves = true, .half_first = true } },
        .{ "zh-Hant", .{ .order = .ymd, .halves = true, .half_first = true } },
        .{ "sr-Latn-RS", .{ .order = .dmy } },
        // A machine that says nothing of its language.
        .{ "", .{ .order = .mdy, .halves = true } },
        .{ "C", .{ .order = .mdy, .halves = true } },
        .{ "POSIX", .{ .order = .mdy, .halves = true } },
    }) |row| try std.testing.expectEqual(row[1], formatOf(row[0]));
}
