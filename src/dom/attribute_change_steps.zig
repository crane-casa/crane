//! Per-element-type "attribute change steps" (DOM 4.9), which HTML defines
//! for many elements - an iframe's src and srcdoc navigate it, for one.
//!
//! Element runs its own change steps (id, class, slot, event handlers) and
//! then asks this hook, which calls the steps the element's own type
//! installed. An element type's steps read and write that type's state, so
//! its impl installs them here and Element never imports it. The shape of
//! `navigable_container.zig`, keyed by element: each owner installs steps for
//! the HTML local name it implements.
//! Namespace-wide attributes, such as HTML and SVG nonce, use a second list
//! keyed by attribute local name and element namespace. Their owners may
//! install a borrowed private-value reader beside the change step.
//!
//! Spec: https://dom.spec.whatwg.org/#concept-element-attributes-change-ext
//!
//! lint-impls: hook for HTMLIFrameElement, HTMLScriptElement, HTMLDetailsElement, HTMLLinkElement, HTMLInputElement, HTMLSlotElement, HTMLElement, SVGElement, SVGStyleElement, SVGScriptElement

const std = @import("std");
const hook = @import("hook.zig");
const runtime = @import("runtime");
const attribute_names = @import("attribute_names.zig");

/// The attribute change steps of one element type: given the element, the
/// attribute's local name, its old value and new value (null when absent),
/// and its namespace.
pub const Steps = *const fn (
    element: *runtime.Instance,
    local_name: []const u8,
    old_value: ?[]const u8,
    value: ?[]const u8,
    namespace: ?[]const u8,
) void;

/// Which of Element's own steps a change of one name has (D16; the red
/// state: no name has any, and every change asks by string).
pub const OwnSteps = packed struct(u16) {
    references: bool = false,
    id: bool = false,
    name: bool = false,
    slot: bool = false,
    event_handler: bool = false,
    style: bool = false,
    background: bool = false,
    resource: bool = false,
    form_association: bool = false,
    form_past_names: bool = false,
    form_owner: bool = false,
    _unused: u5 = 0,

    pub inline fn any(self: OwnSteps) bool {
        return @as(u16, @bitCast(self)) != 0;
    }
};

/// What the name of a changed attribute says about its steps.
pub const Key = struct {
    namespaced: bool,

    pub inline fn of(_: attribute_names.NameId, name: *const attribute_names.QualifiedName) Key {
        return .{ .namespaced = name.namespace_uri != null };
    }

    pub inline fn own(_: Key) OwnSteps {
        return .{};
    }
};

const Entry = struct {
    /// The element's local name, in the HTML namespace.
    element: []const u8,
    steps: Steps,
};

/// A namespace-wide attribute step, and an optional reader for its private
/// value. The reader borrows until that value next changes; IDL getters copy.
pub const AttributeSteps = struct {
    change: Steps,
    read: ?*const fn (element: *runtime.Instance) []const u8 = null,
    /// Whether the step takes the attribute in a namespace too.
    namespaced: bool = false,
};

const AttributeEntry = struct {
    element_namespace: []const u8,
    attribute: []const u8,
    steps: AttributeSteps,
};

/// Few element types have steps, so a short list beats a map. Sixteen types
/// install steps (the slot element made it sixteen); an entry dropped here is
/// a type whose steps never run, so the bound stays well above the count.
const max_entries = 32;
/// Per (namespace, attribute) steps: nine at lane quick1 (2026-11-12: the
/// nonce step for each of the three namespaces whose elements include
/// HTMLOrSVGOrMathMLElement), ten with the SVG style element's media step
/// (quick1 b4), eleven with the SVG script element's href step (lane blk2);
/// past the bound, the process start panics. Two owners may install steps
/// for one (namespace, attribute) - SVG's href is a resource reference
/// (style/svg_resources.zig) and an SVG script's URL - and each runs.
const max_attribute_entries = 16;
/// SVG element types with steps of their own: the four animation elements
/// (SVG Animations 2, lane dnd1).
const max_svg_entries = 8;
const Tables = struct {
    elements: hook.List(Entry, max_entries) = .empty,
    attributes: hook.List(AttributeEntry, max_attribute_entries) = .empty,
    /// Keyed by local name in the SVG namespace (`Entry.element` holds it).
    svg_elements: hook.List(Entry, max_svg_entries) = .empty,
    /// For each name length (`lengthBucket`), the entries of `elements` and of
    /// `attributes` whose name has it, a bit per entry: every attribute change
    /// of every element asks both lists, and a scan compared up to 32 element
    /// names and 16 attribute names each time (about 160 instructions an
    /// attribute; lane ins653, [ruling ins653-10]). Rebuilt by each install,
    /// in the same write.
    elements_by_length: [length_buckets]ElementMask = @splat(0),
    attributes_by_length: [length_buckets]AttributeMask = @splat(0),

    fn index(self: *Tables) void {
        self.elements_by_length = @splat(0);
        for (self.elements.slice(), 0..) |entry, i| self.elements_by_length[lengthBucket(entry.element.len)] |= @as(ElementMask, 1) << @intCast(i);
        self.attributes_by_length = @splat(0);
        for (self.attributes.slice(), 0..) |entry, i| self.attributes_by_length[lengthBucket(entry.attribute.len)] |= @as(AttributeMask, 1) << @intCast(i);
    }
};

