//! An element's inline style as CSSOM 6.7 and HTML 3.2.6.5 define it: the
//! declaration block of the element's style attribute, which
//! `element.style` reads and writes.
//!
//! - Attribute to block: the attribute change steps (Element's, after their
//!   Content Security Policy check) mark the block to be parsed again; it is
//!   parsed when next read. A value CSP blocked leaves the block empty.
//! - Block to attribute: CSSOM "update style attribute for" - the block
//!   serialized, set as the attribute with the block's updating flag set, so
//!   that the attribute change steps do not parse it back (and the
//!   mutation records and custom element reactions are DOM's, as in the
//!   browsers). The text is made when it is read: at once when a step of the
//!   change is given it - a mutation observer's record, a custom element's
//!   reaction, a debugger's event - and otherwise by the attribute's first
//!   reader, if it ever has one (`Edit`; GitHub #766).
//!
//! Spec: https://drafts.csswg.org/cssom-1/#dom-elementcssinlinestyle-style
//! Spec: https://drafts.csswg.org/cssom-1/#update-style-attribute-for
//! Spec: https://html.spec.whatwg.org/multipage/dom.html#the-style-attribute

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const css = @import("css");
const element_data = @import("../element_data.zig");
const element_attributes = @import("../element_attributes.zig");
const document_internals = @import("../document_internals.zig");
const instance_bridge = @import("../instance_bridge.zig");
const element_style = @import("element_style.zig");
const engine = @import("engine.zig");

const DeclarationBlock = css.declarations.DeclarationBlock;

pub fn quirksOf(element: *runtime.Instance) bool {
    const node = instance_bridge.getNodeBase(element) orelse return false;
    const document = node.getNodeDocument() orelse return false;
    return document_internals.getMode(document.registeredInstance() orelse return false) == .quirks;
}

/// The element's inline declaration block, parsed now if its attribute
/// changed; null for an instance with no style state.
pub fn blockOf(element: *runtime.Instance) Allocator.Error!?*DeclarationBlock {
    return blockIn(element, element_style.of(element) orelse return null);
}

/// `blockOf` for a reader: null as well for an element that has no style state
/// and no style attribute to make one for. A script that asks
/// `el.style.display` of each element of a page leaves nothing behind.
pub fn declaredOf(element: *runtime.Instance) Allocator.Error!?*DeclarationBlock {
    const state = element_style.existingOf(element) orelse {
        if (!element_style.hasStyleAttribute(element)) return null;
        return blockOf(element);
    };
    return blockIn(element, state);
}

/// `blockOf` the element whose style state `state` is.
inline fn blockIn(element: *runtime.Instance, state: *element_style.ElementStyle) Allocator.Error!?*DeclarationBlock {
    switch (state.inline_state) {
        .parsed => {},
        .blocked => {},
        .unparsed => {
            const data = element_data.of(element) orelse return null;
            if (data.indexOfLocal("style")) |index| {
                const value = data.valueAt(index).?;
                if (!try engine.reparsePlain(element, state, value)) try engine.reparseInline(element, state, value, quirksOf(element));
            } else {
                // No attribute, as every element that script makes begins.
                state.inline_state = .parsed;
                if (state.inline_block) |*block| block.clear();
            }
        },
    }
    if (state.inline_block == null) state.inline_block = DeclarationBlock.init(state.allocator);
    return &state.inline_block.?;
}

/// Owned synchronous context for the element's inline block. The caller
/// invokes options() only after this value is in a stable local variable.
pub fn parseOptions(element: *runtime.Instance, text: []const u8) Allocator.Error!engine.resource_loading.ParseContext {
    const state = element_style.of(element);
    return engine.resource_loading.inlineParseContext(element, if (state) |s| s.allocator else element.ctx.allocator, quirksOf(element), text);
}

