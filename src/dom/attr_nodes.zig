//! DOM § 4.9.2 Attr nodes, as the rest of the engine makes and reaches them
//! where no IDL member fits.
//!
//! An element stores its attributes' data and makes an Attr node for one only
//! when script asks for it - `getAttributeNode`, `attributes`, and so on - the
//! design of Blink's Element::EnsureAttr and WebKit's Element::ensureAttr. A
//! node made that way needs its namespace, prefix and local name, which IDL
//! gives no setter for (`make`); one whose attribute is removed must keep the
//! attribute's last value and lose its element. Neither the Element impl nor
//! Document's attribute factories may reach into the Attr impl for that, so
//! the Attr impl installs the implementation here, once, at process start
//! (its installHooks).
//!
//! lint-impls: hook for Attr
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;

const runtime = @import("runtime");
const interfaces = @import("interfaces");
const attribute_names = @import("attribute_names.zig");
const node_base = @import("node_base.zig");
const node_copy = @import("node_copy.zig");
const node_document = @import("node_document.zig");
const prepared_elements = @import("prepared_elements.zig");
const NameId = attribute_names.NameId;
const NodeBase = node_base.NodeBase;

pub const Error = error{ InvalidStateError, OutOfMemory };

/// What the Attr impl supplies.
pub const Implementation = struct {
    name: *const fn (attr: *const runtime.Instance) ?NameId,
    attach: *const fn (attr: *runtime.Instance, element: *runtime.Instance) Error!void,
    detach: *const fn (attr: *runtime.Instance, value: []const u8) Error!void,
};

/// Process-wide, written once at start-up (process_start.zig).
var implementation: Hook(?Implementation) = .init(null);

/// Called by Attr's installHooks, once, at process start (process_start.zig).
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// A new Attr node of the realm `ctx`: `name` is the number of its namespace,
/// namespace prefix and local name, its value is empty, it is no element's
/// and its node document is `document`, a live Document's node.
///
/// The caller's reference on `name` is the node's from here, and gone where
/// this fails.
///
/// The first of a document is made by its steps, and each one after it as
/// that was (dom.prepared_elements), which is what `createAttribute` in a loop
/// asks for.
pub fn make(document: *NodeBase, ctx: runtime.Context, name: NameId) !*NodeBase {
    const instance = document.instance();
    if (instance.ctx == ctx) {
        if (prepared_elements.makeAttribute(document, name)) |attr| return attr;
        if (node_copy.newIn(interfaces.Attr, document, .{ .named = name })) |attr| {
            prepared_elements.learnAttribute(document, attr);
            return attr;
        }
    }
    const attr = interfaces.Attr.initWith(runtime.allocatorOf(instance), ctx, .{ .named = name }) catch |err| {
        attribute_names.release(runtime.BrowserScope.ofInstance(instance), name);
        return err;
    };
    errdefer interfaces.Attr.deinit(attr);
    try node_document.set(attr, instance);
    return node_base.ofState(attr.state);
}

/// The number of `attr`'s namespace, namespace prefix and local name. BORROWED:
/// a holder takes a reference of its own (attribute_names.retain). Null for
/// what is no Attr.
pub fn nameOf(attr: *const runtime.Instance) ?NameId {
    return (implementation.get() orelse return null).name(attr);
}

/// `attr` now stands for an attribute of `element`: its element is
/// `element`, its node document `element`'s, and its value is read from
/// `element`'s attribute list.
pub fn attach(attr: *runtime.Instance, element: *runtime.Instance) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.attach(attr, element);
}

/// The attribute `attr` stood for was removed or replaced: `attr` keeps
/// `value` and has no element.
pub fn detach(attr: *runtime.Instance, value: []const u8) Error!void {
    const impl = implementation.get() orelse return error.InvalidStateError;
    return impl.detach(attr, value);
}
