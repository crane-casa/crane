//! Held results: the platform objects an operation answers with that keep
//! nothing but another platform object (GitHub #598).
//!
//! getComputedStyle's object is one: its declarations are its element's,
//! read when they are asked for, so all it keeps is the element. An object
//! with an instance, a State and a wrapper's record of its own spends nine
//! tenths of a getComputedStyle on that half, and a collection on its end.
//! Declared here, it has none: the engine keeps the object's `of` - the
//! argument it was made from - in the JavaScript object itself, and its
//! members are functions of `of` (engines/v8 held_objects.zig).
//!
//! An entry is a promise about the object, which the impls keep by what they
//! declare:
//!
//! - the operation's impl declares `held_call_<operation>`, with the
//!   operation's parameters, answering `runtime.HeldResult`: `of`, the
//!   argument - when the object keeps nothing else, or - when this one does
//!   (a pseudo-element's name) - an instance as before, `call_<operation>`'s;
//!   and `of` whenever every other argument is missing, undefined or null: the
//!   binding answers such a call itself (held_objects.returnedAtOnce);
//! - every impl on the result's chain declares `held_<function>` for each
//!   member function the interface exposes (`held_get_length`,
//!   `held_call_item`, `held_set_cssText`), with the argument's instance in
//!   the receiver's place. The binding runs these for such an object and the
//!   members of today for every other, so a script cannot tell which it has.
//!
//! What codegen writes: `held_results` and `held_call_<operation>` beside the
//! operation's own delegate, and in each interface of the chain a `held`
//! struct with its members and their argument tables. `call_<operation>`
//! stays: a native caller's, an isolated world's, and every call's in an
//! engine that cannot keep an object so.
//!
//! KEPT OBJECTS (`kept`) are the other kind: a [SameObject] attribute's value
//! that keeps nothing but the node it is of - `element.style`, whose
//! declarations are its element's inline block. The engine makes it at the
//! attribute's first read, and the node keeps it, in the one word of its rare
//! data the entry names, so every read answers the same object while anybody
//! could tell. The promises are the same, under the other prefix: every impl on
//! its chain declares `kept_<function>` with the node's instance in the
//! receiver's place, a [CEReactions] one without its bracket, which codegen
//! writes. The node keeps one for each isolated world that asks as well. The
//! attribute's own getter stays: a native caller's, that of an element whose realm
//! has ended, and every call's in an engine that cannot keep an object so.
//!
//! What codegen writes for one: `kept_objects`, in each interface that has the
//! attribute, and in each interface of the chain a `kept` struct with its
//! members and their tables, named in its `kept_views`.
//!
//! An interface can have such objects of more than one attribute, whose members
//! read another thing of the node: a DOMTokenList is of its element's `class`, of
//! its `rel` or of its `part`. Each of those entries names its VIEW, and the impl
//! declares the functions of that view, by the same names, in a container
//! `kept_<view>`; the interface has a struct of that name for each.
//!
//! Every kind of kept object - an interface with one of its views - has a NUMBER
//! (`numberOf`), which the object itself carries: a member that is called on one
//! asks it whether the object is one of its own interface's, and of which view.
//!
//! A word of the rare data is one kind's, or that of several kinds which no
//! interface has two of: a table's `rows`, a link's `relList` and a control's
//! `labels` are each the one list that their kind of element has beside those that
//! every element has. The word that a node has alone in its rare data has room for
//! the number of eight.
//!
//! An attribute that is not [SameObject] can be one where the specification says in
//! words that its object is always the same (`same_in_words`), and a nullable one
//! where its impl declares `kept_none_<attribute>`, a function of the node: whether
//! it is null now, which the binding asks before it answers (`may_be_null`).
//!
//! A legacy platform object (WebIDL 3.9) can be one: `element.attributes`,
//! `element.dataset`. Its anonymous getter, setter and deleter are members like
//! any other, `kept_call_getter`, and its impl declares
//! `kept_getSupportedPropertyNames`, its names as the node says them. And a
//! member that has a direct one (direct_members.zig) has one for a kept object
//! where the impl declares `kept_direct_<member>`: a function of the node, which
//! the binding asks first. Without it such an object's calls run the generic
//! steps.
//!
//! No IDL member may TAKE such an object - an argument, an attribute's or a
//! dictionary member's value typed by its interface or an ancestor converts
//! to an instance, and this one has none: `check` fails the generation at the
//! first that does.

