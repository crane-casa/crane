//! DOM XPathExpression: one compiled XPath 1.0 expression, evaluated as often as a page asks.
//!
//! Spec: DOM Level 3 XPath 1.4. The grammar and the evaluation are dom.xpath's, what is said of a page's resolver and of the result is
//! html.xpath's, which document.evaluate() shares.
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const dom = @import("dom");
const engine = @import("engine");
const xpath = @import("html").xpath;
const Node = runtime.Instance;

pub const State = interfaces.XPathExpression.State;
pub const ImplError = error{ SyntaxError, NamespaceError, TypeError, NotSupportedError, InvalidStateError, OutOfMemory };
pub const construction_args = .{ "expression", "resolver" };

pub const InternalState = struct {
    allocator: std.mem.Allocator,
    /// Null when the interface's own constructor made the object, which no script can call.
    compiled: ?dom.xpath.Compiled,
};

pub fn initOwn(instance: *Node, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    const internal = try allocator.create(InternalState);
    errdefer allocator.destroy(internal);
    internal.* = .{ .allocator = allocator, .compiled = null };
    if (comptime @hasField(@TypeOf(args), "expression")) {
        const resolver: ?runtime.BorrowedCallbackInterface = if (comptime @hasField(@TypeOf(args), "resolver")) args.resolver.getOrDefault(null) else null;
        internal.compiled = try xpath.compile(allocator, instance.ctx, args.expression.asSlice(), resolver);
    }
    instance.getState(StateType).own._internal = internal;
}

pub fn deinitOwn(instance: *Node) void {
    const state = instance.getState(State);
    const internal = state.own._internal orelse return;
    if (internal.compiled) |*compiled| compiled.deinit();
    internal.allocator.destroy(internal);
    state.own._internal = null;
}

/// DOM Level 3 XPath 1.4 evaluate(contextNode, type, result).
pub fn call_evaluate(instance: *Node, contextNode: *Node, @"type": webidl.Opt(u16), result: webidl.Opt(?*Node)) anyerror!*Node {
    // "If ... reuse is not possible, a new object is returned", which it is: WebKit's evaluate() makes one each time too.
    _ = result;
    const internal = instance.getState(State).own._internal orelse return error.InvalidStateError;
    const compiled = if (internal.compiled) |*compiled| compiled else return error.InvalidStateError;
    return xpath.evaluate(internal.allocator, engine.currentRealm() orelse instance.ctx, compiled, contextNode, @"type".getOrDefault(0));
}
