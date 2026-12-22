//! Implementation for CSSStyleDeclaration interface (CSSOM 6.6.1)
//!
//! A CSSStyleDeclaration object is a view of a CSS declaration block
//! (css.declarations.DeclarationBlock). Three kinds of block stand behind
//! one:
//!
//! - `inline_style`: an element's style attribute's block (CSSOM 7.1
//!   `element.style`), which the element keeps in its style state
//!   (dom.style.inline_style) - so the declarations outlive this object,
//!   whose wrapper the collector may take - and which every change writes
//!   back to the style attribute ("update style attribute for").
//! - `computed`: getComputedStyle()'s live, read-only view (CSSOM 7.2):
//!   every member resolves the element's computed style now
//!   (dom.style.computedStyle) and reads the resolved values of every
//!   supported longhand, in lexicographic order, then its custom properties.
//!   It holds its element, as Blink's CSSComputedStyleDeclaration holds its
//!   Member<Element>, and keeps the list of its style's custom-property
//!   names from one `length` or `item(i)` to the next while the style's
//!   custom-property data is the same (InternalState.CustomNames).
//! - `rule`: a CSS rule's declaration block (CSSOM 6.4.3 CSSStyleRule
//!   `style`), which the rule (dom.style.Rule, held) owns - every change
//!   moves its sheet's version, so the sheet is compiled again for the
//!   cascade - and whose rule is `parentRule`.
//! - `detached`: a block of the object's own (an object script cannot
//!   otherwise make).
//!
//! Spec: https://drafts.csswg.org/cssom-1/#the-cssstyledeclaration-interface

const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const log = std.log.scoped(.css);
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const webidl = @import("webidl");
const css = @import("css");
const dom = @import("dom");
const CSSStyleDeclaration = interfaces.CSSStyleDeclaration;

const DeclarationBlock = css.declarations.DeclarationBlock;
const ComputedStyle = css.computed_style.ComputedStyle;
const properties = css.properties;

pub const State = CSSStyleDeclaration.State;

pub const ImplError = error{
    NotImplemented,
    OutOfMemory,
};

/// Facts given at construction (interfaces.X.initWith): the element whose
/// inline style this is, or the element (and pseudo-element) whose computed
/// style this is.
pub const construction_args = .{ "inline_owner", "computed_for", "rule_block_of" };

/// getComputedStyle's object: its element and pseudo-element.
pub const ComputedFor = dom.style.ComputedFor;

/// Its state, kept by value in its own generated State (runtime.OwnState;
/// GitHub #598 round 2): every getComputedStyle makes one, and the address-
/// keyed side table it was kept in cost each a table insert, a removal at its
/// collection, and a lookup on every read - about 700 instructions a call.
const Own = runtime.OwnState(State, InternalState);

/// The edge from a computed declaration to its element (dom.node_holds).
const element_slot: @import("engine").TracedSlot = .{ .name = "CSSStyleDeclaration:element" };