/// One change of `element`'s inline block by CSSOM, or by native code that
/// writes an inline style, and "update style attribute for" it after:
///
///     var edit = (try Edit.begin(element)) orelse return;
///     if (try edit.block.setProperty(..)) try edit.end();
///
/// Every change of the block is between the two, however many there are: the
/// attribute's steps are given the value it had, which is the block's text as
/// it was at `begin`.
pub const Edit = struct {
    element: *runtime.Instance,
    block: *DeclarationBlock,
    /// The element, when the attribute's new value may wait for its first
    /// reader (dom.element_attributes.styleWrite). Asked once, before the
    /// change: no script runs until `end`.
    waits: ?element_attributes.StyleWrite,

    /// Null for an instance with no style state.
    pub fn begin(element: *runtime.Instance) Allocator.Error!?Edit {
        const waits = element_attributes.styleWrite(element);
        const state = (if (waits) |write| write.style.* else null) orelse element_style.ofWritten(element) orelse return null;
        const block = try blockIn(element, state) orelse return null;
        // The value that a change left for its first reader: this one's steps
        // are.
        if (waits == null) if (element_data.of(element)) |data| if (data.indexOfLocal("style")) |index| {
            _ = data.entryAt(index);
        };
        return .{ .element = element, .block = block, .waits = waits };
    }

    /// `parseOptions` for a value of its block.
    fn parseContext(self: *const Edit, text: []const u8) Allocator.Error!engine.resource_loading.ParseContext {
        return engine.resource_loading.inlineParseContext(self.element, self.block.allocator, quirksOf(self.element), text);
    }

    /// The block changed: CSSOM "update style attribute for".
    pub fn end(self: *const Edit) (Allocator.Error || element_attributes.Error)!void {
        return self.endOf(false);
    }

    /// `end` of a change that wrote one plain value (css.plain_values), if it
    /// is `plain`.
    fn endOf(self: *const Edit, plain: bool) (Allocator.Error || element_attributes.Error)!void {
        if (self.waits) |*write| return element_attributes.styleSet(write, plain);
        return updateStyleAttribute(self.element);
    }
};

/// What `element`'s inline block serializes to, as a value record of `scope`,
/// its Browser: the style attribute's value for its first reader
/// (dom.element_data `ElementData.writeOut`). One reference, the caller's.
pub fn serializedValue(element: *runtime.Instance, scope: *runtime.BrowserScope) Allocator.Error!element_data.ValueId {
    const state = element_style.existingOf(element) orelse return .empty;
    const block = if (state.inline_block) |*b| b else return .empty;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(block.allocator);
    try block.serialize(&text);
    if (builtin.mode == .debug) engine.checkInlineText(element, block, text.items);
    return @import("../attribute_values.zig").intern(scope, text.items);
}

/// CSSOM "update style attribute for": the block, serialized, becomes the
/// style attribute's value, with the updating flag set while it is set.
fn updateStyleAttribute(element: *runtime.Instance) (Allocator.Error || element_attributes.Error)!void {
    const state = element_style.of(element) orelse return;
    const block = if (state.inline_block) |*b| b else return;
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(state.allocator);
    try block.serialize(&text);
    // "Set declaration block's updating flag. Set an attribute value for
    // owner node using "style" and the result of serializing declaration
    // block. Unset declaration block's updating flag."
    state.updating = true;
    defer state.updating = false;
    try element_attributes.set(element, "style", text.items, .{});
    // A CSP-blocked value's block is the CSSOM's again once CSSOM wrote it.
    if (state.inline_state == .blocked) state.inline_state = .parsed;
}

/// Set property `name` to `value` in the element's inline block (CSSOM
/// 6.6.1 setProperty, from its step 2; `priority` is "" or "important"),
/// and, when that changed it, "update style attribute for" it. What
/// `element.style.setProperty` does, and what native code that writes an
/// inline style calls: the CSSOM object is script's, never made for a
/// native write (GitHub #764; Blink's Element::SetInlineStyleProperty).
pub fn setProperty(element: *runtime.Instance, name: []const u8, value: []const u8, priority: []const u8) (Allocator.Error || element_attributes.Error)!void {
    const custom = std.mem.startsWith(u8, name, "--");
    if (priority.len == 0 and !custom) if (css.properties.lookup(name)) |property| return setSupportedProperty(element, property, value);
    const edit = try Edit.begin(element) orelse return;
    if (priority.len == 0 and custom) if (css.tokenizer.onlyToken(value)) |only| {
        if (try edit.block.setPlainCustom(name, value, only)) try edit.endOf(true);
        return;
    };
    if (try editProperty(&edit, name, value, priority)) try edit.end();
}

