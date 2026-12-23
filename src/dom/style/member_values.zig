//! What a CSS property attribute reads (CSSOM 6.6.2): "return the result of
//! invoking getPropertyValue()" with the property that the attribute stands for.
//! That is known where the attribute is defined, so no name is looked up at a
//! read, as none is at a write (inline_style.setSupportedProperty; GitHub #766,
//! #872): Blink's named getter keeps the property of each attribute name in a
//! map (css_style_declaration.cc CssPropertyInfo), Gecko's and WebKit's
//! generated getters have it as a constant (Servo_DeclarationBlock_
//! GetPropertyValueById, CSSStyleProperties::propertyValueForCamelCasedIDLAttribute).
//!
//! `inlineValue` is `element.style`'s and `computedValue` an element's computed
//! declaration's, whose objects have no instance
//! (webidl/codegen/held_results.zig). A declaration with one - a rule's, a
//! pseudo-element's - reads by name.
//!
//! Only a member that the binding calls may take these texts: each is BORROWED,
//! the program's own or its realm's buffer for one member's answer
//! (runtime.ContextData.memberText), but for the one that says it is owned.

const std = @import("std");
const builtin = @import("builtin");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const css = @import("css");
const engine = @import("engine.zig");
const inline_style = @import("inline_style.zig");
const used_values = @import("used_values.zig");
const invariant = @import("invariant");

const DeclarationBlock = css.declarations.DeclarationBlock;
const Property = css.properties.Property;

/// `getPropertyValue` of `property` in `element`'s inline declaration block.
pub fn inlineValue(element: *runtime.Instance, property: Property) Allocator.Error!runtime.DOMString {
    const block = (try inline_style.declaredOf(element)) orelse return .initEmpty();
    if (property == .longhand) {
        const declared = block.get(property.longhand) orelse return .initEmpty();
        if (css.properties.wordOf(property.longhand, declared.value)) |word| {
            if (builtin.mode == .debug) try checkWord(element, block, property, word);
            return .initInterned(word);
        }
    }
    const text = bufferFor(element, block) orelse {
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(block.allocator);
        try block.supportedValue(property, &out);
        if (out.items.len == 0) return .initEmpty();
        return .initOwned(try element.ctx.allocator.dupe(u8, out.items));
    };
    try block.supportedValue(property, text);
    return answer(text);
}

/// `getPropertyValue` of `property` in `element`'s computed declaration.
pub fn computedValue(element: *runtime.Instance, property: Property) engine.Error!runtime.DOMString {
    const realm = element.ctx;
    const text = realm.memberText();
    const held = (try engine.scriptStyle(element, null)) orelse return .initEmpty();
    defer held.release();
    if (css.used_values.mayAsk(property)) {
        try used_values.serialize(element, null, held.style, property, text, realm.allocator, realm.allocator);
    } else try held.style.serializeResolvedProperty(property, null, text, realm.allocator, realm.allocator);
    return answer(text);
}

/// The realm's buffer for a member's answer, when `block` writes texts with the
/// realm's own allocator, as the element's block does while the element is in
/// the realm it was made in.
pub fn bufferFor(element: *runtime.Instance, block: *const DeclarationBlock) ?*std.ArrayList(u8) {
    const allocator = element.ctx.allocator;
    if (block.allocator.ptr != allocator.ptr or block.allocator.vtable != allocator.vtable) return null;
    return element.ctx.memberText();
}

/// A member's answer in its realm's buffer.
pub fn answer(text: *const std.ArrayList(u8)) runtime.DOMString {
    return if (text.items.len == 0) .initEmpty() else .initInterned(text.items);
}

/// Debug builds: the word is what the declaration is serialized to. In the
/// buffer of a member that answers no word: a read allocates nothing there
/// either.
fn checkWord(element: *runtime.Instance, block: *const DeclarationBlock, property: Property, word: []const u8) Allocator.Error!void {
    var own: std.ArrayList(u8) = .empty;
    defer own.deinit(block.allocator);
    const text = bufferFor(element, block) orelse &own;
    try block.supportedValue(property, text);
    if (!std.mem.eql(u8, text.items, word)) invariant.fail(@src(), "a value's own word is not what it is serialized to");
}