pub const InternalState = struct {
    /// What stands behind the object, one payload per kind: an object pays
    /// for its own kind only (lane rare1). Blink keeps the kinds apart the
    /// same way: InlineCSSStyleDeclaration holds its parent element only,
    /// CSSComputedStyleDeclaration its element and pseudo id,
    /// MutableCSSPropertyValueSet its properties.
    kind: Kind,

    pub const Kind = union(enum) {
        inline_style: InlineOwner,
        /// By value: every getComputedStyle makes one, and what it reads was
        /// a block of its own, 160 bytes made and freed with each - about
        /// 1,400 instructions of the 13,500 a call costs (GitHub #598).
        computed: Computed,
        /// The rule whose block this is, held.
        rule: *dom.style.Rule,
        /// A block of the object's own, made for it. It carries the
        /// allocator it was made with.
        detached: *DeclarationBlock,
    };

    /// Kept in the instance's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    /// The owner element, a raw back link - the element keeps this object
    /// ([SameObject]), not the other way.
    const InlineOwner = struct {
        element: *runtime.Instance,
        generation: u64,
    };

    const Computed = struct {
        /// The element, held.
        element: dom.node_holds.NodeMemberHold = .{},
        /// Null for nearly every one: no pseudo-element, and nobody has
        /// listed its custom properties.
        rare: ?*Rare = null,

        fn pseudo(self: *const Computed) ?[]const u8 {
            return if (self.rare) |rare| rare.pseudo else null;
        }

        /// The rare part, made now when there is none.
        fn ensureRare(self: *Computed, allocator: std.mem.Allocator) !*Rare {
            if (self.rare) |rare| return rare;
            const rare = try allocator.create(Rare);
            rare.* = .{ .allocator = allocator };
            self.rare = rare;
            return rare;
        }
    };

    /// What few computed declarations have.
    const Rare = struct {
        /// The allocator this block, `pseudo` and `custom_names` were made
        /// with.
        allocator: std.mem.Allocator,
        pseudo: ?[]u8 = null,
        no_object: bool = false,
        /// The custom-property names its style listed at the last read that
        /// needed them (CustomNames).
        custom_names: CustomNames = .{},

        fn destroy(self: *Rare) void {
            self.custom_names.clear(self.allocator);
            if (self.pseudo) |p| self.allocator.free(p);
            self.allocator.destroy(self);
        }
    };

    /// A computed declaration's list of its style's custom-property names
    /// (ComputedStyle.customNames: code-point order), kept from one `length`
    /// or `item(i)` to the next - GitHub #424: built on every call, it made
    /// each call O(n) in the custom properties and an enumeration O(n^2)
    /// (973 names, 529 custom, on each nytimes.com element). Blink keeps the
    /// list on the style itself, built once (core/style/computed_style.cc
    /// ComputedStyle::GetVariableNames, cached_data_->variable_names_, read
    /// by CSSComputedStyleDeclaration::length() and item(); chromium
    /// bd2f10e719cc), so a style that changes is a new list.
    ///
    /// The list is a function of three objects of the style: its inherited
    /// and its own custom-property records and its registrations snapshot.
    /// It is kept with a REFERENCE on each (both kinds are refcounted and
    /// never changed after they are made), so the next read's style uses
    /// the list only when it holds those very objects - an address compare
    /// that is exact because nothing can free and reuse an object this
    /// holds (lesson architecture-a-cache-keyed-by-address-must-exclude-
    /// objects-their-owner-rewrites-in-place) - and the names, borrowed
    /// from them, stay valid. Any other style builds the list again. The
    /// records are made with their element's realm allocator, the Browser's
    /// general memory every realm of it shares, on the window agent's
    /// thread, like this object.
    const CustomNames = struct {
        custom: ?*css.custom_properties.CustomProperties = null,
        custom_own: ?*css.custom_properties.CustomProperties = null,
        registered: ?*css.registered_properties.Snapshot = null,
        /// Null: no list kept.
        names: ?[]const []const u8 = null,

        /// The kept list, when `style` is made of the objects it was built
        /// from.
        fn of(self: *const CustomNames, style: *const ComputedStyle) ?[]const []const u8 {
            const names = self.names orelse return null;
            if (self.custom != style.custom or self.custom_own != style.custom_own or self.registered != style.registered) return null;
            return names;
        }

        /// `style`'s list, kept in place of the one before.
        fn rebuild(self: *CustomNames, allocator: std.mem.Allocator, style: *const ComputedStyle) ![]const []const u8 {
            const names = try style.customNames(allocator);
            self.clear(allocator);
            if (style.custom) |r| r.retain();
            if (style.custom_own) |r| r.retain();
            if (style.registered) |s| s.retain();
            self.* = .{ .custom = style.custom, .custom_own = style.custom_own, .registered = style.registered, .names = names };
            return names;
        }

        fn clear(self: *CustomNames, allocator: std.mem.Allocator) void {
            if (self.names) |names| allocator.free(names);
            if (self.custom) |r| r.release();
            if (self.custom_own) |r| r.release();
            if (self.registered) |s| s.release();
            self.* = .{};
        }
    };

    /// What the state holds, let go - from deinitOwn (the instance's own
    /// teardown), never from a sweep at its Browser's end: it needs its
    /// instance, which the sweep does not give. Not named `deinit` - that
    /// name is the registry's optional no-argument hook (`@hasDecl(T,
    /// "deinit")`), which a private declaration never answered (Zig 0.17's
    /// @hasDecl sees only `pub` ones; tools/lint_hasdecl.zig).
    fn release(self: *InternalState, instance: *runtime.Instance) void {
        switch (self.kind) {
            .inline_style => {},
            .computed => |*computed| {
                // The kept names' records first, while the element they came
                // from is still held.
                if (computed.rare) |rare| rare.destroy();
                computed.rare = null;
                computed.element.release(instance, element_slot);
            },
            .rule => |held| held.unref(),
            .detached => |block| {
                const allocator = block.allocator;
                block.deinit();
                allocator.destroy(block);
            },
        }
    }

    /// runtime.VTable.trace_held_nodes (the wrapper redesign's P6, design
    /// 4.4 "Holders"): a computed declaration's element, in the collector's
    /// atomic pause (Blink's CSSComputedStyleDeclaration::Trace visits its
    /// element_). Makes no wrapper.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *@import("engine").Tracer) void {
        const self = Own.get(instance) orelse return;
        if (self.kind == .computed) self.kind.computed.element.trace(tracer);
    }

    /// An inline declaration's element, while it lives.
    fn inlineOwner(self: *const InternalState) ?*runtime.Instance {
        if (self.kind != .inline_style) return null;
        const owner = self.kind.inline_style;
        if (runtime.SlabAllocator.generationOf(owner.element) != owner.generation) return null;
        return owner.element;
    }

    /// The rule of a rule's declaration block.
    fn ruleOf(self: *const InternalState) ?*dom.style.Rule {
        return if (self.kind == .rule) self.kind.rule else null;
    }
};

