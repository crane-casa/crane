//! A select's list of options (HTML 4.10.7), read off the tree's links, and the
//! labels that it shows them by.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const infra = @import("infra");
const NodeBase = @import("node_base.zig").NodeBase;
const character_data = @import("character_data.zig");
const element_data = @import("element_data.zig");

/// One after another in tree order: nothing is made and no script runs while one
/// is walked.
pub const Options = struct {
    select: *const NodeBase,
    at: ?*const NodeBase,

    /// Steps 1-2: start at the select's first child.
    pub inline fn of(select: *const NodeBase) Options {
        return .{ .select = select, .at = select.firstChild() };
    }

    pub fn next(self: *Options) ?*const NodeBase {
        while (self.at) |node| {
            const kind: Kind = .of(node);
            // Step 3.2: exclude descendants of these elements, including an
            // optgroup with another optgroup between it and this select.
            const descend = kind == .other or kind == .optgroup and !self.isBelowOptgroup(node);
            self.at = after(node, self.select, descend);
            // Step 3.1: append HTML options in tree order.
            if (kind == .option) return node;
        }
        return null;
    }

    fn isBelowOptgroup(self: *const Options, optgroup: *const NodeBase) bool {
        return groupOf(optgroup, self.select) != null;
    }
};

/// What an element is to the list. Its interface says it, by one word: none of these has an heir.
const Kind = enum {
    option,
    optgroup,
    /// Nothing below it is in the list.
    ends,
    other,

    inline fn of(node: *const NodeBase) Kind {
        if (node.node_type != NodeBase.ELEMENT_NODE) return .other;
        const vtable = node.instance().vtable;
        if (vtable == &interfaces.HTMLOptionElement.vtable) return .option;
        if (vtable == &interfaces.HTMLOptGroupElement.vtable) return .optgroup;
        if (vtable == &interfaces.HTMLSelectElement.vtable or vtable == &interfaces.HTMLHRElement.vtable or vtable == &interfaces.HTMLDataListElement.vtable) return .ends;
        return .other;
    }
};

/// The node after `node` in tree order, in `root`: past what is in `node` unless
/// `descend`.
inline fn after(node: *const NodeBase, root: *const NodeBase, descend: bool) ?*const NodeBase {
    if (descend) if (node.firstChild()) |child| return child;
    var at = node;
    while (at != root) : (at = at.parent_node orelse return null) if (at.next_sibling) |sibling| return sibling;
    return null;
}

/// The nearest optgroup around `node` in `select`.
fn groupOf(node: *const NodeBase, select: *const NodeBase) ?*const NodeBase {
    var at = node.parent_node;
    while (at) |ancestor| : (at = ancestor.parent_node) {
        if (ancestor == select) return null;
        if (Kind.of(ancestor) == .optgroup) return ancestor;
    }
    return null;
}

/// Whether `node` is a select.
pub fn isSelect(node: *const NodeBase) bool {
    return node.node_type == NodeBase.ELEMENT_NODE and node.instance().vtable == &interfaces.HTMLSelectElement.vtable;
}

/// What has a row of its own in a list box.
pub const Row = enum { option, optgroup };

/// Which of them `node` is; null for anything else.
pub fn rowOf(node: *const NodeBase) ?Row {
    return switch (Kind.of(node)) {
        .option => .option,
        .optgroup => .optgroup,
        .ends, .other => null,
    };
}

/// The nearest select around `node`.
pub fn selectAround(node: *const NodeBase) ?*const NodeBase {
    var at = node.parent_node;
    while (at) |ancestor| : (at = ancestor.parent_node) if (isSelect(ancestor)) return ancestor;
    return null;
}

/// The label of `node` alone into `out`: an option's (`appendLabel`), or that of an optgroup, on one line.
pub fn writeLabel(node: *const NodeBase, what: Row, allocator: std.mem.Allocator, out: *std.ArrayList(u8)) std.mem.Allocator.Error!void {
    switch (what) {
        .option => try appendLabel(allocator, out, node),
        .optgroup => if (attribute(node, "label")) |label| try appendCollapsed(allocator, out, label),
    }
}

/// How many options of `select` are taken, as its button says it, into `out`: `mark`, the words and a line feed.
pub fn writeCount(select: *const NodeBase, mark: u8, allocator: std.mem.Allocator, out: *std.ArrayList(u8)) std.mem.Allocator.Error!void {
    var options: Options = .of(select);
    var count: usize = 0;
    while (options.next()) |option| count += @intFromBool(interfaces.HTMLOptionElement.get_selected(@constCast(option.instance())) catch false);
    try out.print(allocator, "{c}{d} selected\n", .{ mark, count });
}

