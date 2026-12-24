//! Which changes of a document can change what its live lists of elements hold: `getElementsByClassName()`, `getElementsByTagName()` and
//! `getElementsByName()`, a document's images, links, forms, anchors, embeds and scripts, a table's rows and cells, a select's options
//! (GitHub #1112).
//!
//! A list keeps what it found, and was walked for again once the document's tree version had moved, which moves with every change. So a
//! page that goes over a list and sets something of each element - an attribute, a style, a text - walked the whole page once for every
//! element of the list: 109,000 instructions for one attribute and one read of `length` on a page of 2,200 elements, where Chrome 160
//! takes 2,400.
//!
//! A list is of elements that are there: their names never change. So it stands until an element comes into a tree of its document's or
//! leaves one, and where it asks for an attribute - some classes, an ID, a name, whether there is an address - until an element has another
//! answer. That is two numbers, which move with nothing else, and only while a list stands (`Watch`; dom.refcount moves them,
//! DocumentCounts.lists). Of a class that comes or goes a list's own are told apart by a bit of their text, so `list[i].classList.add('on')`
//! for each element of a class touches no list of it.
//!
//! While every list that stands is of a node that is in the document, a change in a tree that is not touches none (`elsewhere`): a page
//! builds much of what it shows before it shows it. A document of which no list stands asks nothing at a change: the last list that is
//! collected ends the watch as a change does.
//!
//! The browsers keep a list with its document, or its root, and ask each kind which attributes it is of: Blink Document::
//! InvalidateNodeListCaches and LiveNodeListBase::ShouldInvalidateTypeOnAttributeChange, with a count of the lists of each kind; WebKit
//! ContainerNode::invalidateNodeListAndCollectionCachesInAncestorsForAttribute; Gecko an observer for each list (nsContentList::
//! AttributeChanged, ContentInserted), which looks at the elements that changed. In the first two any other class ends a list of a class,
//! as any other `href` ends `links`; and they end the lists of the nodes above a change alone, which is no part of this: what is below a
//! node is asked for by a walk of the node, and a page's lists are most often the document's.
const std = @import("std");
const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const attribute_names = @import("attribute_names.zig");
const attribute_values = @import("attribute_values.zig");
const element_data = @import("element_data.zig");
const Words = @import("call_text.zig").Words;
const NameId = attribute_names.NameId;
const ValueId = attribute_values.ValueId;

const class_name = attribute_names.comptimeLocalId("class");
const id_name = attribute_names.comptimeLocalId("id");
const name_name = attribute_names.comptimeLocalId("name");
const href_name = attribute_names.comptimeLocalId("href");

/// The attributes, in no namespace, that a list asks its elements for.
pub const Of = packed struct(u8) {
    /// Some classes, `Asks.classes`.
    class: bool = false,
    id: bool = false,
    name: bool = false,
    /// Whether there is a name, or an address. What it says is nothing to the list.
    any_name: bool = false,
    any_href: bool = false,
    _: u3 = 0,

    pub inline fn any(self: Of) bool {
        return @as(u8, @bitCast(self)) != 0;
    }

    inline fn with(self: Of, other: Of) Of {
        return @bitCast(@as(u8, @bitCast(self)) | @as(u8, @bitCast(other)));
    }

    inline fn has(self: Of, name: NameId) bool {
        return (self.class and name == class_name) or (self.id and name == id_name) or
            ((self.name or self.any_name) and name == name_name) or (self.any_href and name == href_name);
    }
};

/// What one list asks its elements for beside their names.
pub const Asks = struct {
    of: Of = .{},
    /// The bits of the classes (`classBits`).
    classes: u64 = 0,
};

/// A bit of 64 for each of the classes in `names`, whatever the case of its letters: a document in quirks mode tells none apart. Two
/// classes of one bit are taken for each other, and the list is walked for once more than it had to be.
pub fn classBits(names: []const u8) u64 {
    var bits: u64 = 0;
    var each = std.mem.tokenizeAny(u8, names, " \t\n\r\x0C");
    while (each.next()) |name| bits |= classBit(name);
    return bits;
}

inline fn classBit(name: []const u8) u64 {
    var words: Words = .of(name.ptr, @min(name.len, Words.most));
    // The case of an ASCII letter is one bit of its byte.
    const case = 0x2020202020202020;
    words = .{ .first = words.first | case, .last = words.last | case };
    return @as(u64, 1) << @truncate(words.hash(name.len) >> 58);
}