pub fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// The construction chain's own step: the state, and the facts given.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    // A declaration is made with its realm's allocator, which outlives it:
    // reads take their temporaries from the realm's, and the state keeps no
    // allocator of its own. What it does keep is freed by the allocator kept
    // with it (`Rare.allocator`, the block's), so no block is made by one and
    // freed by another.
    if (builtin.mode == .debug) invariant.assert(allocator.ptr == instance.ctx.allocator.ptr and allocator.vtable == instance.ctx.allocator.vtable, @src());
    // In the instance's own State block, which goes with it (`Own.remove`
    // clears its live bit).
    const internal = try Own.create(instance);
    // A failure below frees the instance without its deinit (the
    // construction chain's errdefer): what was made goes there
    // (tests/dom/bx1_transform_alias_test.zig's allocation-failure reads).
    errdefer Own.remove(instance);
    if (@hasField(@TypeOf(args), "inline_owner")) {
        const owner: *runtime.Instance = args.inline_owner;
        internal.* = .{ .kind = .{ .inline_style = .{ .element = owner, .generation = runtime.SlabAllocator.generationOf(owner) } } };
    } else if (@hasField(@TypeOf(args), "computed_for")) {
        const target: ComputedFor = args.computed_for;
        var computed: InternalState.Computed = .{};
        if (target.no_object or target.pseudo != null) {
            const rare = try computed.ensureRare(allocator);
            errdefer rare.destroy();
            rare.no_object = target.no_object;
            if (target.pseudo) |p| rare.pseudo = try allocator.dupe(u8, p);
        }
        internal.* = .{ .kind = .{ .computed = computed } };
        internal.kind.computed.element.take(instance, target.element, element_slot);
    } else if (@hasField(@TypeOf(args), "rule_block_of")) {
        const rule: *dom.style.Rule = args.rule_block_of;
        rule.ref();
        internal.* = .{ .kind = .{ .rule = rule } };
    } else {
        // `detached`: a block of its own.
        const block = try allocator.create(DeclarationBlock);
        block.* = DeclarationBlock.init(allocator);
        internal.* = .{ .kind = .{ .detached = block } };
    }
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    if (Own.get(instance)) |internal| internal.release(instance);
    Own.remove(instance);
}

// ============================================================================
// The block behind the object
// ============================================================================

/// The block of a non-computed declaration: the element's inline block, or
/// the object's own.
fn writableBlock(internal: *InternalState) !?*DeclarationBlock {
    return switch (internal.kind) {
        .detached => |block| block,
        .inline_style => blk: {
            const owner = internal.inlineOwner() orelse break :blk null;
            break :blk try dom.style.inline_style.blockOf(owner);
        },
        .rule => |rule| rule.block(),
        .computed => null,
    };
}

fn parseOptions(instance: *runtime.Instance, internal: *InternalState, text: []const u8) std.mem.Allocator.Error!dom.style.engine.resource_loading.ParseContext {
    if (internal.inlineOwner()) |owner| return dom.style.inline_style.parseOptions(owner, text);
    if (internal.ruleOf()) |r| {
        if (r.sheet()) |sheet| return dom.style.engine.resource_loading.ParseContext.forSheet(sheet, instance, text);
        return .{ .parse = .{ .allocator = r.allocator } };
    }
    // A detached block takes what is parsed as its own: its allocator.
    return .{ .parse = .{ .allocator = if (internal.kind == .detached) internal.kind.detached.allocator else instance.ctx.allocator } };
}

