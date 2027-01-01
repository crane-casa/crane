//! Whether an object element is a replaced box, as the hook its impl sets
//! it through (HTML 15.4.1: "An object element that represents an image,
//! plugin, or its content navigable is expected to be treated as a replaced
//! element. Other object elements are expected to be treated as ordinary
//! elements in the rendering model" - its fallback content laid out as its
//! children). What it represents is the object's processing state
//! (html.embedded_content), which only HTMLObjectElement's impl reaches; the
//! layout source asks here. An embed element is a replaced element whatever
//! it represents (the same section), so it needs no answer.
//!
//! And what an object or an embed inside an object does when that object is
//! known to show its nested content (`nestedContentShown`; GitHub #2493).
//!
//! lint-impls: hook for HTMLObjectElement, HTMLEmbedElement

const runtime = @import("runtime");
const Hook = @import("hook.zig").Hook;
const NodeBase = @import("node_base.zig").NodeBase;
const element_data = @import("element_data.zig");

/// What HTMLObjectElement's impl supplies.
pub const Implementation = struct {
    /// Whether `object` (an HTML object element) represents its nested
    /// content - not an image, a plugin or its content navigable.
    represents_nested_content: *const fn (object: *runtime.Instance) bool,
    /// Whether that is what it has to show, and not what stands in for its
    /// resource until that has come.
    shows_nested_content: *const fn (object: *runtime.Instance) bool,
};

// process-wide: hook table written once at process start by HTMLObjectElement.installHooks; what each object represents is its own state
var implementation: Hook(?Implementation) = .init(null);

/// Called by HTMLObjectElement's installHooks, once, at process start.
pub fn install(impl: Implementation) void {
    implementation.install(impl);
}

/// What an element that waits for an object around it does once that shows what is in it.
const Nested = struct {
    object: ?*const fn (object: *runtime.Instance) void = null,
    embed: ?*const fn (embed: *runtime.Instance) void = null,
};

// process-wide: hook table written once at process start by HTMLObjectElement.installHooks and HTMLEmbedElement.installHooks; what each element waits for is its own state
var nested: Hook(Nested) = .init(.{});

/// HTMLObjectElement's installHooks, and HTMLEmbedElement's.
pub fn installNested(comptime which: enum { object, embed }, steps: *const fn (element: *runtime.Instance) void) void {
    nested.installField(@tagName(which), steps);
}

/// `object` shows its nested content from now on: the objects and the embeds in that are told.
pub fn nestedContentShown(object: *NodeBase) void {
    var at = object.firstChild();
    while (at) |node| {
        // (It tells nobody but the element, which queues a task.)
        if (element_data.ofNode(node)) |data| {
            const steps = if (data.name.is(.html, "object")) nested.read().object else if (data.name.is(.html, "embed")) nested.read().embed else null;
            if (steps) |run| run(node.instance());
        }
        at = node.firstChild() orelse next: {
            var above = node;
            while (true) {
                if (above == object) break :next null;
                if (above.next_sibling) |sibling| break :next sibling;
                above = above.parent_node orelse break :next null;
            }
        };
    }
}

/// Whether `object` lays out as an ordinary element - its children, the
/// fallback content - rather than as a replaced box. False with no
/// implementation installed (a replaced box, as before the object decides).
pub fn representsNestedContent(object: *runtime.Instance) bool {
    const impl = implementation.get() orelse return false;
    return impl.represents_nested_content(object);
}

/// Whether the nested content of `object` is text of the page's (innerText;
/// GitHub #1411): not before its steps have run, nor while its resource is
/// fetched, when a layout has a box for that content already.
pub fn showsNestedContent(object: *runtime.Instance) bool {
    const impl = implementation.get() orelse return false;
    return impl.shows_nested_content(object);
}

test "with no HTMLObjectElement installed, an object is a replaced box" {
    const std = @import("std");
    const override = implementation.overrideForTest(null);
    defer override.restore();
    // Never dereferenced: with no implementation the call does not reach it.
    var object: runtime.Instance = undefined;
    try std.testing.expect(!representsNestedContent(&object));
    try std.testing.expect(!showsNestedContent(&object));
}
