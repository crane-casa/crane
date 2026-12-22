//! JsScope - RAII Scope Guard for V8 Operations
//!
//! This module provides a scope guard similar to Chromium's `ScriptState::Scope`
//! that bundles HandleScope creation and context entry into a single abstraction.
//!
//! ## Problem
//!
//! V8 requires a `HandleScope` to exist when creating Local handles. When JavaScript
//! calls into Zig, V8 automatically provides a HandleScope. However, when Zig code
//! initiates V8 operations from outside V8 (timers, event dispatch, async callbacks),
//! there is NO automatic HandleScope - causing the fatal error:
//!
//! ```
//! Fatal error in v8::HandleScope::CreateHandle()
//! Cannot create a handle without a HandleScope
//! ```
//!
//! ## Solution
//!
//! Use `JsScope` at entry points where Zig code initiates V8 operations:
//! - Timer callbacks (setTimeout, setInterval)
//! - Event dispatch
//! - Promise continuations
//! - Any async operation entering V8
//!
//! ## Usage
//!
//! ```zig
//! fn timerCallback(data: ?*anyopaque) void {
//!     const instance = getInstanceFromData(data);
//!
//!     // Create scope - handles HandleScope + context entry
//!     var scope = JsScope.init(instance) orelse return;
//!     defer scope.deinit();
//!
//!     // Now safe to do V8 operations
//!     dispatchEvent(instance, event);
//! }
//! ```
//!
//! ## Design (following Chromium's ScriptState::Scope pattern)
//!
//! The scope:
//! 1. Creates a HandleScope (required for Local handle creation)
//! 2. Enters the V8 context (required for JavaScript execution)
//! 3. On deinit: exits context and disposes HandleScope
//!
//! Both are one C++ record of the isolate's (v8_wrapper.cpp `RealmScope`),
//! entered by one call and left by one: every engine operation Zig starts is
//! inside a scope, and the record is reused, never made per entry. A JsScope
//! is a pointer to it, so it is returned and copied freely, and ended once.
//!
//! Nested scopes are safe - V8 handles them correctly - and end in the
//! reverse of their order.

const ffi = @import("ffi.zig");

/// RAII scope guard for V8 operations.
///
/// Creates a HandleScope and enters the V8 context on init.
/// Exits context and disposes HandleScope on deinit.
///
/// Use this at entry points where Zig initiates V8 operations
/// (timers, events, async callbacks).
pub const JsScope = struct {
    record: *ffi.RealmScope,
    /// BORROWED from the caller, whose realm's it is: gone when the realm
    /// ended inside the scope. The leave does not read it.
    context: *ffi.Context,
    isolate: *ffi.Isolate,

    /// Initialize a JsScope from a runtime Context.
    ///
    /// The context must have a valid engine_ctx (V8 context pointer).
    /// Returns null if:
    /// - No current isolate
    /// - engine_ctx is null
    ///
    /// Usage:
    /// ```zig
    /// var scope = JsScope.init(instance.ctx) orelse return;
    /// defer scope.deinit();
    /// // V8 operations now safe
    /// ```
    pub fn init(ctx: anytype) ?JsScope {
        // Get the V8 context from the runtime context's engine_ctx field
        const engine_ctx = ctx.engine_ctx orelse return null;
        const v8_context: *ffi.Context = @ptrCast(@alignCast(engine_ctx));
        return initFromV8Context(v8_context);
    }

    /// Initialize a JsScope from a raw V8 Context pointer.
    ///
    /// This is the lowest-level init function. Use when you have
    /// direct access to the V8 context pointer.
    pub fn initFromV8Context(v8_context: *ffi.Context) ?JsScope {
        // Get the current isolate
        const isolate = ffi.v8_Isolate_GetCurrent() orelse return null;

        return enter(isolate, v8_context);
    }

    /// Enter `v8_context`, a context of `isolate`'s, which is the current
    /// isolate. Null when the context's handle is empty: nothing is entered.
    pub fn enter(isolate: *ffi.Isolate, v8_context: *ffi.Context) ?JsScope {
        const record = ffi.v8_RealmScope_Enter(isolate, v8_context) orelse return null;
        return .{ .record = record, .context = v8_context, .isolate = isolate };
    }

    /// Exit the context and keep the handle scope, which `deinit` ends: the
    /// microtask checkpoint of "clean up after running script" runs in it.
    pub fn exitContext(self: JsScope) void {
        ffi.v8_RealmScope_ExitContext(self.record);
    }

    /// Clean up the scope.
    ///
    /// Exits the V8 context and disposes the HandleScope.
    /// Always use with `defer`:
    ///
    /// ```zig
    /// var scope = JsScope.init(instance) orelse return;
    /// defer scope.deinit();
    /// ```
    pub fn deinit(self: JsScope) void {
        ffi.v8_RealmScope_Leave(self.record);
    }

    /// Get the V8 isolate for this scope.
    pub fn getIsolate(self: JsScope) *ffi.Isolate {
        return self.isolate;
    }

    /// Get the V8 context for this scope.
    pub fn getContext(self: JsScope) *ffi.Context {
        return self.context;
    }
};

/// Convenience function to check if we're currently in a valid V8 context.
///
/// Use this to guard early returns before creating a JsScope:
/// ```zig
/// if (!isV8ContextValid(instance.ctx)) return;
/// var scope = JsScope.init(instance.ctx) orelse return;
/// defer scope.deinit();
/// ```
pub fn isV8ContextValid(ctx: anytype) bool {
    if (ctx.engine_ctx == null) return false;
    if (ffi.v8_Isolate_GetCurrent() == null) return false;
    return true;
}