/// After a change: a rule's sheet is compiled again; an inline block runs
/// CSSOM "update style attribute for".
fn changed(internal: *InternalState) !void {
    if (internal.ruleOf()) |r| {
        if (r.sheet()) |s| s.changed();
        return;
    }
    const owner = internal.inlineOwner() orelse return;
    try dom.style.inline_style.updateStyleAttribute(owner);
}

/// A computed declaration's style, resolved now and HELD - release it
/// (dom.style.HeldStyle); null when its declarations are empty (CSSOM 7.2
/// step 5's conditions fail).
fn heldStyleOf(internal: *InternalState) !?dom.style.HeldStyle {
    if (internal.kind != .computed) return null;
    const computed = &internal.kind.computed;
    const no_object = if (computed.rare) |rare| rare.no_object else false;
    if (!no_object) if (computed.element.get()) |element|
        if (try dom.style.scriptStyle(element, computed.pseudo())) |held| return held;
    // No style (the element left the document, or never had one): the kept
    // custom names go, with the references on a style it no longer has.
    if (computed.rare) |rare| rare.custom_names.clear(rare.allocator);
    return null;
}

/// A computed declaration's element, when it has a computed style.
fn styledElementOf(computed: *const InternalState.Computed) !?*runtime.Instance {
    if (computed.rare) |rare| if (rare.no_object) return null;
    const element = computed.element.get() orelse return null;
    if (!try dom.style.hasComputedStyle(element)) return null;
    return element;
}

/// A computed declaration's custom-property names for `style`, the style
/// its read holds: the kept list when `style` is made of the objects it was
/// built from, else a new one, kept (InternalState.CustomNames). Valid
/// until the next read of this declaration.
fn customNamesOf(instance: *runtime.Instance, internal: *InternalState, style: *const ComputedStyle) ![]const []const u8 {
    const rare = try internal.kind.computed.ensureRare(instance.ctx.allocator);
    if (rare.custom_names.of(style)) |names| return names;
    return rare.custom_names.rebuild(rare.allocator, style);
}

fn ownedString(allocator: std.mem.Allocator, bytes: []const u8) !runtime.DOMString {
    if (bytes.len == 0) return runtime.DOMString.initEmpty();
    return runtime.DOMString.initOwned(try allocator.dupe(u8, bytes));
}

// ============================================================================
// Attributes
// ============================================================================

/// cssText getter: "If the computed flag is set, then return the empty
/// string. Return the result of serializing the declarations."
pub fn get_cssText(instance: *runtime.Instance) anyerror!typedefs.CSSOMString {
    const internal = getInternal(instance) orelse return runtime.DOMString.initEmpty();
    const block = (try writableBlock(internal)) orelse return runtime.DOMString.initEmpty();
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(block.allocator);
    try block.serialize(&out);
    return ownedString(instance.ctx.allocator, out.items);
}

/// cssText setter: "If the readonly flag is set, then throw a
/// NoModificationAllowedError exception." Then the declarations are
/// replaced by the parse of the value, and the style attribute updated.
pub fn set_cssText(instance: *runtime.Instance, value: typedefs.CSSOMString) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (internal.ruleOf()) |rule| if (rule.kind() == .font_face) {
        var context = try parseOptions(instance, internal, value.asSlice());
        defer context.deinit();
        try rule.data.font_face.setCssText(context.options(), value.asSlice());
        try changed(internal);
        return;
    };
    if (internal.ruleOf()) |rule| if (rule.kind() == .page) {
        var context = try parseOptions(instance, internal, value.asSlice());
        defer context.deinit();
        try rule.data.page.descriptors.setCssText(context.options(), value.asSlice());
        try changed(internal);
        return;
    };
    if (internal.kind == .computed) return error.NoModificationAllowedError;
    const block = (try writableBlock(internal)) orelse return;
    var context = try parseOptions(instance, internal, value.asSlice());
    defer context.deinit();
    try block.setCssText(context.options(), value.asSlice());
    try changed(internal);
}

