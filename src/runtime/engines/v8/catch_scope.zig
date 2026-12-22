//! Binding catch scopes: the v8::TryCatch a [CEReactions] member's dispatch runs in (v8_wrapper.cpp, "Binding catch
//! scopes", says what it is for; lane bind621, GitHub #621).
//!
//! What the member's steps leave pending is held by the scope, where engine.withPendingExceptionSetAside can set it aside -
//! V8 hands a thrown exception only to a TryCatch made before the throw. Blink's CEReactionsScope holds a v8::TryCatch for
//! its life the same way (third_party/blink/renderer/core/html/custom/ce_reactions_scope.cc). A caught exception is
//! rethrown when the scope ends, so script sees what it would have.
//!
//! The TryCatch is in the dispatch's own frame, as in Blink's: a C++ function that held it and called the dispatch back
//! made every such call two indirect ones, 214 instructions of `el.setAttribute`'s own where the TryCatch is about 100.

const v8 = @import("ffi.zig");
const v8_layout = @import("v8_layout.zig");

/// One dispatch's scope. It is a V8 stack object: made in the frame of the call it catches for, ended in it, never moved
/// - V8 keeps its address until it ends.
pub const CatchScope = struct {
    /// The v8::TryCatch, constructed here (v8_TryCatch_Begin).
    try_catch: v8.TryCatchStorage,
    isolate: *v8.Isolate,
    /// The scope this one is inside, back in the isolate's slot when this one ends.
    outer: ?*anyopaque,

    pub inline fn begin(self: *CatchScope, isolate: *v8.Isolate) void {
        v8.v8_TryCatch_Begin(&self.try_catch, isolate);
        self.isolate = isolate;
        self.outer = v8_layout.isolateData(isolate, slot);
        v8_layout.setIsolateData(isolate, slot, &self.try_catch);
    }

    pub inline fn end(self: *CatchScope) void {
        v8_layout.setIsolateData(self.isolate, slot, self.outer);
        v8.v8_TryCatch_End(&self.try_catch);
    }

    /// The isolate's data slot that names the innermost scope (v8_wrapper.cpp kBindingCatchScopeSlot, checked against this
    /// one where v8_layout.h is).
    const slot = v8_layout.catch_scope_slot;
};
