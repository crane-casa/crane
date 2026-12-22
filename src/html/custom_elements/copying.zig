//! What makes an element's copy from its source, for each interface "create an element" can choose
//! (GitHub #758): dom.node_copy's table, by the interface's own key.
//!
//! "Clone a single node" gives a copy the source's interface ("copy must implement the same
//! interfaces as node"), so the source's vtable says which: no tag name is looked up. The names of
//! the interfaces are the ones creation.zig chooses among: HTML's element interfaces, SVG's, the
//! two MathML ones, Element, and the two CharacterData kinds a clone makes the same way.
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
    var names: []const []const u8 = &.{ "MathMLElement", "MathMLAnchorElement", "Element", "Text", "Comment" };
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