/// length: the number of declarations - for a computed declaration, every
/// supported longhand (CSSOM 7.2 step 5), then every custom property with a
/// value (css/cssom/cssstyledeclaration-custom-properties.html: after all
/// the non-custom properties; integrator Q3).
pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    const internal = getInternal(instance) orelse return 0;
    if (internal.kind == .computed) {
        const style_hold = (try heldStyleOf(internal)) orelse return 0;
        defer style_hold.release();
        const names = try customNamesOf(instance, internal, style_hold.style);
        return @intCast(properties.Longhand.count + names.len);
    }
    const block = (try writableBlock(internal)) orelse return 0;
    return @intCast(block.length());
}

/// parentRule: "the CSS rule the CSS declaration block is associated
/// with" - a rule's block's rule; null for an inline or computed block.
pub fn get_parentRule(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const internal = getInternal(instance) orelse return null;
    const rule = internal.ruleOf() orelse return null;
    return try dom.style.objects.ruleObject(rule, instance.ctx);
}

// ============================================================================
// Operations
// ============================================================================

/// item(index): "If index is greater than or equal to the number of
/// declarations, return the empty string. Return the property name of the
/// declaration at position index."
pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!typedefs.CSSOMString {
    const internal = getInternal(instance) orelse return runtime.DOMString.initEmpty();
    if (internal.kind == .computed) {
        const style_hold = (try heldStyleOf(internal)) orelse return runtime.DOMString.initEmpty();
        defer style_hold.release();
        if (index < properties.Longhand.count) return runtime.DOMString.initInterned(properties.lexicographic[index].name());
        // The custom properties follow, in code-point order.
        const names = try customNamesOf(instance, internal, style_hold.style);
        const at = index - properties.Longhand.count;
        if (at >= names.len) return runtime.DOMString.initEmpty();
        return ownedString(instance.ctx.allocator, names[at]);
    }
    const block = (try writableBlock(internal)) orelse return runtime.DOMString.initEmpty();
    const name = block.item(index) orelse return runtime.DOMString.initEmpty();
    return ownedString(instance.ctx.allocator, name);
}

/// getPropertyValue(property).
pub fn call_getPropertyValue(instance: *runtime.Instance, property: typedefs.CSSOMString) anyerror!typedefs.CSSOMString {
    const internal = getInternal(instance) orelse return runtime.DOMString.initEmpty();
    if (internal.ruleOf()) |rule| if (rule.kind() == .font_face)
        return ownedString(instance.ctx.allocator, dom.style.engine.resource_loading.font_loading.descriptorValue(rule.block().?, property.asSlice()));
    if (internal.kind == .computed) {
        // The resolved value is written into a buffer on the stack (a longer
        // one moves to the heap): a list grown on the heap was an allocation
        // and a free, or two, on every getComputedStyle read (GitHub #598).
        var stack: [computed_value_stack_bytes]u8 = undefined;
        var first: std.heap.BufferFirstAllocator = .init(&stack, instance.ctx.allocator);
        const value_allocator = first.allocator();
        var value: std.ArrayList(u8) = .empty;
        defer value.deinit(value_allocator);
        try computedValue(instance, internal, value_allocator, property.asSlice(), &value);
        return ownedString(instance.ctx.allocator, value.items);
    }
    // The block writes `out` with its own allocator.
    var out: std.ArrayList(u8) = .empty;
    if (internal.ruleOf()) |rule| if (rule.kind() == .page) {
        const descriptors = &rule.data.page.descriptors;
        defer out.deinit(descriptors.block.allocator);
        try descriptors.getPropertyValue(property.asSlice(), &out);
        return ownedString(instance.ctx.allocator, out.items);
    };
    const block = (try writableBlock(internal)) orelse return runtime.DOMString.initEmpty();
    defer out.deinit(block.allocator);
    try block.getPropertyValue(property.asSlice(), &out);
    return ownedString(instance.ctx.allocator, out.items);
}

/// The stack a computed declaration's getPropertyValue writes a resolved
/// value into before it needs the heap: every longhand's value but a long
/// list (a grid template, a transform list, a font family list) fits.
const computed_value_stack_bytes = 256;

