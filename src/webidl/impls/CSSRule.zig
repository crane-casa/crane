//! Implementation for CSSRule interface (CSSOM 6.4.2)
//!
//! A CSSRule object - always one of its subclasses - is a view of a CSS rule
//! (dom.style.Rule), which it holds (counted) from construction: a rule
//! removed from its list stays readable through its object, with no
//! parents. The rule links back to this object for identity; the
//! subclasses read it through dom.style's `css_rule_of`, which this
//! installs.
//!
//! The collector is told of a sheet's objects together, whichever of them it
//! reaches (dom.style.objects.traceSheet): no wrapper of one has an edge to
//! another's.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#the-cssrule-interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const dom = @import("dom");
const CSSRule = interfaces.CSSRule;

pub const State = CSSRule.State;

pub const ImplError = error{
    NotImplemented,
};

/// The CSS rule this object is a view of (its construction argument).
pub const construction_args = .{"css_rule"};

pub const InternalState = struct {
    /// Kept by value in this interface's own State (runtime.OwnState), where it stays: the sheet's list of its rules' objects goes through it.
    pub const embedded_in_state = true;

    /// The rule, held.
    view: dom.style.objects.View,

    /// The objects of its sheet, or of the removed rule that it is or is in (runtime.VTable.trace_held_nodes).
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *@import("engine").Tracer) void {
        const internal = Own.get(instance) orelse return;
        dom.style.objects.traceRule(internal.view.rule.?, tracer);
    }
};

const Own = runtime.OwnState(State, InternalState);

fn ruleOf(instance: *runtime.Instance) ?*dom.style.Rule {
    const internal = Own.get(instance) orelse return null;
    return internal.view.rule;
}

/// The hooks this type owns, installed once, at process start.
pub fn installHooks() void {
    dom.style.hooks.install(.{ .css_rule_of = &ruleOf });
}

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    // (On an error the instance is freed with nothing else run.)
    errdefer Own.remove(instance);
    try Own.createFor(StateType, instance).view.begin(instance, args.css_rule, .rule);
}

/// The object goes: it lets its rule go.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    internal.view.end();
    Own.remove(instance);
}

// Direct members (codegen direct_members.zig): what the rule says, and the object that is there of it, or made for the read.

/// `type`.
pub fn direct_type(state: *const State) u16 {
    const internal = Own.ofState(state) orelse return 0;
    return internal.view.rule.?.kind().typeConstant();
}

/// `parentRule`.
pub fn direct_parentRule(state: *const State) error{AskGeneric}!?*const runtime.Instance {
    const view = &(Own.ofState(state) orelse return error.AskGeneric).view;
    return dom.style.objects.ruleObject(view.rule.?.parent_rule orelse return null, view.instance.ctx) catch error.AskGeneric;
}

/// `parentStyleSheet`.
pub fn direct_parentStyleSheet(state: *const State) error{AskGeneric}!?*const runtime.Instance {
    const view = &(Own.ofState(state) orelse return error.AskGeneric).view;
    return dom.style.objects.sheetObject(view.rule.?.sheet() orelse return null, view.instance.ctx) catch error.AskGeneric;
}

/// Getter for cssText: "return a serialization of the CSS rule".
///
/// Spec: https://drafts.csswg.org/cssom-1/#dom-cssrule-csstext
pub fn get_cssText(instance: *runtime.Instance) anyerror!typedefs.CSSOMString {
    const rule = ruleOf(instance) orelse return runtime.DOMString.initEmpty();
    return runtime.DOMString.initOwned(try rule.serialize(instance.ctx.allocator));
}

/// Setter for cssText: "On setting the cssText attribute must do nothing."
pub fn set_cssText(instance: *runtime.Instance, value: typedefs.CSSOMString) anyerror!void {
    _ = instance;
    _ = value;
}

/// Getter for parentRule: "the parent CSS rule".
pub fn get_parentRule(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const rule = ruleOf(instance) orelse return null;
    const parent = rule.parent_rule orelse return null;
    return try dom.style.objects.ruleObject(parent, instance.ctx);
}

/// Getter for parentStyleSheet: "the parent CSS style sheet" - the sheet
/// the rule is in, through its parent rules; null once removed.
///
/// Spec: https://drafts.csswg.org/cssom-1/#dom-cssrule-parentstylesheet
pub fn get_parentStyleSheet(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const rule = ruleOf(instance) orelse return null;
    if (rule.parent_rule == null and rule.parent_sheet == null) return null;
    const record = rule.sheet() orelse return null;
    return try dom.style.objects.sheetObject(record, instance.ctx);
}

/// Getter for type: the constant of the rule's kind, 0 for the kinds CSSOM
/// gives none.
///
/// Spec: https://drafts.csswg.org/cssom-1/#dom-cssrule-type
pub fn get_type(instance: *runtime.Instance) anyerror!u16 {
    const rule = ruleOf(instance) orelse return 0;
    return rule.kind().typeConstant();
}