/// `setProperty` in `edit`, one of its changes: true when the block changed,
/// and the caller, after its last, owes the edit's `end`.
pub fn editProperty(edit: *const Edit, name: []const u8, value: []const u8, priority: []const u8) Allocator.Error!bool {
    var context = try edit.parseContext(value);
    defer context.deinit();
    return edit.block.setProperty(context.options(), name, value, priority);
}

/// `setProperty` of a supported CSS property its caller knows, with no
/// priority: what a CSS property attribute's setter does (CSSOM 6.6.2).
pub fn setSupportedProperty(element: *runtime.Instance, property: css.properties.Property, value: []const u8) (Allocator.Error || element_attributes.Error)!void {
    const edit = try Edit.begin(element) orelse return;
    switch (property) {
        .longhand => |l| if (try edit.block.setPlainText(l, value)) |changed| {
            if (changed) try edit.endOf(true);
            return;
        },
        .shorthand => |s| if (try css.plain_values.readSet(edit.block.allocator, s, value)) |set| {
            defer set.release();
            if (try edit.block.setPlainSet(s, &set, false)) try edit.endOf(true);
            return;
        },
    }
    // setProperty step 3: "If value is the empty string, invoke
    // removeProperty() with property as argument and return."
    const changed = if (value.len == 0) edit.block.removeSupportedProperty(property) else changed: {
        var context = try edit.parseContext(value);
        defer context.deinit();
        if (context.look) |*look| look.left_to_grammar = true;
        break :changed try edit.block.setSupportedProperty(context.options(), property, value, false);
    };
    if (changed) try edit.end();
}

/// The block of the element whose style state is at `slot`, for a write that is no script's to see until it is done (`writePlain`): as
/// it stands, or parsed and made now. Null for an instance with no style state.
pub inline fn blockToWrite(element: *runtime.Instance, slot: *?*element_style.ElementStyle) Allocator.Error!?*DeclarationBlock {
    if (slot.*) |state| if (state.inline_state == .parsed) if (state.inline_block) |*block| return block;
    return firstBlock(element);
}

noinline fn firstBlock(element: *runtime.Instance) Allocator.Error!?*DeclarationBlock {
    const state = element_style.ofWritten(element) orelse return null;
    // An element that script made and gives its first style: nothing is there to parse, and the block is as it was made.
    if (state.inline_state == .unparsed and !element_style.hasStyleAttribute(element)) if (state.inline_block) |*block| if (block.entries.items.len == 0) {
        state.inline_state = .parsed;
        return block;
    };
    return blockIn(element, state);
}

/// `property` set to `given` in `block`, an element's own, when that is read at one look (css.plain_values) or takes the property out: whether
/// it changed the block. Null, and nothing is done, for a text that the grammar is to read. What a script's `element.style.left = '10px'` does
/// to the declarations (CSSOM 6.6.2: setProperty() of the property with the value, and no priority).
pub inline fn writePlain(block: *DeclarationBlock, property: css.properties.Property, given: *const element_attributes.StyleGiven) Allocator.Error!?bool {
    switch (given.*) {
        .text => |text| {
            // setProperty step 3: "If value is the empty string, invoke removeProperty() with property as argument and return."
            if (text.len == 0) return block.removeSupportedProperty(property);
            return switch (property) {
                .longhand => |l| block.setPlainText(l, text),
                .shorthand => |s| writePlainSet(block, s, text),
            };
        },
        .number => |number| {
            if (property != .longhand) return null;
            const value = css.plain_values.ofNumber(property.longhand, number) orelse return null;
            checkNumber(property.longhand, number, value);
            return try block.setPlain(property.longhand, value);
        },
    }
}

