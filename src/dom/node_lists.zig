//! Static NodeLists, as the seam other impls fill them through.
//!
//! A labelable element's `labels` is a NodeList of label elements; NodeList
//! is not an ancestor of the elements that return one, so they may not reach
//! into NodeList's impl to fill it. They create the list through its
//! interface - NodeList installs the implementation at process start - and
//! hand it the nodes here. The same shape as
//! `live_collections.zig`.
//!
//! lint-impls: hook for NodeList
const std = @import("std");
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;

const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;
const tree_ordered_map = @import("tree_ordered_map.zig");
const kept_lists = @import("kept_lists.zig");
const Answer = @import("selector").answer.Answer;

/// What the NodeList impl supplies.
pub const Implementation = struct {
    /// Make `list` - just created, empty - the static list of `nodes`, in
    /// order, which it holds (src/dom/node_holds.zig).
    set_static: *const fn (list: *runtime.Instance, nodes: []const *runtime.Instance) anyerror!void,
    /// `set_static` of the elements that a search of `searched` found below it (`setFound`).
    set_found: *const fn (list: *runtime.Instance, searched: *NodeBase, found: *std.ArrayList(*NodeBase), borrowed: bool) anyerror!void,
    /// What can be remembered of what `list` was given by that, or null for nothing.
    lend: *const fn (list: *runtime.Instance) ?Answer,
    /// The same as `set_found` of what is remembered of such a search (`setAgain`).
    set_again: *const fn (list: *runtime.Instance, searched: *NodeBase, answer: *const Answer) anyerror!void,
    labels: *const fn (list: *runtime.Instance, element: *runtime.Instance) anyerror!void,
    elements_by_name: *const fn (list: *runtime.Instance, document: *runtime.Instance, name: kept_lists.Name) anyerror!void,
    /// Whether `list` is getElementsByName()'s of the document and the name that are asked.
    is_by_name: kept_lists.IsOf,
    named_controls: *const fn (*runtime.Instance, *runtime.Instance, []const u8) anyerror!void,
    named_form_images: *const fn (*runtime.Instance, *runtime.Instance, []const u8) anyerror!void,
    /// Make `list` - just created, empty - `root`'s children: the live
    /// collection Node's childNodes getter returns.
    child_nodes: *const fn (list: *runtime.Instance, root: *runtime.Instance) anyerror!void,
};

/// Process-wide, written once at start-up (process_start.zig).
var implementation: Hook(?Implementation) = .init(null);

/// Called by NodeList's installHooks, once, at process start (process_start.zig).
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// Make `list` - a NodeList just created, empty - the static list of
/// `nodes`, in order.
pub fn setStatic(list: *runtime.Instance, nodes: []const *runtime.Instance) !void {
    try (implementation.get() orelse return error.NotSupported).set_static(list, nodes);
}

/// `setStatic` of what querySelectorAll() found below `searched`, in tree order, behind the places that node_holds.ListNodes.take asks
/// for. `list` may take the array of `found`, made with the
/// allocator of its Browser (runtime.allocatorOf), but for one that is `borrowed`: the caller's own.
pub fn setFound(list: *runtime.Instance, searched: *NodeBase, found: *std.ArrayList(*NodeBase), borrowed: bool) !void {
    try (implementation.get() orelse return error.NotSupported).set_found(list, searched, found, borrowed);
}

/// What can be remembered of what `list` was given by `setFound`, or null for nothing.
pub fn lend(list: *runtime.Instance) ?Answer {
    return (implementation.get() orelse return null).lend(list);
}

/// `setFound` of what `answer` remembers of a search of `searched`.
pub fn setAgain(list: *runtime.Instance, searched: *NodeBase, answer: *const Answer) !void {
    try (implementation.get() orelse return error.NotSupported).set_again(list, searched, answer);
}

pub fn labels(list: *runtime.Instance, element: *runtime.Instance) !void {
    try (implementation.get() orelse return error.NotSupported).labels(list, element);
}

pub fn namedControls(list: *runtime.Instance, collection: *runtime.Instance, name: []const u8) !void {
    try (implementation.get() orelse return error.NotSupported).named_controls(list, collection, name);
}

/// HTML form named access: live image candidates, with the form held as root.
pub fn namedFormImages(list: *runtime.Instance, form: *runtime.Instance, name: []const u8) !void {
    try (implementation.get() orelse return error.NotSupported).named_form_images(list, form, name);
}

/// DOM childNodes: "a NodeList rooted at this matching only children" - live.
pub fn childNodes(list: *runtime.Instance, root: *runtime.Instance) !void {
    try (implementation.get() orelse return error.NotSupported).child_nodes(list, root);
}

/// What getElementsByName returns (lane perf2): the live NodeList made for
/// `document` and `name` before, while it lives, else a new one, kept (dom.kept_lists).
/// HTML 3.1.3: "When the method is invoked on a Document object again with
/// the same argument, the user agent may return the same as the object
/// returned by the earlier call." The caller hands it to
/// script and never frees it.
pub inline fn elementsByNameFor(document: *const NodeBase, name: kept_lists.Name) !*runtime.Instance {
    const asked: kept_lists.Asked = .{ .kind = .elements_by_name, .root = document, .instance = document.instance(), .name = name };
    return keptByName(&asked) orelse newByName(&asked);
}

/// A new one, kept.
noinline fn newByName(asked: *const kept_lists.Asked) !*runtime.Instance {
    const impl = implementation.get() orelse return error.NotSupported;
    const interfaces = @import("interfaces");
    const document = asked.instance;
    const list = try interfaces.NodeList.init(document.ctx.getAllocator(), document.ctx);
    errdefer runtime.gc.releaseOwned(list);
    try impl.elements_by_name(list, document, asked.name);
    tree_ordered_map.keepList(document, asked, list);
    return list;
}

/// The list that the document that is asked remembers for getElementsByName() of a name, while it stands.
pub inline fn keptByName(asked: *const kept_lists.Asked) ?*runtime.Instance {
    const lists = tree_ordered_map.keptLists(asked.instance) orelse return null;
    return lists.find(asked, (implementation.get() orelse return null).is_by_name);
}

test "setStatic without an installed implementation reports NotSupported" {
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: with no implementation the call does not reach it.
    var list: runtime.Instance = undefined;
    try std.testing.expectError(error.NotSupported, childNodes(&list, &list));
    try std.testing.expectError(error.NotSupported, setStatic(&list, &.{}));
}