const std = @import("std");
const types = @import("types.zig");
const ir = @import("ir.zig");

pub const Entry = struct {
    /// The operation's interface.
    interface: []const u8,
    operation: []const u8,
    /// The argument whose object the result is of.
    argument: usize,
    /// The result's interface and its ancestors, the most derived first.
    chain: []const []const u8,
    /// The spec's text that makes the result nothing but a view of the
    /// argument.
    spec: []const u8,
};

pub const entries = [_]Entry{
    .{
        .interface = "Window",
        .operation = "getComputedStyle",
        .argument = 0,
        .chain = &.{ "CSSStyleProperties", "CSSStyleDeclaration" },
        .spec = "CSSOM 7.2: \"Return a live CSSStyleProperties object with the following properties: computed flag Set. readonly flag Set. declarations decls. parent CSS rule Null. owner node obj\" - decls being \"all longhand properties that are supported CSS properties ... with the value being the resolved value computed for obj\"",
    },
};

/// A [SameObject] attribute whose object is nothing but a view of the node it
/// is read from (the head comment, "Kept objects").
pub const Kept = struct {
    /// The interface or the mixin that declares the attribute.
    definer: []const u8,
    attribute: []const u8,
    /// Which of its interface's kept objects this is, where there are more than
    /// one kind (the head comment): the impl's functions are in `kept_<view>`.
    /// Null for an interface with one kind: they are the impl's own.
    view: ?[]const u8 = null,
    /// The word of the node's rare data that keeps the object
    /// (dom.node_rare_data.Field; one of its `object_holds`).
    field: []const u8,
    /// Where the attribute's own getter keeps the object it makes, with an
    /// instance, when that is an impl's word and has another name than the
    /// attribute (dom.node_rare_data.Kept). "": in the interface's own State,
    /// which its `kept_<attribute>` reads.
    own: ?[]const u8 = null,
    /// The object's interface and its ancestors, the most derived first.
    chain: []const []const u8,
    /// The IDL does not say [SameObject]: `spec` does.
    same_in_words: bool = false,
    /// The attribute is null at times (the head comment).
    may_be_null: bool = false,
    spec: []const u8,
};

