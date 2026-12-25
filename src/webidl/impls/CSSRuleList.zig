//! Implementation for CSSRuleList interface (CSSOM 6.4.1)
//!
//! A read-only, live list of a sheet's CSS rules or a group rule's child
//! CSS rules (dom.style.RulesOf, held from construction). Each rule's
//! object is made the first time the list hands it out, and there is one
//! for as long as script can reach it (dom.style.objects): `list[0] === list[0]`.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#the-cssrulelist-interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const CSSRuleList = interfaces.CSSRuleList;

pub const State = CSSRuleList.State;

pub const ImplError = error{
    NotImplemented,
};

/// What the list lists (its construction argument).
pub const construction_args = .{"rules_of"};

pub const InternalState = struct {
    /// In the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    of: union(enum) {
        /// A sheet's, which names the list, and it is one of the sheet's objects.
        sheet: dom.style.objects.View,
        /// A group rule's, held: the list and the rule's object keep each other.
        rule: *dom.style.Rule,
    },

    /// The objects of its sheet (runtime.VTable.trace_held_nodes). A group rule's list reaches them by the rule's object.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *@import("engine").Tracer) void {
        const internal = Own.get(instance) orelse return;
        if (internal.of == .sheet) dom.style.objects.traceSheet(internal.of.sheet.record orelse return, tracer);
    }
};

const Own = runtime.OwnState(State, InternalState);

pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    const of: dom.style.RulesOf = args.rules_of;
    const internal = Own.createFor(StateType, instance);
    // (On an error the instance is freed with nothing else run.)
    errdefer Own.remove(instance);
    switch (of) {
        .sheet => |record| {
            internal.* = .{ .of = .{ .sheet = undefined } };
            try internal.of.sheet.beginList(instance, record);
        },
        .rule => |rule| {
            rule.ref();
            internal.* = .{ .of = .{ .rule = rule } };
        },
    }
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    switch (internal.of) {
        .sheet => |*view| view.end(),
        .rule => |rule| rule.unref(),
    }
    Own.remove(instance);
}

/// The rules listed, now.
fn items(instance: *runtime.Instance) ![]const *dom.style.Rule {
    const internal = Own.get(instance) orelse return &.{};
    return switch (internal.of) {
        .sheet => |*view| (try view.record.?.rulesOf(instance)).items,
        .rule => |rule| if (rule.children()) |list| list.items else &.{},
    };
}

// Direct members (codegen direct_members.zig), of a list whose rules are parsed: the first look at a style element's reads its text, and is
// the generic callback's.

inline fn listed(state: *const State) error{AskGeneric}![]const *dom.style.Rule {
    return switch ((Own.ofState(state) orelse return error.AskGeneric).of) {
        .sheet => |*view| if (view.record.?.rules) |list| list.items else error.AskGeneric,
        .rule => |rule| if (rule.children()) |list| list.items else error.AskGeneric,
    };
}

/// `length`.
pub fn direct_length(state: *const State) error{AskGeneric}!u32 {
    const internal = Own.ofState(state) orelse return error.AskGeneric;
    // (Of a text that several sheets have the rules are counted where they are.)
    if (internal.of == .sheet) if (internal.of.sheet.record.?.same) |same| if (same.read.rules) |list| return @intCast(list.items.len);
    return @intCast((try listed(state)).len);
}

/// `item(index)`, and `list[index]`: the rule's object, made for the read where there is none.
pub fn direct_item(state: *const State, index: u32) error{AskGeneric}!?*const runtime.Instance {
    const rules = try listed(state);
    if (index >= rules.len) return null;
    if (dom.style.objects.offered(rules[index].object)) |object| return object;
    // In the list's realm, which is that of the object whose rules these are.
    const realm = switch (Own.ofState(state).?.of) {
        .sheet => |*view| view.instance.ctx,
        .rule => |rule| (dom.style.objects.offered(rule.object) orelse return error.AskGeneric).ctx,
    };
    return dom.style.objects.ruleObject(rules[index], realm) catch error.AskGeneric;
}

/// Getter for length: "the number of CSS rules represented by the
/// collection".
///
/// Spec: https://drafts.csswg.org/cssom-1/#dom-cssrulelist-length
pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    const internal = Own.get(instance) orelse return 0;
    return @intCast(switch (internal.of) {
        .sheet => |*view| try view.record.?.ruleCount(instance),
        .rule => (try items(instance)).len,
    });
}

/// item(index), and the indexed getter: "the indexth CSSRule object in the
/// collection. If there is no indexth object in the collection, then the
/// method must return null."
///
/// Spec: https://drafts.csswg.org/cssom-1/#dom-cssrulelist-item
pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    const list = try items(instance);
    if (index >= list.len) return null;
    return try dom.style.objects.ruleObject(list[index], instance.ctx);
}