/// What `select` says in its button, into `out`: the label of the option that is taken, and nothing where none is; of many choices how many are taken, unless it is one (Chrome 160's words; GitHub #2446).
pub fn writeTaken(select: *const NodeBase, allocator: std.mem.Allocator, out: *std.ArrayList(u8)) std.mem.Allocator.Error!void {
    const of_many = attribute(select, "multiple") != null;
    var options: Options = .of(select);
    var first: ?*const NodeBase = null;
    var count: usize = 0;
    while (options.next()) |option| {
        if (!(interfaces.HTMLOptionElement.get_selected(@constCast(option.instance())) catch false)) continue;
        if (first == null) first = option;
        count += 1;
        if (!of_many) break;
    }
    if (count == 1) return writeLabel(first.?, .option, allocator, out);
    if (of_many) try out.print(allocator, "{d} selected", .{count});
}

/// What a label is of.
pub const Of = enum { option, option_in_group, group };

/// The labels that `select` shows its list by, in its order, into `out`: `mark`'s
/// byte for what each is of, the label and a line feed. An optgroup's label
/// comes before its options', and is not there without a `label` attribute or
/// without an option.
pub fn writeLabels(select: *const NodeBase, comptime mark: fn (Of) u8, allocator: std.mem.Allocator, out: *std.ArrayList(u8)) std.mem.Allocator.Error!void {
    var options: Options = .of(select);
    var last_group: ?*const NodeBase = null;
    while (options.next()) |option| {
        const group = groupOf(option, select);
        if (group) |is_in| if (is_in != last_group) if (attribute(is_in, "label")) |label| {
            try out.append(allocator, mark(.group));
            try appendCollapsed(allocator, out, label);
            try out.append(allocator, '\n');
        };
        last_group = group;
        try out.append(allocator, mark(if (group == null) .option else .option_in_group));
        try appendLabel(allocator, out, option);
        try out.append(allocator, '\n');
    }
}

/// An option's label (HTML 4.10.10) is its label attribute, if that says
/// anything, and else its text. The attribute's is as
/// it is written, all its spaces too, but on one line.
fn appendLabel(allocator: std.mem.Allocator, out: *std.ArrayList(u8), option: *const NodeBase) std.mem.Allocator.Error!void {
    const start = out.items.len;
    if (attribute(option, "label")) |label| {
        try out.appendSlice(allocator, label);
        std.mem.replaceScalar(u8, out.items[start..], '\n', ' ');
    }
    if (out.items.len > start) return;
    // "The concatenation of data of all the Text node descendants of the option
    // element, in tree order, excluding any that are descendants of descendants of
    // the option element that are themselves script or SVG script elements",
    // stripped and collapsed. One loop, as deep as script makes it (GitHub #796).
    var collapsed: Collapsed = .{ .start = start };
    var at = after(option, option, true);
    while (at) |node| {
        if (character_data.dataOf(node.instance())) |data| {
            if (node.node_type == NodeBase.TEXT_NODE or node.node_type == NodeBase.CDATA_SECTION_NODE) try collapsed.append(allocator, out, data);
        }
        at = after(node, option, !isScript(node));
    }
}

fn isScript(node: *const NodeBase) bool {
    if (node.node_type != NodeBase.ELEMENT_NODE) return false;
    const vtable = node.instance().vtable;
    return vtable == &interfaces.HTMLScriptElement.vtable or vtable == &interfaces.SVGScriptElement.vtable;
}

fn attribute(node: *const NodeBase, name: []const u8) ?[]const u8 {
    return if (element_data.ofElement(node).findAttribute(null, name)) |found| found.value else null;
}

fn appendCollapsed(allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) std.mem.Allocator.Error!void {
    var collapsed: Collapsed = .{ .start = out.items.len };
    try collapsed.append(allocator, out, text);
}

/// Text that comes in parts, with its ASCII white space stripped and collapsed
/// (Infra "strip and collapse ASCII whitespace"), behind what `out` has already.
const Collapsed = struct {
    start: usize,
    space: bool = false,

    fn append(self: *Collapsed, allocator: std.mem.Allocator, out: *std.ArrayList(u8), text: []const u8) std.mem.Allocator.Error!void {
        for (text) |byte| {
            if (infra.string.isAsciiWhitespace(byte)) {
                self.space = out.items.len > self.start;
                continue;
            }
            if (self.space) try out.append(allocator, ' ');
            self.space = false;
            try out.append(allocator, byte);
        }
    }
};