pub const kept = [_]Kept{
    .{
        .definer = "ElementCSSInlineStyle",
        .attribute = "style",
        .field = "style_object",
        .chain = &.{ "CSSStyleProperties", "CSSStyleDeclaration" },
        .spec = "CSSOM 6.7: \"The style attribute must return a CSS declaration block object whose readonly flag is unset, whose parent CSS rule is null, and whose owner node is the context object.\"",
    },
    .{
        .definer = "Element",
        .attribute = "classList",
        .view = "class",
        .field = "class_list_object",
        .chain = &.{"DOMTokenList"},
        .spec = "DOM 4.9: \"The classList getter steps are to return a DOMTokenList object whose associated element is this and whose associated attribute's local name is class.\" Its token set is the attribute's value, parsed, whenever that changes (DOM 7.1).",
    },
    .{
        .definer = "Element",
        .attribute = "attributes",
        .field = "attributes_object",
        .own = "named_node_map",
        .chain = &.{"NamedNodeMap"},
        .spec = "DOM 4.9: \"The attributes getter steps are to return the associated NamedNodeMap.\" 4.9.1: \"A NamedNodeMap has an associated element (an element). A NamedNodeMap object's attribute list is its element's attribute list.\"",
    },
    .{
        .definer = "HTMLOrSVGOrMathMLElement",
        .attribute = "dataset",
        .field = "dataset_object",
        .chain = &.{"DOMStringMap"},
        .spec = "HTML 3.2.6.6: \"On getting, the dataset IDL attribute must return a DOMStringMap whose associated element is this element.\" Its name-value pairs are the element's data-* attributes, asked for at each use.",
    },
    relList("HTMLAnchorElement"),
    relList("HTMLAreaElement"),
    relList("HTMLLinkElement"),
    relList("HTMLFormElement"),
    relList("SVGAElement"),
    .{
        .definer = "Node",
        .attribute = "childNodes",
        .view = "child_nodes",
        .field = "child_nodes_object",
        .chain = &.{"NodeList"},
        .spec = "DOM 4.4: \"The childNodes getter steps are to return a NodeList rooted at this matching only children.\" Its nodes are the node's children at each read.",
    },
    .{
        .definer = "ParentNode",
        .attribute = "children",
        .view = "children",
        .field = "children_object",
        .chain = &.{"HTMLCollection"},
        .spec = "DOM 4.2.6: \"The children getter steps are to return an HTMLCollection collection rooted at this matching only element children.\" Its elements are the node's children at each read.",
    },
    .{
        .definer = "Element",
        .attribute = "part",
        .view = "part",
        .field = "part_object",
        .chain = &.{"DOMTokenList"},
        .spec = "CSS Shadow Parts 5.5: \"The part attribute's getter must return a DOMTokenList object whose associated element is the context object and whose associated attribute's local name is part.\"",
    },
    tableList("HTMLTableElement", "rows", "HTML 4.9.1: \"The rows attribute must return an HTMLCollection rooted at the table node, whose filter matches only tr elements that are either children of the element, or children of thead, tbody, or tfoot elements that are themselves children of the element.\""),
    tableList("HTMLTableSectionElement", "rows", "HTML 4.9.5: \"The rows attribute must return an HTMLCollection rooted at this element, whose filter matches only tr elements that are children of this element.\""),
    tableList("HTMLTableRowElement", "cells", "HTML 4.9.8: \"The cells attribute must return an HTMLCollection rooted at this tr element, whose filter matches only td and th elements that are children of the tr element.\""),
    .{
        .definer = "HTMLTableElement",
        .attribute = "tBodies",
        .view = "bodies",
        .field = "more_list_object",
        .own = "",
        .chain = &.{"HTMLCollection"},
        .spec = "HTML 4.9.1: \"The tBodies attribute must return an HTMLCollection rooted at the table node, whose filter matches only tbody elements that are children of the table element.\"",
    },
    labels("HTMLButtonElement"),
    labels("HTMLInputElement"),
    labels("HTMLMeterElement"),
    labels("HTMLOutputElement"),
    labels("HTMLProgressElement"),
    labels("HTMLSelectElement"),
    labels("HTMLTextAreaElement"),
};

/// The rows and the cells of a table's elements: one kind of object, which the element it is of says what it has.
fn tableList(comptime definer: []const u8, comptime attribute: []const u8, comptime spec: []const u8) Kept {
    return .{
        .definer = definer,
        .attribute = attribute,
        .view = "rows",
        .field = "own_list_object",
        .own = "",
        .chain = &.{"HTMLCollection"},
        .spec = spec,
    };
}

/// `labels`, which seven interfaces declare. (ElementInternals' is an object of an object that is no node.)
fn labels(comptime definer: []const u8) Kept {
    return .{
        .definer = definer,
        .attribute = "labels",
        .view = "labels",
        .field = "own_list_object",
        .own = "",
        .chain = &.{"NodeList"},
        .same_in_words = true,
        .may_be_null = std.mem.eql(u8, definer, "HTMLInputElement"),
        .spec = "HTML 4.10.4: \"Labelable elements and all input elements have a live NodeList object associated with them that represents the list of label elements, in tree order, whose labeled control is the element in question. The labels IDL attribute of labelable elements that are not form-associated custom elements, and the labels IDL attribute of input elements, on getting, must return that NodeList object, and that same value must always be returned, unless this element is an input element whose type attribute is in the Hidden state, in which case it must instead return null.\"",
    };
}