pub const Watch = struct {
    /// How often an element came into a tree of the document's or left one while a list stood, and how often an attribute that one was of
    /// changed.
    elements: u32 = 0,
    attributes: u32 = 0,
    /// The lists that stand: by the first number alone, and by both.
    of_elements: u32 = 0,
    of_attributes: u32 = 0,
    /// What the second ask for, all together.
    classes: u64 = 0,
    of: Of = .{},
    /// A list that stands is of a node that is in no document.
    elsewhere: bool = false,

    /// What a list stands by: the same number as long as nothing changed that it is of.
    pub inline fn version(self: *const Watch, by_attributes: bool) u64 {
        return if (by_attributes) @as(u64, self.elements) << 32 | self.attributes else self.elements;
    }

    /// One more list stands, of what is below `root`.
    pub fn begin(self: *Watch, root: *const NodeBase, asks: Asks) u64 {
        if (asks.of.any()) {
            self.of_attributes += 1;
            self.of = self.of.with(asks.of);
            self.classes |= asks.classes;
        } else self.of_elements += 1;
        if (!inDocument(root)) self.elsewhere = true;
        return self.version(asks.of.any());
    }

    /// One that stood by `at` is no more. False when none is left.
    pub fn end(self: *Watch, by_attributes: bool, at: u64) bool {
        if (self.version(by_attributes) == at) {
            const count = if (by_attributes) &self.of_attributes else &self.of_elements;
            count.* -|= 1;
        }
        if (self.of_attributes == 0) self.asksNothing();
        if (!self.stands()) self.elsewhere = false;
        return self.stands();
    }

    inline fn stands(self: *const Watch) bool {
        return self.of_elements != 0 or self.of_attributes != 0;
    }

    inline fn asksNothing(self: *Watch) void {
        self.of = .{};
        self.classes = 0;
    }

    /// An element came under `parent` or left it. False when no list is left.
    pub inline fn elementMoved(self: *Watch, parent: *const NodeBase) bool {
        if (self.elsewhere or inDocument(parent)) self.moved();
        return self.stands();
    }

    /// No list stands from here on.
    pub fn moved(self: *Watch) void {
        self.* = .{ .elements = self.elements +% 1, .attributes = self.attributes };
    }

    /// The attribute `name` of `element` is another: it had the value `old`, held by the caller, or null when it had none. False when no
    /// list is left.
    pub inline fn attributeMoved(self: *Watch, element: *const NodeBase, name: NameId, old: ?ValueId) bool {
        if (self.of.has(name) and (self.elsewhere or inDocument(element)) and self.matters(element, name, old)) self.attributesMoved();
        return self.stands();
    }

    /// An animation gives `element` its classes, or gives them no more.
    pub fn classesAnimated(self: *Watch) bool {
        if (self.of.class) self.attributesMoved();
        return self.stands();
    }

    fn attributesMoved(self: *Watch) void {
        self.attributes +%= 1;
        self.of_attributes = 0;
        self.asksNothing();
    }

    /// Whether another value of `name` can be another element for a list: a class that one asks for, come or gone, a name or an ID where one
    /// asks what it says, an attribute that was not there or is there no more.
    noinline fn matters(self: *const Watch, element: *const NodeBase, name: NameId, old: ?ValueId) bool {
        if (name == id_name or (name == name_name and self.of.name)) return true;
        const data = element_data.ofNode(element) orelse return true;
        if (name != class_name) return (old != null) != (data.indexOfNameId(name) != null);
        // The class that a list reads is then not the attribute's.
        if (data.hasAnimatedClass()) return true;
        // A value means its Browser made the table.
        const table = attribute_values.classTable(data.scope) orelse return true;
        const was = old orelse .empty;
        const now = data.classId();
        const were = classesOf(table, &was) catch return true;
        const are = classesOf(table, &now) catch return true;
        return self.asksForOne(table, were, are) or self.asksForOne(table, are, were);
    }

    /// Whether a list may ask for one of `classes` that is none of `others`.
    fn asksForOne(self: *const Watch, table: *const attribute_values.Table, classes: []const ValueId, others: []const ValueId) bool {
        for (classes) |class| {
            if (std.mem.indexOfScalar(ValueId, others, class) != null) continue;
            if (self.classes & classBit(table.bytesOf(class)) != 0) return true;
        }
        return false;
    }

    fn classesOf(table: *attribute_values.Table, value: *const ValueId) error{OutOfMemory}![]const ValueId {
        if (value.* == .empty) return &.{};
        if (value.isOneToken()) return @as(*const [1]ValueId, value);
        return (try table.classNames(value.*)).tokens();
    }

    inline fn inDocument(node: *const NodeBase) bool {
        return node.is_connected or node.node_type == NodeBase.DOCUMENT_NODE;
    }
};

test "a class has one bit, whatever the case of its letters and what stands beside it" {
    try std.testing.expectEqual(0, classBits(""));
    try std.testing.expectEqual(0, classBits(" \t\n"));
    var met: u64 = 0;
    for ([_][]const u8{ "a", "on", "row", "item", "active", "is-open", "nav-link", "col-md-12", "a-class-of-24-characters" }) |name| {
        const bit = classBits(name);
        try std.testing.expectEqual(1, @popCount(bit));
        var upper: [32]u8 = undefined;
        try std.testing.expectEqual(bit, classBits(std.ascii.upperString(&upper, name)));
        var beside: [64]u8 = undefined;
        try std.testing.expectEqual(bit | classBits("x"), classBits(try std.fmt.bufPrint(&beside, "\n{s}  x\t{s}", .{ name, name })));
        met |= bit;
    }
    // (They are nine of 64: two may meet, most do not.)
    try std.testing.expect(@popCount(met) >= 7);
}
