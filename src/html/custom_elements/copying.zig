//! What makes an element's copy from its source, for each interface "create an element" can choose
//! (GitHub #758): dom.node_copy's table, by the interface's own key.
//!
//! "Clone a single node" gives a copy the source's interface ("copy must implement the same
//! interfaces as node"), so the source's vtable says which: no tag name is looked up. The names of
//! the interfaces are the ones creation.zig chooses among: HTML's element interfaces, SVG's, the
//! two MathML ones, Element, and the three kinds of other nodes a clone makes the same way: Text, Comment
//! and DocumentFragment, whose copy is a plain one (a template's contents have their host apart, and a
//! ShadowRoot is an interface of its own, which has no copy).
//!
//! And what makes the nodes of a parser's list, for each tag the fast fragment parser takes (GitHub
//! #651): the tag says the interface, and the name record is one HTML's names have from the start.
const std = @import("std");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const dom = @import("dom");
const core = @import("html_core");
const node_copy = dom.node_copy;

/// By interface key (runtime.VTable.interface_key). An interface whose construction chain takes no
/// construction argument is not here and is created by name - one whose impl still defines `init` -
/// and so is one whose kind has cloning steps (node_steps.CopyTraits).
pub const interfaces_by_key: node_copy.Interfaces = .init(kinds: {
    @setEvalBranchQuota(1_000_000);
    var list: []const node_copy.InterfaceKind = &.{};
    var names: []const []const u8 = &.{ "MathMLElement", "MathMLAnchorElement", "Element", "Text", "Comment", "DocumentFragment" };
    names = names ++ @typeInfo(core.element_interface.ElementInterface).@"enum".field_names;
    names = names ++ @typeInfo(@import("../svg_element_interface.zig").Interface).@"enum".field_names;
    next: for (names, 0..) |name, i| {
        for (names[0..i]) |earlier| if (std.mem.eql(u8, earlier, name)) continue :next;
        const Interface = @field(interfaces, name);
        if (!Interface.takesConstructionArg("copied")) continue;
        const steps: ?*const dom.node_steps.Steps = if (Interface.vtable.node_steps) |steps| @ptrCast(@alignCast(steps)) else null;
        const traits: dom.node_steps.CopyTraits = .of(steps);
        if (traits.cloning) continue;
        list = list ++ &[_]node_copy.InterfaceKind{.{ .key = Interface.vtable.interface_key, .traits = traits, .make = &Copy(Interface).make }};
    }
    break :kinds list;
});

fn Copy(comptime Interface: type) type {
    return struct {
        fn make(destination: *node_copy.Destination, source: *dom.NodeBase) ?*dom.NodeBase {
            const ctx = destination.ctx;
            const copy = Interface.initWith(ctx.allocator, ctx, .{ .copied = node_copy.Birth{ .destination = destination, .source = source } }) catch |err| {
                destination.failure = err;
                return null;
            };
            return dom.node_base.ofState(copy.state);
        }
    };
}

/// What makes a tag's element for a parser's list, and the record of its name in no prefix.
pub const ScannedTag = struct { make: node_copy.ScannedMaker, name: *const dom.element_name.ElementName };

/// `ScannedTag` by TagId, for the kinds dom.mutation.fast_parser_audited_kinds lists; null for every
/// other tag. A listed kind whose construction chain takes no such argument does not compile: its
/// elements would be the only ones created one by one.
pub const scanned_tags: [core.parser.tag_name_intern.tree_tag_names.len]?ScannedTag = tags: {
    @setEvalBranchQuota(1_000_000);
    const names = core.parser.tag_name_intern;
    var tags: [names.tree_tag_names.len]?ScannedTag = @splat(null);
    for (dom.mutation.fast_parser_audited_kinds) |name| {
        const Interface = @field(interfaces, @tagName(core.element_interface.forLocalName(name)));
        if (!Interface.takesConstructionArg("scanned")) @compileError("custom_elements.copying: the construction chain of " ++ name ++ " takes no `scanned`");
        tags[names.tagId(name)] = .{ .make = &OfList(Interface).make, .name = names.internElementName("http://www.w3.org/1999/xhtml", null, name).? };
    }
    break :tags tags;
};

fn OfList(comptime Interface: type) type {
    return struct {
        fn make(birth: *const node_copy.ScannedBirth) ?*dom.NodeBase {
            const ctx = birth.destination.ctx;
            const element = Interface.initWith(ctx.allocator, ctx, .{ .scanned = birth.* }) catch |err| {
                birth.destination.failure = err;
                return null;
            };
            return dom.node_base.ofState(element.state);
        }
    };
}

/// The Text of a parser's list with `data`: DOM "create a text node" in the list's document.
pub fn makeText(destination: *node_copy.Destination, data: []const u8) ?*dom.NodeBase {
    const ctx = destination.ctx;
    const text = interfaces.Text.initWith(ctx.allocator, ctx, .{ .scanned = node_copy.ScannedBirth{ .destination = destination }, .data = data }) catch |err| {
        destination.failure = err;
        return null;
    };
    return dom.node_base.ofState(text.state);
}