/// `relList`, which five interfaces declare, each its own.
fn relList(comptime definer: []const u8) Kept {
    return .{
        .definer = definer,
        .attribute = "relList",
        .view = "rel",
        .field = "own_list_object",
        .chain = &.{"DOMTokenList"},
        .spec = "HTML 2.6.1, for an attribute of type DOMTokenList that reflects one: \"its getter steps are to return a DOMTokenList object whose associated element is this and associated attribute's local name is the reflected content attribute name.\" It reflects rel, in SVG 2 16.4.1 too.",
    };
}

pub const CheckError = error{HeldResult};

/// The kept object `attr` of `interface_name` answers, or null. The attribute
/// is found where it is declared: a mixin's, in each interface that includes it.
pub fn keptOf(list: []const Kept, interface_name: []const u8, attr: types.Attribute) ?*const Kept {
    const definer = attr.mixin orelse interface_name;
    for (list) |*entry| {
        if (std.mem.eql(u8, entry.definer, definer) and std.mem.eql(u8, entry.attribute, attr.name)) return entry;
    }
    return null;
}

/// The ancestors of `interface_name` on the chain of an entry of `list` that has
/// it; null for an interface on none.
pub fn ancestorsOnChain(list: []const Entry, interface_name: []const u8) ?[]const []const u8 {
    for (list) |entry| {
        for (entry.chain, 0..) |name, i| if (std.mem.eql(u8, name, interface_name)) return entry.chain[i + 1 ..];
    }
    return null;
}

/// Whether `one` and `other` are of one kind: their objects have one interface
/// and one view of it.
fn sameKind(one: *const Kept, other: *const Kept) bool {
    return std.mem.eql(u8, one.chain[0], other.chain[0]) and sameView(one.view, other.view);
}

fn sameView(one: ?[]const u8, other: ?[]const u8) bool {
    if (one == null or other == null) return one == null and other == null;
    return std.mem.eql(u8, one.?, other.?);
}

/// The most kinds of kept objects: a number has four bits of an object's field
/// (engines/v8 held_objects.zig), and 0 is every held object's that is no kept one.
pub const most_kinds = 15;

/// The number of the kind of `entry`, one of `list`: from 1 on, in the order in
/// which `list` has the kinds.
pub fn numberOf(list: []const Kept, entry: *const Kept) u8 {
    var number: u8 = 0;
    for (list, 0..) |*each, i| {
        const seen = for (list[0..i]) |*before| {
            if (sameKind(before, each)) break true;
        } else false;
        if (!seen) number += 1;
        if (sameKind(each, entry)) return number;
    }
    unreachable;
}

/// One view that an interface has of kept objects.
pub const View = struct {
    /// Its name (`Kept.view`).
    name: ?[]const u8,
    /// The number of the kind it is of.
    number: u8,
    /// The interface's ancestors.
    ancestors: []const []const u8,
};

/// The `at`th view of kept objects that `interface_name` has; null past the
/// last, and for an interface on no chain.
pub fn viewOf(list: []const Kept, interface_name: []const u8, at: usize) ?View {
    var views: usize = 0;
    for (list, 0..) |*entry, i| {
        const seen = for (list[0..i]) |*before| {
            if (sameKind(before, entry)) break true;
        } else false;
        if (seen) continue;
        for (entry.chain, 0..) |name, place| if (std.mem.eql(u8, name, interface_name)) {
            if (views == at) return .{ .name = entry.view, .number = numberOf(list, entry), .ancestors = entry.chain[place + 1 ..] };
            views += 1;
        };
    }
    return null;
}

/// The entry of `interface_name`'s operation `operation`, or null.
pub fn find(list: []const Entry, interface_name: []const u8, operation: []const u8) ?*const Entry {
    for (list) |*entry| {
        if (std.mem.eql(u8, entry.interface, interface_name) and std.mem.eql(u8, entry.operation, operation)) return entry;
    }
    return null;
}