const ElementMask = u32;
const AttributeMask = u16;
comptime {
    if (@bitSizeOf(ElementMask) < max_entries or @bitSizeOf(AttributeMask) < max_attribute_entries) @compileError("attribute_change_steps: a length bucket's mask has a bit per entry");
}
/// Names up to 22 bytes have a bucket each; every longer one shares the last.
const length_buckets = 24;
fn lengthBucket(len: usize) usize {
    return @min(len, length_buckets - 1);
}
/// Process-wide, written once at start-up (hook.zig).
var entries: hook.Hook(Tables) = .init(.{});

/// A test's swap of the steps tables for empty ones, whose own steps it may
/// install until the returned guard's `restore()` (Hook.overrideForTest;
/// global_settings.zig's shape). Lane nd2 batch 2's red test needs a step
/// that runs before another and changes the element, which no installed
/// step does today.
pub fn overrideForTest() @TypeOf(entries).Override {
    return entries.overrideForTest(.{});
}

/// Install `steps` for HTML elements whose local name is `element` (a string
/// that lives for the program). Idempotent: installing the same steps again
/// changes nothing; installing different ones replaces them.
pub fn install(element: []const u8, steps: Steps) void {
    const tables = entries.installing();
    for (tables.elements.mutableSlice()) |*entry| {
        if (std.mem.eql(u8, entry.element, element)) {
            // The same steps again write nothing (hook.zig, Hook.install).
            if (entry.steps != steps) entry.steps = steps;
            return;
        }
    }
    tables.elements.append(.{ .element = element, .steps = steps });
    tables.index();
}

/// Install `steps` for SVG elements whose local name is `element` (a string
/// that lives for the program): `install`'s contract, in the SVG namespace.
pub fn installForSvgElement(element: []const u8, steps: Steps) void {
    const tables = entries.installing();
    for (tables.svg_elements.mutableSlice()) |*entry| {
        if (std.mem.eql(u8, entry.element, element)) {
            if (entry.steps != steps) entry.steps = steps;
            return;
        }
    }
    tables.svg_elements.append(.{ .element = element, .steps = steps });
}

/// Run the attribute change steps an SVG element's type installed, if any.
/// The caller has checked that `element` is in the SVG namespace.
pub fn runSvg(
    element: *runtime.Instance,
    element_local_name: []const u8,
    local_name: []const u8,
    old_value: ?[]const u8,
    value: ?[]const u8,
    namespace: ?[]const u8,
) void {
    for (entries.read().svg_elements.slice()) |entry| {
        if (std.mem.eql(u8, entry.element, element_local_name)) {
            entry.steps(element, local_name, old_value, value, namespace);
            return;
        }
    }
}

