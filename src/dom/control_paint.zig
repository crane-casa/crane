//! What a control of a form shows, for a picture of the page (box_paint.zig; GitHub #717): whether it is ticked, how far a slider is along, what a drop-down box says. How that looks is
//! src/picture/box/controls.zig's, and where a text stands the layout's.

const std = @import("std");
const css = @import("css");
const platform = @import("platform");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const box_picture = @import("box_picture");
const a11y = @import("accessibility.zig");
const box_paint = @import("box_paint.zig");
const bridge = @import("instance_bridge.zig");
const control_labels = @import("control_labels.zig");
const element_data = @import("element_data.zig");
const form_controls = @import("form_controls.zig");
const html_pseudo_classes = @import("html_pseudo_classes.zig");
const option_list = @import("option_list.zig");
const generated_text = @import("style/generated_text.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Error = box_paint.Error;
const Instance = runtime.Instance;
const controls = box_picture.controls;

const Kind = enum { checkbox, radio, range, color, text, date, file, button, progress, meter, select, area };

/// What `element` is; null for no control.
pub fn kindOf(element: *Instance) ?Kind {
    const data = element_data.of(element) orelse return null;
    if (data.name.is(.html, "input")) {
        const given = a11y.attribute(element, "type") orelse return .text;
        const Pair = struct { []const u8, Kind };
        for ([_]Pair{
            .{ "checkbox", .checkbox }, .{ "radio", .radio },         .{ "range", .range },  .{ "color", .color }, .{ "file", .file },
            .{ "submit", .button },     .{ "button", .button },       .{ "reset", .button }, .{ "date", .date },   .{ "month", .date },
            .{ "week", .date },         .{ "datetime-local", .date }, .{ "time", .date },
        }) |pair| if (std.ascii.eqlIgnoreCase(given, pair[0])) return pair[1];
        return if (std.ascii.eqlIgnoreCase(given, "image") or std.ascii.eqlIgnoreCase(given, "hidden")) null else .text;
    }
    if (data.name.is(.html, "button")) return .button;
    if (data.name.is(.html, "select")) return .select;
    if (data.name.is(.html, "textarea")) return .area;
    if (data.name.is(.html, "progress")) return .progress;
    if (data.name.is(.html, "meter")) return .meter;
    return null;
}

/// Whether the page leaves its look to the browser (CSS UI 4 7.2: a "devolvable widget" is none once the page says something of its background or its borders).
pub fn isNative(element: *Instance, style: *const ComputedStyle, kind: Kind) bool {
    if (!hasParts(style, kind)) return false;
    return switch (kind) {
        .checkbox, .radio, .range => true,
        // (`menulist-button` is a drop-down box in a frame of the page's, and says nothing of any other control.)
        else => !style.flags.has_own_look and !(kind == .select and style.keyword(.appearance) == .menulist_button and !isListBox(element)),
    };
}

/// Whether the parts of it that the browser draws are there, whatever frame they are in. (`base-select` says something of a select alone, and is `auto` for any other: CSS Forms 1.)
fn hasParts(style: *const ComputedStyle, kind: Kind) bool {
    const value = style.keyword(.appearance);
    return value != .none and (value != .base_select or kind != .select);
}

pub fn isDisabled(element: *Instance) bool {
    return html_pseudo_classes.matches(element, .disabled);
}

/// What is in the box of `element`, but for its letters.
pub fn contents(it: *const box_picture.Asked, element: *Instance, kind: Kind) Error!void {
    const is_disabled = isDisabled(element);
    const state: controls.State = .{ .is_disabled = is_disabled, .is_checked = html_pseudo_classes.matches(element, .checked), .is_mixed = html_pseudo_classes.matches(element, .indeterminate) };
    switch (kind) {
        .checkbox => if (it.is_native) try controls.checkbox(it, state),
        .radio => if (it.is_native) try controls.radio(it, .{ .is_disabled = state.is_disabled, .is_checked = state.is_checked }),
        .range => {
            const now = interfaces.HTMLInputElement.get_valueAsNumber(element) catch 50;
            const least = numberOf(element, "min") orelse 0;
            const most = numberOf(element, "max") orelse 100;
            const ticks = if (it.is_native and most > least) try ticksOf(it.scratch, element, least, most) else &.{};
            try controls.slider(it, if (most > least) (now - least) / (most - least) else 0, ticks, .{ .is_disabled = state.is_disabled });
        },
        .progress => {
            const position = interfaces.HTMLProgressElement.get_position(element) catch -1;
            try controls.progress(it, if (position < 0) null else position);
        },
        .meter => try meter(it, element),
        .color => {
            var value = interfaces.HTMLInputElement.get_value(element) catch return;
            defer value.deinit(element.ctx.allocator);
            const text = value.asSlice();
            if (text.len == 7 and text[0] == '#') if (std.fmt.parseInt(u24, text[1..], 16)) |rgb| try controls.swatch(it, .hex(rgb)) else |_| {};
        },
        .select => if (hasParts(it.style, kind) and !isListBox(element)) try controls.arrow(it, it.style.keyword(.direction) == .rtl, is_disabled),
        .area => if (it.style.keyword(.resize) != .none) try controls.grip(it),
        else => {},
    }
}

/// How far along a slider the values are that its `list` suggests (HTML 4.10.5.1.13 has one in its example; Chrome, Firefox and Safari have them all).
fn ticksOf(scratch: Allocator, element: *Instance, least: f64, most: f64) Error![]const f64 {
    if (a11y.attribute(element, "list") == null) return &.{};
    const list = (interfaces.HTMLInputElement.get_list(element) catch return &.{}) orelse return &.{};
    const all = bridge.getNodeBase(list) orelse return &.{};
    const says_any = if (a11y.attribute(element, "step")) |said| std.ascii.eqlIgnoreCase(said, "any") else false;
    const step: ?f64 = if (says_any) null else if (numberOf(element, "step")) |said| (if (said > 0) said else 1) else 1;
    const base = numberOf(element, "min") orelse numberOf(element, "value") orelse 0;
    var ticks: std.ArrayList(f64) = .empty;
    var at = all.firstChild();
    while (at) |node| {
        at = node.firstChild() orelse node.next_sibling orelse up: {
            var around = node.parent_node;
            while (around) |outer| : (around = outer.parent_node) {
                if (outer == all) break :up null;
                if (outer.next_sibling) |sibling| break :up sibling;
            }
            break :up null;
        };
        const option = bridge.getInstanceTyped(Instance, node) orelse continue;
        const data = element_data.of(option) orelse continue;
        if (!data.name.is(.html, "option") or isDisabled(option)) continue;
        var value = interfaces.HTMLOptionElement.get_value(option) catch continue;
        defer value.deinit(option.ctx.allocator);
        const number = std.fmt.parseFloat(f64, value.asSlice()) catch continue;
        if (number < least or number > most) continue;
        // (Nor has one that it cannot have, as in the three: "step mismatch", 4.10.5.3.8.)
        if (step) |one| if (@abs((number - base) / one - @round((number - base) / one)) > 1e-9) continue;
        try ticks.append(scratch, (number - least) / (most - least));
    }
    return ticks.items;
}

/// What a recording with `controls` is started with (HTML 4.8.11.13), while it stands still.
pub fn player(it: *const box_picture.Asked, element: *Instance) Error!void {
    const data = element_data.of(element) orelse return;
    const is_video = data.name.is(.html, "video");
    if (!is_video and !data.name.is(.html, "audio") or a11y.attribute(element, "controls") == null) return;
    if (is_video and !(interfaces.HTMLMediaElement.get_paused(element) catch true)) return;
    try controls.player(it, is_video);
}

fn isListBox(element: *Instance) bool {
    const data = element_data.of(element) orelse return false;
    return @import("selector_matching.zig").selectKindOf(data) == .list_box;
}

/// HTML 15.5.18: "a meter ... with an optimum in one of three regions".
fn meter(it: *const box_picture.Asked, element: *Instance) Error!void {
    const M = interfaces.HTMLMeterElement;
    const least = M.get_min(element) catch return;
    const most = M.get_max(element) catch return;
    const now = M.get_value(element) catch return;
    const low = M.get_low(element) catch return;
    const high = M.get_high(element) catch return;
    const best = M.get_optimum(element) catch return;
    const regionOf = struct {
        fn of(value: f64, lower: f64, upper: f64) i8 {
            return if (value < lower) 0 else if (value > upper) 2 else 1;
        }
    }.of;
    const own = regionOf(now, low, high);
    const wanted = regionOf(best, low, high);
    const share = if (most > least) (now - least) / (most - least) else 0;
    try controls.meter(it, share, if (own == wanted) .good else if (@abs(own - wanted) == 1) .so_so else .bad);
}

fn numberOf(element: *Instance, name: []const u8) ?f64 {
    const n = std.fmt.parseFloat(f64, a11y.attribute(element, name) orelse return null) catch return null;
    return if (std.math.isFinite(n)) n else null;
}

/// What it says that is no text of the layout's, into `out`; false: nothing.
pub fn label(element: *Instance, allocator: Allocator, out: *std.ArrayList(u8)) Allocator.Error!bool {
    switch (kindOf(element) orelse return false) {
        .text => {
            if (!html_pseudo_classes.matches(element, .placeholder_shown)) return false;
            // 4.10.5.3.10: "strip newlines".
            for (a11y.attribute(element, "placeholder") orelse return false) |byte| if (byte != '\n' and byte != '\r') try out.append(allocator, byte);
        },
        .area => {
            if (!html_pseudo_classes.matches(element, .placeholder_shown)) return false;
            // 4.10.11: "all U+000D CARRIAGE RETURN U+000A LINE FEED character pairs (CRLF) in the hint, as well as all other U+000D CARRIAGE RETURN (CR) and U+000A LINE FEED (LF) characters in the hint, must be
            // treated as line breaks when the hint is rendered."
            const given = a11y.attribute(element, "placeholder") orelse return false;
            for (given, 0..) |byte, at| if (byte != '\r') try out.append(allocator, byte) else if (at + 1 == given.len or given[at + 1] != '\n') try out.append(allocator, '\n');
        },
        .select => {
            if (isListBox(element)) return false;
            const index = (form_controls.selectedIndex(element) catch return false) orelse return false;
            const node = bridge.getNodeBase(element) orelse return false;
            var options: option_list.Options = .of(node);
            var at: usize = 0;
            while (options.next()) |option| : (at += 1) if (at == index) {
                try option_list.writeLabel(option, .option, allocator, out);
                break;
            };
        },
        .file => {
            const files = (interfaces.HTMLInputElement.get_files(element) catch null) orelse return true;
            const count = interfaces.FileList.get_length(files) catch 0;
            if (count == 0) {
                try out.appendSlice(allocator, control_labels.no_file);
            } else if (count == 1) {
                const file = (interfaces.FileList.call_item(files, 0) catch null) orelse return true;
                var name = interfaces.File.get_name(file) catch return true;
                defer name.deinit(file.ctx.allocator);
                try out.appendSlice(allocator, name.asSlice());
            } else {
                try out.print(allocator, "{d}", .{count});
                try out.appendSlice(allocator, control_labels.multiple_files_suffix);
            }
        },
        .date => try writeDate(element, allocator, out),
        else => return false,
    }
    return out.items.len != 0;
}

/// A date as its field has it, in the order of the United States, as the three browsers have it for their English; what is not said is a sign for what belongs there.
fn writeDate(element: *Instance, allocator: Allocator, out: *std.ArrayList(u8)) Allocator.Error!void {
    var value = interfaces.HTMLInputElement.get_value(element) catch return;
    defer value.deinit(element.ctx.allocator);
    const text = value.asSlice();
    const given = a11y.attribute(element, "type") orelse return;
    const has = text.len != 0;
    const is = std.ascii.eqlIgnoreCase;
    if (is(given, "week")) {
        if (!has) return out.appendSlice(allocator, "Week --, ----");
        const mark = std.mem.indexOf(u8, text, "-W") orelse return;
        try out.appendSlice(allocator, "Week ");
        try out.appendSlice(allocator, text[mark + 2 ..]);
        try out.appendSlice(allocator, ", ");
        return out.appendSlice(allocator, text[0..mark]);
    }
    if (is(given, "month")) {
        const names = [_][]const u8{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" };
        if (!has) return out.appendSlice(allocator, "--------- ----");
        const mark = std.mem.lastIndexOfScalar(u8, text, '-') orelse return;
        const month = std.fmt.parseInt(usize, text[mark + 1 ..], 10) catch return;
        if (month == 0 or month > 12) return;
        try out.appendSlice(allocator, names[month - 1]);
        try out.append(allocator, ' ');
        return out.appendSlice(allocator, text[0..mark]);
    }
    const is_time = is(given, "time");
    const middle = std.mem.indexOfScalar(u8, text, 'T');
    if (!is_time) {
        const date = if (middle) |at| text[0..at] else text;
        if (!has) try out.appendSlice(allocator, "mm/dd/yyyy") else {
            const day = std.mem.lastIndexOfScalar(u8, date, '-') orelse return;
            const month = std.mem.lastIndexOfScalar(u8, date[0..day], '-') orelse return;
            for ([_][]const u8{ date[month + 1 .. day], "/", date[day + 1 ..], "/", date[0..month] }) |part| try out.appendSlice(allocator, part);
        }
        if (is(given, "date")) return;
        try out.appendSlice(allocator, ", ");
    }
    if (!has) return out.appendSlice(allocator, "--:-- --");
    const time = if (is_time) text else text[(middle orelse return) + 1 ..];
    if (time.len < 5) return;
    const hour = std.fmt.parseInt(u8, time[0..2], 10) catch return;
    const of_twelve = if (hour % 12 == 0) 12 else hour % 12;
    try out.appendSlice(allocator, &.{ '0' + of_twelve / 10, '0' + of_twelve % 10 });
    try out.appendSlice(allocator, time[2..5]);
    try out.appendSlice(allocator, if (hour < 12) " AM" else " PM");
}

/// The symbol of a ::marker whose style is `it.style`; `inside` its box.
pub fn marker(it: *const box_picture.Asked, inside: bool, is_rtl: bool) Error!void {
    const style = it.style;
    if (style.get(.content) == .content) return;
    switch (generated_text.Marker.of(style)) {
        .bullet => {
            const value = style.get(.list_style_type);
            const name = if (value == .text) value.text.bytes else "disc";
            try controls.bullet(it, if (std.mem.eql(u8, name, "circle")) .circle else if (std.mem.eql(u8, name, "square")) .square else .disc, inside, is_rtl);
        },
        .disclosure => {
            const value = style.get(.list_style_type);
            const is_open = value == .text and std.mem.eql(u8, value.text.bytes, "disclosure-open");
            try controls.bullet(it, if (is_open) .open else .closed, inside, is_rtl);
        },
        else => {},
    }
}
