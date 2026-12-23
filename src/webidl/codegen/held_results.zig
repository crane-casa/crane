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
//! writes. The attribute's own getter stays: an isolated world's, a native
//! caller's, and every call's in an engine that cannot keep an object so.
//!
//! What codegen writes for one: `kept_objects`, in each interface that has the
//! attribute, and in each interface of the chain a `kept` struct with its
//! members and their tables.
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
    /// The word of the node's rare data that keeps the object
    /// (dom.node_rare_data.Field).
    field: []const u8,
    /// The object's interface and its ancestors, the most derived first.
    chain: []const []const u8,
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
};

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

/// The ancestors of `interface_name` on the chain of an entry of `list` - the
/// results' or the kept objects' - that has it; null for an interface on none.
pub fn ancestorsOnChain(list: anytype, interface_name: []const u8) ?[]const []const u8 {
    for (list) |entry| {
        for (entry.chain, 0..) |name, i| if (std.mem.eql(u8, name, interface_name)) return entry.chain[i + 1 ..];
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
    for (list) |entry| {
        var interfaces = model.interfaces.iterator();
        var found = false;
        while (interfaces.next()) |interface| for (interface.value_ptr.members.items) |member| {
            const attr = member.asAttribute() orelse continue;
            if (keptOf(&.{entry}, interface.key_ptr.*, attr) == null) continue;
            found = true;
            if (!attr.readonly or attr.static or attr.idlType.nullable or !std.mem.eql(u8, attr.idlType.type, entry.chain[0])) return refuseKept(entry, "the attribute is not a read-only one of its chain's first interface");
            const same = for (attr.extAttrs) |ext| {
                if (std.mem.eql(u8, ext.name, "SameObject")) break true;
            } else false;
            if (!same) return refuseKept(entry, "the attribute is not [SameObject]");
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