/// Install once, at process start, for an ATTRIBUTE local name on every
/// element in `namespace`. The strings live for the process. Idempotent per
/// change step: installing the same `steps.change` again for the same
/// (namespace, attribute) updates its reader; a different change step is
/// another owner's, and both run. One key's owners are kept adjacent, so a
/// change stops looking at the first entry after them (`runForAttribute`).
pub fn installForAttribute(namespace: []const u8, attribute_local_name: []const u8, steps: AttributeSteps) void {
    const tables = entries.installing();
    var last_of_key: ?usize = null;
    for (tables.attributes.mutableSlice(), 0..) |*entry, index| {
        if (!std.mem.eql(u8, entry.attribute, attribute_local_name) or !std.mem.eql(u8, entry.element_namespace, namespace)) continue;
        if (entry.steps.change == steps.change) {
            if (!std.meta.eql(entry.steps, steps)) entry.steps = steps;
            return;
        }
        last_of_key = index;
    }
    tables.attributes.append(.{ .element_namespace = namespace, .attribute = attribute_local_name, .steps = steps });
    // Another owner's steps for the key: move the new entry right after them.
    if (last_of_key) |index| {
        const all = tables.attributes.mutableSlice();
        std.mem.rotate(AttributeEntry, all[index + 1 ..], all.len - index - 2);
    }
    tables.index();
}

/// HTML 2.5.6's nonce step applies to both HTML and SVG elements. Compare
/// the attribute's length and bytes FIRST: ordinary attributes do no
/// namespace lookup, state lookup or allocation in this hook.
pub fn runForAttribute(element: *runtime.Instance, element_namespace: []const u8, local_name: []const u8, old_value: ?[]const u8, value: ?[]const u8, namespace: ?[]const u8) void {
    const tables = entries.read();
    const all = tables.attributes.slice();
    // Only the entries whose attribute name has this length; a key's owners are
    // adjacent and in order (installForAttribute), and each runs.
    var bits = tables.attributes_by_length[lengthBucket(local_name.len)];
    while (bits != 0) : (bits &= bits - 1) {
        const entry = all[@ctz(bits)];
        if (!std.mem.eql(u8, entry.attribute, local_name)) continue;
        if (!std.mem.eql(u8, entry.element_namespace, element_namespace)) continue;
        entry.steps.change(element, local_name, old_value, value, namespace);
    }
}

/// Read the private value installed beside an attribute's change step.
/// Borrowed until its next change: callers copy anything they keep.
pub fn readForAttribute(element: *runtime.Instance, element_namespace: []const u8, local_name: []const u8) ?[]const u8 {
    const tables = entries.read();
    var bits = tables.attributes_by_length[lengthBucket(local_name.len)];
    while (bits != 0) : (bits &= bits - 1) {
        const entry = tables.attributes.slice()[@ctz(bits)];
        if (!std.mem.eql(u8, entry.attribute, local_name)) continue;
        if (!std.mem.eql(u8, entry.element_namespace, element_namespace)) continue;
        const read = entry.steps.read orelse return null;
        return read(element);
    }
    return null;
}

/// Run the attribute change steps `element`'s type installed, if any.
/// `element_local_name` is the element's local name; the caller has already
/// checked it is an HTML element.
pub fn run(
    element: *runtime.Instance,
    element_local_name: []const u8,
    local_name: []const u8,
    old_value: ?[]const u8,
    value: ?[]const u8,
    namespace: ?[]const u8,
) void {
    const tables = entries.read();
    // Only the element types whose name has this length (a div asks one or two).
    var bits = tables.elements_by_length[lengthBucket(element_local_name.len)];
    while (bits != 0) : (bits &= bits - 1) {
        const entry = tables.elements.slice()[@ctz(bits)];
        if (std.mem.eql(u8, entry.element, element_local_name)) {
            entry.steps(element, local_name, old_value, value, namespace);
            return;
        }
    }
}

test "steps run only for the element type that installed them, once however often installed" {
    const override = entries.overrideForTest(.{});
    defer override.restore();
    // The test's steps: their count lives in the test, not in the product.
    const Test = struct {
        var calls: usize = 0;
        fn steps(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            calls += 1;
        }
    };
    install("x-test", &Test.steps);
    install("x-test", &Test.steps);
    try std.testing.expectEqual(@as(usize, 1), entries.get().elements.len);
    // Never dereferenced: the steps ignore the element.
    var element: runtime.Instance = undefined;
    run(&element, "x-test", "src", null, "a", null);
    run(&element, "div", "src", null, "a", null);
    try std.testing.expectEqual(@as(usize, 1), Test.calls);
}

