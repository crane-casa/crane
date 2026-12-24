//! Implementation for CSSStyleProperties interface (CSSOM 6.6.2)
//!
//! What getComputedStyle() and element.style return: a CSSStyleDeclaration
//! with the CSS property attributes. Its declaration block and every member
//! are CSSStyleDeclaration's (the construction chain makes its state, and
//! the inherited members run its impl); this level adds `cssFloat` and the
//! camel-cased, webkit-cased and dashed attributes, which the binding
//! defines as accessors on the prototype (`css_property_attributes`), the
//! dashed ones on CSSStyleDeclaration's, where V8 keeps both prototypes fast
//! (GitHub #872; docs/deviations.md): no named property of the object
//! itself, as in Firefox and Safari
//! (css/cssom/cssstyledeclaration-properties.html: Firefox 160 1/1, Safari
//! 27.2 1/1, Chrome 157 0/1 - Blink's named interceptor - at wpt.fyi runs
//! 4877168468033536, 6479119966273536, 4786307730243584).
//!
//! Spec: https://drafts.csswg.org/cssom-1/#the-cssstyleproperties-interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const webidl = @import("webidl");
const CSSStyleProperties = interfaces.CSSStyleProperties;
const dom = @import("dom");
const css_attributes = dom.style.css_attributes;
const inline_style = dom.style.inline_style;
const member_values = dom.style.member_values;

pub const State = CSSStyleProperties.State;

pub const ImplError = error{
    NotImplemented,
};

/// Nothing of its own: the state is CSSStyleDeclaration's.
pub const InternalState = struct {};

/// cssFloat getter: "return the result of invoking getPropertyValue() with
/// float as argument."
pub fn get_cssFloat(instance: *runtime.Instance) anyerror!typedefs.CSSOMString {
    return interfaces.CSSStyleDeclaration.call_getPropertyValue(instance, runtime.DOMString.initInterned("float"));
}

/// cssFloat setter: "invoke setProperty() with float as first argument, the
/// given value as second argument, and the empty string as third argument.
/// Any exceptions thrown must be re-thrown."
pub fn set_cssFloat(instance: *runtime.Instance, value: typedefs.CSSOMString) anyerror!void {
    return interfaces.CSSStyleDeclaration.call_setProperty(instance, runtime.DOMString.initInterned("float"), value, webidl.Opt(typedefs.CSSOMString).notPassed());
}

/// CSSOM 6.6.2: the CSS property attributes - each supported CSS
/// property's camel-cased, webkit-cased and dashed attribute - by name, in
/// the order the binding defines them on the prototype (one accessor each;
/// its index reaches the entry). dom.style.css_attributes holds the table.
pub const css_property_attributes: [css_attributes.attributes.len][:0]const u8 = blk: {
    @setEvalBranchQuota(100_000);
    var names: [css_attributes.attributes.len][:0]const u8 = undefined;
    for (css_attributes.attributes, 0..) |attribute, i| names[i] = attribute.name;
    break :blk names;
};

/// The camel-cased, webkit-cased or dashed attribute's getter: "return the
/// result of invoking getPropertyValue() with the argument being the result
/// of running the IDL attribute to CSS property algorithm" for it (the
/// dashed attribute's argument is the attribute itself).
pub fn getCssPropertyAttribute(instance: *runtime.Instance, index: usize) anyerror!runtime.DOMString {
    if (index >= css_attributes.attributes.len) return error.TypeError;
    return interfaces.CSSStyleDeclaration.call_getPropertyValue(instance, runtime.DOMString.initInterned(css_attributes.attributes[index].property));
}

/// The attribute's setter: "invoke setProperty() with the first argument
/// being the result of running the IDL attribute to CSS property algorithm"
/// for it, "as second argument the given value, and no third argument. Any
/// exceptions thrown must be re-thrown." Through the generated interface, so
/// [CEReactions] finishes before the setter returns.
pub fn setCssPropertyAttribute(instance: *runtime.Instance, index: usize, value: runtime.DOMString) anyerror!void {
    if (index >= css_attributes.attributes.len) return error.TypeError;
    return interfaces.CSSStyleDeclaration.call_setProperty(instance, runtime.DOMString.initInterned(css_attributes.attributes[index].property), value, webidl.Opt(typedefs.CSSOMString).notPassed());
}