/// What a model is made of: every source (pipeline.isEverySource), or some of
/// them - one directory, a test's own files. One of some sources says nothing
/// of an entry whose member or whose chain it does not have; in one of every
/// source that entry is stale.
pub const Sources = enum { every, some };

/// Every entry against the whole model: its operation, its chain, and no
/// member that takes an object of it.
pub fn check(model: *const ir.IR, list: []const Entry, sources: Sources) CheckError!void {
    for (list) |entry| {
        const named = if (model.interfaces.get(entry.interface)) |interface| operationNamed(interface, entry.operation) else null;
        if (sources == .some and (named == null or !hasChain(model, entry.chain))) continue;
        const operation = named orelse return refuse(entry, "it names no operation of its interface");
        if (entry.argument >= operation.arguments.len) return refuse(entry, "the operation has no such argument");
        if (operation.arguments[entry.argument].optional) return refuse(entry, "the argument it is of is optional");
        for (operation.arguments, 0..) |argument, i| {
            if (i != entry.argument and !(argument.optional and argument.idlType.nullable)) return refuse(entry, "another argument is not both optional and nullable");
        }
        if (!std.mem.eql(u8, operation.idlType.type, entry.chain[0]) or operation.idlType.nullable) return refuse(entry, "the operation does not answer an object of its chain's first interface");
        if (chainFault(model, entry.chain)) |why| return refuse(entry, why);
        if (taker(model, entry.chain)) |member| {
            std.debug.print("codegen: held_results.zig: {s}.{s} answers an object with no instance, and {s} takes one\n", .{ entry.interface, entry.operation, member });
            return error.HeldResult;
        }
    }
}

/// Every kept object against the whole model, as `check` checks a result.
pub fn checkKept(model: *const ir.IR, list: []const Kept, sources: Sources) CheckError!void {
    for (list) |*entry| if (numberOf(list, entry) > most_kinds) return refuseKept(entry.*, "there are more kinds than an object can say");
    for (list) |*entry| for (list) |*other| {
        const one_word = std.mem.eql(u8, entry.field, other.field);
        if (sameKind(entry, other)) {
            if (!one_word) return refuseKept(entry.*, "the objects of one kind have one word of the rare data");
        } else if (one_word and meet(model, entry, other)) return refuseKept(entry.*, "an interface has another kind of the same word of the rare data");
        // A struct of an interface is of one kind's objects.
        if (!sameKind(entry, other) and sameView(entry.view, other.view)) for (entry.chain) |name| {
            for (other.chain) |others| if (std.mem.eql(u8, name, others)) return refuseKept(entry.*, "an interface of its chain has another kind's view of the same name");
        };
    };
    for (list) |entry| {
        var interfaces = model.interfaces.iterator();
        var found = false;
        while (interfaces.next()) |interface| for (interface.value_ptr.members.items) |member| {
            const attr = member.asAttribute() orelse continue;
            if (keptOf(&.{entry}, interface.key_ptr.*, attr) == null) continue;
            found = true;
            if (attr.idlType.nullable != entry.may_be_null) return refuseKept(entry, "whether the attribute can be null is not what the entry says");
            if (!attr.readonly or attr.static or !std.mem.eql(u8, attr.idlType.type, entry.chain[0])) return refuseKept(entry, "the attribute is not a read-only one of its chain's first interface");
            const same = for (attr.extAttrs) |ext| {
                if (std.mem.eql(u8, ext.name, "SameObject")) break true;
            } else false;
            if (same == entry.same_in_words) return refuseKept(entry, "the attribute is not [SameObject], or it is and the entry says it is so in words alone");
        };
        if (sources == .some and (!found or !hasChain(model, entry.chain))) continue;
        if (!found) return refuseKept(entry, "no interface has its attribute");
        if (chainFault(model, entry.chain)) |why| return refuseKept(entry, why);
        if (taker(model, entry.chain)) |member| {
            std.debug.print("codegen: held_results.zig: {s}.{s} answers an object with no instance, and {s} takes one\n", .{ entry.definer, entry.attribute, member });
            return error.HeldResult;
        }
    }
}

