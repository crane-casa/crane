//! Implementation for the XPathEvaluatorBase mixin (DOM §8.2):
//! createExpression(), createNSResolver(), and evaluate(), shared by Document
//! and XPathEvaluator.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const interfaces = @import("interfaces");
const dom = @import("dom");
const engine = @import("engine");
const xpath = @import("html").xpath;
const XPathEvaluatorBase = interfaces.XPathEvaluatorBase;

pub const State = XPathEvaluatorBase.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {};

/// Operation: createExpression (DOM §8.2).
pub fn call_createExpression(instance: *runtime.Instance, expression: runtime.DOMString, resolver: webidl.Opt(?runtime.BorrowedCallbackInterface)) anyerror!*runtime.Instance {
    return interfaces.XPathExpression.initWith(instance.ctx.allocator, instance.ctx, .{
        .expression = expression,
        .resolver = resolver,
    });
}

/// Operation: createNSResolver (DOM §8.3): legacy identity method.
pub fn call_createNSResolver(instance: *runtime.Instance, nodeResolver: *runtime.Instance) anyerror!*runtime.Instance {
    _ = instance;
    return nodeResolver;
}

/// Operation: evaluate (DOM Level 3 XPath §1.4): createExpression() and the expression's evaluate(), with no object made for the
/// expression.
pub fn call_evaluate(instance: *runtime.Instance, expression: runtime.DOMString, contextNode: *runtime.Instance, resolver: webidl.Opt(?runtime.BorrowedCallbackInterface), @"type": webidl.Opt(u16), result: webidl.Opt(?*runtime.Instance)) anyerror!*runtime.Instance {
    _ = result;
    const realm = instance.ctx;
    return xpath.evaluateSource(realm, engine.currentRealm() orelse realm, expression.asSlice(), resolver.getOrDefault(null), contextNode, @"type".getOrDefault(0));
}

/// The same as a direct member of a document (codegen direct_members.zig): of a call with no resolver, which runs no script. What throws
/// is asked of the one above.
pub fn direct_evaluate(document: *const dom.NodeBase, expression: *dom.CallText, node: *dom.NodeBase, _: dom.Omitted, kind: dom.NumberOr(0), _: dom.Omitted) error{AskGeneric}!*runtime.Instance {
    const realm = document.instance().ctx;
    return xpath.evaluateSource(realm, realm, expression.bytes(), null, node.instance(), std.math.cast(u16, kind.value()) orelse return error.AskGeneric) catch error.AskGeneric;
}