// ============================================================================
// An element's computed declaration that has no instance (codegen's
// held_results.zig): these attributes of its element's. A read's property is
// known (dom.style.member_values), and a write is refused by CSSStyleDeclaration's
// own setProperty (its generated `held`)
// ============================================================================

const Held = interfaces.CSSStyleDeclaration.held;

pub fn held_get_cssFloat(element: *runtime.Instance) anyerror!typedefs.CSSOMString {
    return Held.call_getPropertyValue(element, runtime.DOMString.initInterned("float"));
}

pub fn held_set_cssFloat(element: *runtime.Instance, value: typedefs.CSSOMString) anyerror!void {
    return Held.call_setProperty(element, runtime.DOMString.initInterned("float"), value, webidl.Opt(typedefs.CSSOMString).notPassed());
}

pub fn held_getCssPropertyAttribute(element: *runtime.Instance, index: usize) anyerror!runtime.DOMString {
    if (index >= css_attributes.attributes.len) return error.TypeError;
    return member_values.computedValue(element, css_attributes.attributes[index].is);
}

pub fn held_setCssPropertyAttribute(element: *runtime.Instance, index: usize, value: runtime.DOMString) anyerror!void {
    if (index >= css_attributes.attributes.len) return error.TypeError;
    return Held.call_setProperty(element, runtime.DOMString.initInterned(css_attributes.attributes[index].property), value, webidl.Opt(typedefs.CSSOMString).notPassed());
}

// ============================================================================
// `element.style`, whose object has no instance either (codegen's
// held_results.zig, "Kept objects"): these attributes of its element's. Their
// property is known (dom.style.member_values, dom.style.inline_style); cssFloat's
// go through CSSStyleDeclaration's own (its generated `kept`, which has the
// [CEReactions] brackets)
// ============================================================================

const Kept = interfaces.CSSStyleDeclaration.kept;

pub fn kept_get_cssFloat(element: *runtime.Instance) anyerror!typedefs.CSSOMString {
    return Kept.call_getPropertyValue(element, runtime.DOMString.initInterned("float"));
}

pub fn kept_set_cssFloat(element: *runtime.Instance, value: typedefs.CSSOMString) anyerror!void {
    return Kept.call_setProperty(element, runtime.DOMString.initInterned("float"), value, webidl.Opt(typedefs.CSSOMString).notPassed());
}

pub fn kept_getCssPropertyAttribute(element: *runtime.Instance, index: usize) anyerror!runtime.DOMString {
    if (index >= css_attributes.attributes.len) return error.TypeError;
    return member_values.inlineValue(element, css_attributes.attributes[index].is);
}

/// "Invoke setProperty()" of the attribute's property, which is known: its
/// steps are native code's, with no name to look up (GitHub #766).
pub fn kept_setCssPropertyAttribute(element: *runtime.Instance, index: usize, value: runtime.DOMString) anyerror!void {
    if (index >= css_attributes.attributes.len) return error.TypeError;
    return inline_style.setSupportedProperty(element, css_attributes.attributes[index].is, value.asSlice());
}

/// `kept_setCssPropertyAttribute` where its steps are native code's from end to end and no reaction can follow, with no bracket open
/// for it: error.AskGeneric with nothing done for anything else (dom.element_attributes `setStyleDirectly`).
pub fn kept_writeCssPropertyDirectly(element: *runtime.Instance, index: usize, given: *const dom.element_attributes.StyleGiven) error{ AskGeneric, OutOfMemory }!void {
    if (index >= css_attributes.attributes.len) return error.AskGeneric;
    return dom.element_attributes.setStyleDirectly(element, css_attributes.attributes[index].is, given);
}

/// `kept_setCssPropertyAttribute` of a Number, whose text runs no script and
/// mostly need not be made: `opacity = 0.5` (GitHub #918). False, and nothing is
/// done, for one that it must be made of.
pub fn kept_setCssPropertyNumber(element: *runtime.Instance, index: usize, number: f64) anyerror!bool {
    if (index >= css_attributes.attributes.len) return error.TypeError;
    return inline_style.setSupportedNumber(element, css_attributes.attributes[index].is, number);
}