/// Whether an object can have the attributes of both: an interface has the one, itself or by a mixin or an ancestor, and the other too.
fn meet(model: *const ir.IR, one: *const Kept, other: *const Kept) bool {
    var interfaces = model.interfaces.iterator();
    while (interfaces.next()) |interface| {
        if (hasAttributeOf(model, interface.key_ptr.*, one) and hasAttributeOf(model, interface.key_ptr.*, other)) return true;
    }
    return false;
}

fn hasAttributeOf(model: *const ir.IR, interface_name: []const u8, entry: *const Kept) bool {
    var name: ?[]const u8 = interface_name;
    while (name) |at| {
        const interface = model.interfaces.get(at) orelse return false;
        for (interface.members.items) |member| if (member.asAttribute()) |attr| if (keptOf(entry[0..1], at, attr) != null) return true;
        name = interface.inheritance;
    }
    return false;
}

fn refuseKept(entry: Kept, why: []const u8) CheckError {
    std.debug.print("codegen: held_results.zig: {s}.{s} cannot be a kept object: {s}\n", .{ entry.definer, entry.attribute, why });
    return error.HeldResult;
}

fn hasChain(model: *const ir.IR, chain: []const []const u8) bool {
    for (chain) |name| if (!model.interfaces.contains(name)) return false;
    return true;
}

/// What is wrong with `chain` as an interface and its whole ancestry, or null.
fn chainFault(model: *const ir.IR, chain: []const []const u8) ?[]const u8 {
    for (chain, 0..) |name, i| {
        const link = model.interfaces.get(name) orelse return "an interface of its chain is not one";
        const parent = if (i + 1 < chain.len) chain[i + 1] else null;
        const same = if (parent) |wanted| (if (link.inheritance) |has| std.mem.eql(u8, has, wanted) else false) else link.inheritance == null;
        if (!same) return "its chain is not the interface's ancestry";
    }
    return null;
}

fn refuse(entry: Entry, why: []const u8) CheckError {
    std.debug.print("codegen: held_results.zig: {s}.{s} cannot be a held result: {s}\n", .{ entry.interface, entry.operation, why });
    return error.HeldResult;
}

fn operationNamed(interface: ir.Interface, name: []const u8) ?types.Operation {
    var found: ?types.Operation = null;
    for (interface.members.items) |member| if (member.asOperation()) |op| if (op.name) |has| if (std.mem.eql(u8, has, name)) {
        // An overloaded one is no entry's.
        if (found != null) return null;
        found = op;
    };
    return found;
}

/// The first interface or dictionary of the model with a member whose value
/// or argument is typed by one of `names`.
fn taker(model: *const ir.IR, names: []const []const u8) ?[]const u8 {
    var interfaces = model.interfaces.iterator();
    while (interfaces.next()) |entry| for (entry.value_ptr.members.items) |member| {
        const arguments = if (member.asOperation()) |op| op.arguments else if (member.asConstructor()) |constructor| constructor.arguments else &.{};
        for (arguments) |argument| if (mentions(argument.idlType, names)) return entry.key_ptr.*;
        if (member.asAttribute()) |attr| if (!attr.readonly and mentions(attr.idlType, names)) return entry.key_ptr.*;
    };
    var dictionaries = model.dictionaries.iterator();
    while (dictionaries.next()) |entry| for (entry.value_ptr.members) |member| {
        if (mentions(member.idlType, names)) return entry.key_ptr.*;
    };
    return null;
}

fn mentions(idl_type: types.IDLType, names: []const []const u8) bool {
    for (names) |name| {
        if (std.mem.eql(u8, idl_type.type, name)) return true;
        if (idl_type.generic) |inner| if (std.mem.indexOf(u8, inner, name) != null) return true;
    }
    if (idl_type.unionTypes) |arms| for (arms) |arm| if (mentions(arm, names)) return true;
    if (idl_type.sequence) |element| if (mentions(element.*, names)) return true;
    if (idl_type.record) |record| if (mentions(record.value.*, names)) return true;
    return false;
}