/// A computed declaration's getPropertyValue: a longhand's resolved value;
/// a shorthand's serialization from its longhands' (6.6.1 step 2; every
/// longhand of a supported shorthand is supported, so it always serializes
/// unless the shorthand cannot represent them). `out` grows through
/// `out_allocator`, which the serializers' temporaries also take (each freed
/// before they return); the resolved values a shorthand keeps until it is
/// serialized are its realm's allocator's.
fn computedValue(instance: *runtime.Instance, internal: *InternalState, out_allocator: std.mem.Allocator, name: []const u8, out: *std.ArrayList(u8)) !void {
    const style_hold = (try heldStyleOf(internal)) orelse return;
    defer style_hold.release();
    const style = style_hold.style;
    // CSS Variables 1 §2: a custom property's computed value, case-
    // sensitively; "" for the guaranteed-invalid value; §4.1 writes an empty
    // value as one space.
    if (std.mem.startsWith(u8, name, "--")) {
        if (style.customValue(name)) |value| try css.custom_properties.appendValue(value.bytes, out, out_allocator);
        return;
    }
    const property = properties.lookup(name) orelse return;
    switch (property) {
        .longhand => |l| try style.serializeResolved(l, out, out_allocator),
        .shorthand => |s| {
            if (s == .all) return;
            if (try style.serializeResolvedShorthand(s, out, out_allocator)) return;
            var resolved: [properties.max_non_all_assignments]css.style_values.Value = undefined;
            var assigned: [properties.max_non_all_assignments]properties.Assigned = undefined;
            var initialized: usize = 0;
            defer for (resolved[0..initialized]) |value| value.release();
            for (s.longhands(), 0..) |l, i| {
                const value = style.get(l);
                // Blink's TextDecoration::CSSValueFromComputedStyleInternal
                // (shorthands_custom.cc, IsCurrentColor) omits symbolic
                // currentcolor from this shorthand, unlike an explicit color.
                if (value == .color and !(s == .text_decoration and l == .text_decoration_color and value.color == .current)) {
                    resolved[i] = .{ .color = try style.resolvedColor(l, instance.ctx.allocator) };
                } else if (value == .gap_list) {
                    // Gaps 1 §4: a gap decoration list's colors, as the
                    // single-value arm above resolves one.
                    resolved[i] = try style.resolvedGapList(l, instance.ctx.allocator);
                } else if (value == .image or value == .layers or value == .content) {
                    resolved[i] = try style.resolvedImageValue(l, instance.ctx.allocator);
                } else if (style.undrawnBorderWidth(l)) {
                    // Backgrounds 3 §3.3: an undrawn side's resolved width.
                    resolved[i] = css.style_values.Value.px(0);
                } else if (style.relativeAutoInset(l)) |inset| {
                    // CSSOM §9: shorthand and longhand use the same resolved inset.
                    resolved[i] = css.style_values.Value.px(inset);
                } else {
                    value.retain();
                    resolved[i] = value;
                }
                initialized += 1;
                assigned[i] = .{ .value = resolved[i] };
            }
            const start = out.items.len;
            if (!try properties.serializeShorthand(s, assigned[0..s.longhands().len], .computed, out, out_allocator)) out.shrinkRetainingCapacity(start);
        },
    }
}

/// getPropertyPriority(property): "important" or "".
pub fn call_getPropertyPriority(instance: *runtime.Instance, property: typedefs.CSSOMString) anyerror!typedefs.CSSOMString {
    const internal = getInternal(instance) orelse return runtime.DOMString.initEmpty();
    if (internal.ruleOf()) |rule| if (rule.kind() == .font_face) return runtime.DOMString.initEmpty();
    if (internal.ruleOf()) |rule| if (rule.kind() == .page)
        return if (rule.data.page.descriptors.getPropertyPriority(property.asSlice())) runtime.DOMString.initInterned("important") else runtime.DOMString.initEmpty();
    if (internal.kind == .computed) return runtime.DOMString.initEmpty();
    const block = (try writableBlock(internal)) orelse return runtime.DOMString.initEmpty();
    return if (block.getPropertyPriority(property.asSlice())) runtime.DOMString.initInterned("important") else runtime.DOMString.initEmpty();
}