noinline fn writePlainSet(block: *DeclarationBlock, s: css.properties.Shorthand, text: []const u8) Allocator.Error!?bool {
    const set = try css.plain_values.readSet(block.allocator, s, text) orelse return null;
    defer set.release();
    return try block.setPlainSet(s, &set, false);
}

/// Debug: `value` is what the text of `number` gives `l`.
inline fn checkNumber(l: css.properties.Longhand, number: f64, value: css.style_values.Value) void {
    if (builtin.mode != .debug) return;
    var room: [32]u8 = undefined;
    css.properties.checkPlain(l, @import("infra").number.numberToString(&room, number), value);
}

/// `setSupportedProperty` with the text of the script Number `number`, when that
/// needs none (css.plain_values.ofNumber). False, and nothing is done, where the
/// text has to say.
pub fn setSupportedNumber(element: *runtime.Instance, property: css.properties.Property, number: f64) (Allocator.Error || element_attributes.Error)!bool {
    if (property != .longhand) return false;
    const value = css.plain_values.ofNumber(property.longhand, number) orelse return false;
    checkNumber(property.longhand, number, value);
    const edit = try Edit.begin(element) orelse return true;
    if (try edit.block.setPlain(property.longhand, value)) try edit.endOf(true);
    return true;
}

/// The declarations replaced by the parse of `text` (CSSOM 6.6.1's cssText
/// setter, after its readonly check).
pub fn setCssText(element: *runtime.Instance, text: []const u8) (Allocator.Error || element_attributes.Error)!void {
    const edit = try Edit.begin(element) orelse return;
    // A text whose every value is read at one look names no resource.
    if (try edit.block.setPlainCssText(text)) return edit.endOf(true);
    var context = try edit.parseContext(text);
    defer context.deinit();
    try edit.block.setCssText(context.options(), text);
    try edit.end();
}

/// Remove property `name` from the element's inline block (CSSOM 6.6.1
/// removeProperty, from its step 2) and, when that changed it, "update style
/// attribute for" it. The old value, owned by `allocator`; "" (nothing
/// allocated) when the block had none.
pub fn removeProperty(element: *runtime.Instance, name: []const u8, allocator: Allocator) (Allocator.Error || element_attributes.Error)![]u8 {
    const edit = try Edit.begin(element) orelse return &.{};
    var old: std.ArrayList(u8) = .empty;
    defer old.deinit(edit.block.allocator);
    if (try edit.block.removeProperty(name, &old)) try edit.end();
    if (old.items.len == 0) return &.{};
    return allocator.dupe(u8, old.items);
}

/// Whether `element`'s style attribute is being set by its own declaration
/// block now (CSSOM "update style attribute for", the block's updating
/// flag): CDP's DOM agents then see an inline style change, not an
/// attribute change (dom.inspector_probes.attributeChanged).
pub fn updatingStyleAttribute(element: *runtime.Instance) bool {
    const state = element_style.existingOf(element) orelse return false;
    return state.updating;
}

/// Whether the inline block of `element` declares `name` with `!important`.
pub fn isInlineImportant(element: *runtime.Instance, name: []const u8) bool {
    const block = (declaredOf(element) catch return false) orelse return false;
    return block.getPropertyPriority(name);
}

/// The serialized value of property `name` in the element's inline block,
/// or null when it has none. Owned by `allocator`.
pub fn inlineValue(element: *runtime.Instance, name: []const u8, allocator: Allocator) Allocator.Error!?[]u8 {
    const block = (try declaredOf(element)) orelse return null;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    var scratch: std.ArrayList(u8) = .empty;
    defer scratch.deinit(block.allocator);
    try block.getPropertyValue(name, &scratch);
    if (scratch.items.len == 0) return null;
    try out.appendSlice(allocator, scratch.items);
    return try out.toOwnedSlice(allocator);
}