test "attribute steps dispatch by attribute then element namespace, with an independent reader" {
    const override = entries.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        var calls: usize = 0;
        fn steps(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            calls += 1;
        }
    };
    const Read = struct {
        fn read(_: *runtime.Instance) []const u8 {
            return "private slot";
        }
    };
    installForAttribute("urn:a", "nonce", .{ .change = &Test.steps, .read = &Read.read });
    installForAttribute("urn:a", "nonce", .{ .change = &Test.steps, .read = &Read.read });
    try std.testing.expectEqual(@as(usize, 1), entries.get().attributes.len);
    var element: runtime.Instance = undefined;
    runForAttribute(&element, "urn:a", "nonce", null, "value", null);
    runForAttribute(&element, "urn:a", "class", null, "value", null);
    runForAttribute(&element, "urn:b", "nonce", null, "value", null);
    try std.testing.expectEqual(@as(usize, 1), Test.calls);
    try std.testing.expectEqualStrings("private slot", readForAttribute(&element, "urn:a", "nonce").?);
    try std.testing.expect(readForAttribute(&element, "urn:b", "nonce") == null);
}

test "two owners' steps for one (namespace, attribute) both run, each installed once" {
    const override = entries.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        var first: usize = 0;
        var second: usize = 0;
        fn one(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            first += 1;
        }
        fn two(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            second += 1;
        }
    };
    installForAttribute("urn:a", "href", .{ .change = &Test.one });
    installForAttribute("urn:a", "nonce", .{ .change = &Test.one });
    installForAttribute("urn:a", "href", .{ .change = &Test.two });
    installForAttribute("urn:a", "href", .{ .change = &Test.one });
    try std.testing.expectEqual(@as(usize, 3), entries.get().attributes.len);
    // The key's owners are adjacent, the other key after them.
    try std.testing.expectEqualStrings("href", entries.get().attributes.slice()[1].attribute);
    try std.testing.expectEqualStrings("nonce", entries.get().attributes.slice()[2].attribute);
    var element: runtime.Instance = undefined;
    runForAttribute(&element, "urn:a", "href", null, "x", null);
    try std.testing.expectEqual(@as(usize, 1), Test.first);
    try std.testing.expectEqual(@as(usize, 1), Test.second);
}

test "the steps a change runs are found by their name's length bucket: same-length names, a long name, adjacent owners" {
    // [ruling ins653-10]: run and runForAttribute read only the entries whose name has the changed
    // name's length (Tables.elements_by_length, attributes_by_length).
    const override = entries.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        var a: usize = 0;
        var b: usize = 0;
        var long: usize = 0;
        var first_owner: usize = 0;
        var second_owner: usize = 0;
        fn stepsA(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            a += 1;
        }
        fn stepsB(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            b += 1;
        }
        fn stepsLong(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            long += 1;
        }
        fn firstOwner(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            first_owner += 1;
        }
        fn secondOwner(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            second_owner += 1;
        }
    };
    install("img", &Test.stepsA);
    install("del", &Test.stepsB);
    install("x-a-very-long-element-name-indeed", &Test.stepsLong);
    installForAttribute("urn:x", "href", .{ .change = &Test.firstOwner });
    installForAttribute("urn:x", "name", .{ .change = &Test.stepsA });
    installForAttribute("urn:x", "href", .{ .change = &Test.secondOwner });
    // Never dereferenced: the steps ignore the element.
    var element: runtime.Instance = undefined;
    run(&element, "del", "src", null, "a", null);
    run(&element, "img", "src", null, "a", null);
    run(&element, "div", "src", null, "a", null);
    run(&element, "x-a-very-long-element-name-indeed", "src", null, "a", null);
    run(&element, "x-a-very-long-element-name-other", "src", null, "a", null);
    try std.testing.expectEqual(@as(usize, 1), Test.a);
    try std.testing.expectEqual(@as(usize, 1), Test.b);
    try std.testing.expectEqual(@as(usize, 1), Test.long);
    runForAttribute(&element, "urn:x", "href", null, "a", null);
    runForAttribute(&element, "urn:x", "hreg", null, "a", null);
    runForAttribute(&element, "urn:y", "href", null, "a", null);
    try std.testing.expectEqual(@as(usize, 1), Test.first_owner);
    try std.testing.expectEqual(@as(usize, 1), Test.second_owner);
    try std.testing.expectEqual(@as(usize, 1), Test.a);
}