/// setProperty(property, value, priority): "1. If the readonly flag is set,
/// then throw a NoModificationAllowedError exception." Then 6.6.1's steps;
/// "If updated is true, update style attribute for the CSS declaration
/// block."
pub fn call_setProperty(instance: *runtime.Instance, property: typedefs.CSSOMString, value: typedefs.CSSOMString, priority: webidl.Opt(typedefs.CSSOMString)) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (internal.ruleOf()) |rule| if (rule.kind() == .font_face) {
        const priority_text = if (priority.wasPassed()) priority.getValue().asSlice() else "";
        var context = try parseOptions(instance, internal, value.asSlice());
        defer context.deinit();
        if (try rule.data.font_face.setProperty(context.options(), property.asSlice(), value.asSlice(), priority_text)) try changed(internal);
        return;
    };
    if (internal.ruleOf()) |rule| if (rule.kind() == .page) {
        var context = try parseOptions(instance, internal, value.asSlice());
        defer context.deinit();
        const prio: []const u8 = if (priority.wasPassed()) priority.getValue().asSlice() else "";
        if (try rule.data.page.descriptors.setProperty(context.options(), property.asSlice(), value.asSlice(), prio)) try changed(internal);
        return;
    };
    if (internal.kind == .computed) return error.NoModificationAllowedError;
    const prio: []const u8 = if (priority.wasPassed()) priority.getValue().asSlice() else "";
    if (internal.inlineOwner()) |owner| return dom.style.inline_style.setProperty(owner, property.asSlice(), value.asSlice(), prio);
    const block = (try writableBlock(internal)) orelse return;
    var context = try parseOptions(instance, internal, value.asSlice());
    defer context.deinit();
    if (try block.setProperty(context.options(), property.asSlice(), value.asSlice(), prio)) try changed(internal);
}

/// removeProperty(property): the readonly check, then 6.6.1's steps; the
/// old value returned.
pub fn call_removeProperty(instance: *runtime.Instance, property: typedefs.CSSOMString) anyerror!typedefs.CSSOMString {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (internal.ruleOf()) |rule| if (rule.kind() == .font_face) {
        const previous = try instance.ctx.allocator.dupe(u8, dom.style.engine.resource_loading.font_loading.descriptorValue(rule.block().?, property.asSlice()));
        defer instance.ctx.allocator.free(previous);
        if (try rule.data.font_face.setProperty(.{ .allocator = instance.ctx.allocator }, property.asSlice(), "", "")) try changed(internal);
        return ownedString(instance.ctx.allocator, previous);
    };
    if (internal.ruleOf()) |rule| if (rule.kind() == .page) {
        const descriptors = &rule.data.page.descriptors;
        var old: std.ArrayList(u8) = .empty;
        defer old.deinit(descriptors.block.allocator);
        if (try descriptors.removeProperty(property.asSlice(), &old)) try changed(internal);
        return ownedString(instance.ctx.allocator, old.items);
    };
    if (internal.kind == .computed) return error.NoModificationAllowedError;
    if (internal.inlineOwner()) |owner| {
        const previous = try dom.style.inline_style.removeProperty(owner, property.asSlice(), instance.ctx.allocator);
        return if (previous.len == 0) runtime.DOMString.initEmpty() else runtime.DOMString.initOwned(previous);
    }
    const block = (try writableBlock(internal)) orelse return runtime.DOMString.initEmpty();
    var old: std.ArrayList(u8) = .empty;
    defer old.deinit(block.allocator);
    if (try block.removeProperty(property.asSlice(), &old)) try changed(internal);
    return ownedString(instance.ctx.allocator, old.items);
}

// ============================================================================
// The camel-cased and dashed attributes (CSSOM 6.6.1 "CSS property to IDL
// attribute"), through the binding's named handlers
// ============================================================================

/// The CSS property an attribute name `name` stands for: the dashed name
/// itself, or the camel-cased one converted back ("IDL attribute to CSS
/// property": a hyphen before each uppercase letter, which is lowercased),
/// with `cssFloat` for `float`. Null when it is neither.
fn propertyNameOf(name: []const u8, buffer: []u8) ?[]const u8 {
    if (std.mem.eql(u8, name, "cssFloat")) return "float";
    if (properties.lookup(name) != null and !hasUpper(name)) return name;
    var n: usize = 0;
    // CSSOM 6.6.2, IDL attribute to CSS property step 2: the
    // webkit-cased attribute sets the dash-prefix flag.
    if (std.mem.startsWith(u8, name, "webkit") and name.len > 6 and std.ascii.isUpper(name[6])) {
        if (buffer.len == 0) return null;
        buffer[0] = '-';
        n = 1;
    }
    for (name) |c| {
        if (n + 2 > buffer.len) return null;
        if (c >= 'A' and c <= 'Z') {
            buffer[n] = '-';
            buffer[n + 1] = c + 32;
            n += 2;
        } else {
            buffer[n] = c;
            n += 1;
        }
    }
    return buffer[0..n];
}

fn hasUpper(name: []const u8) bool {
    for (name) |c| if (c >= 'A' and c <= 'Z') return true;
    return false;
}

/// The named getter: a supported property's value ("" when it has none);
/// for an unsupported name, the value a parsed declaration of it kept for
/// read-back, if any - otherwise not handled (the ordinary property
/// lookup answers: undefined, or the prototype's member).
pub fn call_namedItem(instance: *runtime.Instance, name: runtime.DOMString) anyerror!?runtime.DOMString {
    const internal = getInternal(instance) orelse return null;
    var buffer: [256]u8 = undefined;
    const property = propertyNameOf(name.asSlice(), &buffer) orelse return null;
    const supported = properties.lookup(property) != null;
    if (!supported) {
        if (internal.kind == .computed) return null;
        const block = (try writableBlock(internal)) orelse return null;
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(block.allocator);
        try block.getPropertyValue(property, &out);
        if (out.items.len == 0) return null;
        return try ownedString(instance.ctx.allocator, out.items);
    }
    return try call_getPropertyValue(instance, runtime.DOMString.initInterned(property));
}

/// The named setter: setProperty(property, value) for a supported property
/// (an empty value removes it).
pub fn call_setNamedItem(instance: *runtime.Instance, name: runtime.DOMString, value: runtime.DOMString) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    var buffer: [256]u8 = undefined;
    const property = propertyNameOf(name.asSlice(), &buffer) orelse return;
    if (properties.lookup(property) == null) return;
    if (internal.kind == .computed) return error.NoModificationAllowedError;
    // CSSOM 6.6.1: a named CSS setter invokes setProperty. Use its generated
    // interface so HTML CEReactions steps 1-6 finish before this setter returns.
    return interfaces.CSSStyleDeclaration.call_setProperty(instance, runtime.DOMString.initInterned(property), value, webidl.Opt(typedefs.CSSOMString).notPassed());
}

/// The names the binding's named handlers answer for: every supported CSS
/// property (dashed - the binding matches a camel-cased key through its
/// dashed form), `cssFloat`, and the property of any declaration kept for
/// read-back. A name not here falls through to the ordinary property
/// lookup: `cssText`, `length`, an expando.
pub fn getSupportedPropertyNames(instance: *runtime.Instance, allocator: std.mem.Allocator) ![]runtime.DOMString {
    var names: std.ArrayList(runtime.DOMString) = .empty;
    errdefer names.deinit(allocator);
    for (properties.lexicographic) |l| try names.append(allocator, runtime.DOMString.initInterned(l.name()));
    inline for (@typeInfo(properties.Shorthand).@"enum".field_values) |field_value| {
        try appendPropertyNames(&names, allocator, comptime @as(properties.Shorthand, @fromBackingInt(@intCast(field_value))).name());
    }
    inline for (properties.legacy_alias_names) |name| try appendPropertyNames(&names, allocator, name);
    try names.append(allocator, runtime.DOMString.initInterned("cssFloat"));
    const internal = getInternal(instance) orelse return names.toOwnedSlice(allocator);
    if (internal.kind != .computed) {
        if (writableBlock(internal) catch null) |block| {
            for (block.entries.items) |*entry| if (entry.* == .unparsed) {
                try names.append(allocator, runtime.DOMString.initOwned(try allocator.dupe(u8, entry.name())));
            };
        }
    }
    return names.toOwnedSlice(allocator);
}

fn appendPropertyNames(names: *std.ArrayList(runtime.DOMString), allocator: std.mem.Allocator, comptime name: []const u8) !void {
    try names.append(allocator, runtime.DOMString.initInterned(name));
    // CSSOM 6.6.2: prefixed supported properties expose both WebkitFoo
    // and webkitFoo. Build the constant names once, not on each lookup.
    if (comptime std.mem.startsWith(u8, name, "-webkit-")) {
        try names.append(allocator, runtime.DOMString.initInterned(comptime prefixedAttribute(name, false)));
        try names.append(allocator, runtime.DOMString.initInterned(comptime prefixedAttribute(name, true)));
    }
}

fn prefixedAttribute(comptime property: []const u8, comptime lowercase_first: bool) []const u8 {
    var buffer: [property.len]u8 = undefined;
    var length: usize = 0;
    var upper = false;
    for (property[@intFromBool(lowercase_first)..]) |c| {
        if (c == '-') {
            upper = true;
        } else {
            buffer[length] = if (upper) std.ascii.toUpper(c) else c;
            length += 1;
            upper = false;
        }
    }
    const result = buffer;
    return result[0..length];
}

comptime {
    _ = log;
}
