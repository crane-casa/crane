//! The Fetch steps with no IDL surface that `fetch()` and the Cache API take
//! on objects they did not make: "requestObject's request", "a Response
//! object's response", and creating a Request or Response object given a
//! request or response and a guard.
//!
//! A Request's request and a Response's response are those types' own state,
//! and `fetch()` lives in the WindowOrWorkerGlobalScope mixin, which may not
//! reach into either impl - so Request and Response install their steps here,
//! the shape of `range_boundaries.zig`. Fetch's internal types are opaque at
//! this seam: the dom module does not depend on fetch.
//!
//! Spec: https://fetch.spec.whatwg.org/#dom-global-fetch
//!
//! lint-impls: hook for Request, Response

const std = @import("std");
const process_start = @import("process_start.zig");
const Hook = @import("hook.zig").Hook;
const runtime = @import("runtime");

/// A Headers object's guard - fetch.internal.HeaderGuard, restated here
/// for the same reason the request and response are opaque.
pub const Guard = enum { immutable, request, request_no_cors, response, none };

/// A Body mixin consumption method (Fetch §5.2).
pub const BodyMethod = enum { array_buffer, blob, bytes, form_data, json, text };

pub const RequestSteps = struct {
    /// `request_object`'s request (a `*fetch.internal.InternalRequest`),
    /// borrowed: it lives as long as the Request object.
    request_of: *const fn (request_object: *runtime.Instance) ?*anyopaque,
    /// `request_object`'s body's stream when its bytes are only in it - a
    /// ReadableStream given as the body, or a proxy of one - so fetch()
    /// must read the stream to send them. Null for a body of bytes.
    body_stream: *const fn (request_object: *runtime.Instance) ?*runtime.Instance,
    /// Make `request_object` - a new Request object - hold `request` (a
    /// `*fetch.internal.InternalRequest`, whose ownership passes to it) with
    /// a headers guard of `guard` (the Cache API's "a new Request object
    /// associated with request and a new associated Headers object whose
    /// guard is immutable").
    /// It has an AbortSignal of its own, as every Request object (`signal`).
    adopt: *const fn (request_object: *runtime.Instance, request: *anyopaque, guard: Guard) anyerror!void,
    /// "requestObject's signal", borrowed, or null while it is one that nothing can abort: it depends on no other, and is made when script
    /// reads it.
    signal: *const fn (request_object: *runtime.Instance) ?*runtime.Instance,
    /// Body mixin: body getter, bodyUsed getter, body consumption, and textStream().
    body_stream_get: ?*const fn (request_object: *runtime.Instance) anyerror!?*runtime.Instance = null,
    body_used: ?*const fn (request_object: *runtime.Instance) anyerror!bool = null,
    body_consume: ?*const fn (request_object: *runtime.Instance, method: BodyMethod) anyerror!runtime.JSValue = null,
    body_text_stream: ?*const fn (request_object: *runtime.Instance) anyerror!*runtime.Instance = null,
};

pub const ResponseSteps = struct {
    /// Make `response_object` - a new Response object - hold `response` (a
    /// `*fetch.internal.InternalResponse`, whose ownership passes to it) with
    /// a headers guard of `guard`.
    adopt: *const fn (response_object: *runtime.Instance, response: *anyopaque, guard: Guard) void,
    /// Make `response_object` follow `signal`, the signal of the fetch()
    /// call that made it: once it is aborted, the body is errored with its
    /// reason ("abort the fetch() call" step 5).
    follow: *const fn (response_object: *runtime.Instance, signal: *runtime.Instance) void,
    /// `response_object`'s response (a `*fetch.internal.InternalResponse`),
    /// borrowed: it lives as long as the Response object.
    response_of: *const fn (response_object: *runtime.Instance) ?*anyopaque,
    /// Body mixin: body getter, bodyUsed getter, body consumption, and textStream().
    body_stream_get: ?*const fn (response_object: *runtime.Instance) anyerror!?*runtime.Instance = null,
    body_used: ?*const fn (response_object: *runtime.Instance) anyerror!bool = null,
    body_consume: ?*const fn (response_object: *runtime.Instance, method: BodyMethod) anyerror!runtime.JSValue = null,
    body_text_stream: ?*const fn (response_object: *runtime.Instance) anyerror!*runtime.Instance = null,
    /// "If this is unusable, then throw a TypeError", with no stream made to find out.
    body_check: ?*const fn (response_object: *runtime.Instance) error{TypeError}!void = null,
    /// `body_consume` in the call itself, where all of the body is here and script has not asked for its stream: its bytes, OWNED
    /// (`allocator`). Null where there is something to wait for, or to fail with.
    body_take_now: ?*const fn (response_object: *runtime.Instance, allocator: std.mem.Allocator) std.mem.Allocator.Error!?[]u8 = null,
};

var request_steps: Hook(?RequestSteps) = .init(null);
var response_steps: Hook(?ResponseSteps) = .init(null);

/// Called by Request's installHooks, once, at process start (process_start.zig).
pub fn installRequest(steps: RequestSteps) void {
    request_steps.install(steps);
}

/// Called by Response's installHooks, once, at process start (process_start.zig).
pub fn installResponse(steps: ResponseSteps) void {
    response_steps.install(steps);
}

/// `request_object`'s request, or null when Request has installed nothing -
/// which cannot happen for an object Request's impl made.
pub fn requestOf(request_object: *runtime.Instance) ?*anyopaque {
    const steps = request_steps.get() orelse return null;
    return steps.request_of(request_object);
}

/// `request_object`'s signal, where there is one that can be aborted (RequestSteps.signal).
pub fn requestSignal(request_object: *runtime.Instance) ?*runtime.Instance {
    const steps = request_steps.get() orelse return null;
    return steps.signal(request_object);
}

/// Make `response_object` follow the AbortSignal `signal`. False when
/// Response has installed nothing.
pub fn followSignal(response_object: *runtime.Instance, signal: *runtime.Instance) bool {
    const steps = response_steps.get() orelse return false;
    steps.follow(response_object, signal);
    return true;
}

/// `request_object`'s body's stream, if its bytes are only in it (see
/// RequestSteps.body_stream).
pub fn requestBodyStream(request_object: *runtime.Instance) ?*runtime.Instance {
    const steps = request_steps.get() orelse return null;
    return steps.body_stream(request_object);
}

/// Hand `request` to `request_object`. False when Request has installed
/// nothing, or on an error, and then `request` is still the caller's.
pub fn adoptRequest(request_object: *runtime.Instance, request: *anyopaque, guard: Guard) anyerror!bool {
    const steps = request_steps.get() orelse return false;
    try steps.adopt(request_object, request, guard);
    return true;
}

/// `response_object`'s response, or null when Response has installed
/// nothing - which cannot happen for an object Response's impl made.
pub fn responseOf(response_object: *runtime.Instance) ?*anyopaque {
    const steps = response_steps.get() orelse return null;
    return steps.response_of(response_object);
}

/// Hand `response` to `response_object`. False when Response has installed
/// nothing, and then `response` is still the caller's.
pub fn adoptResponse(response_object: *runtime.Instance, response: *anyopaque, guard: Guard) bool {
    const steps = response_steps.get() orelse return false;
    steps.adopt(response_object, response, guard);
    return true;
}

/// Body mixin: `Request.body`.
pub fn requestBodyStreamGet(request_object: *runtime.Instance) anyerror!?*runtime.Instance {
    const steps = request_steps.get() orelse return null;
    const step = steps.body_stream_get orelse return null;
    return step(request_object);
}

/// Body mixin: `Request.bodyUsed`.
pub fn requestBodyUsed(request_object: *runtime.Instance) anyerror!bool {
    const steps = request_steps.get() orelse return false;
    const step = steps.body_used orelse return false;
    return step(request_object);
}

/// Body mixin: consume a Request body.
pub fn requestBodyConsume(request_object: *runtime.Instance, method: BodyMethod) anyerror!runtime.JSValue {
    const steps = request_steps.get() orelse return error.InvalidState;
    const step = steps.body_consume orelse return error.InvalidState;
    return step(request_object, method);
}

/// Body mixin: `Response.body`.
pub fn responseBodyStreamGet(response_object: *runtime.Instance) anyerror!?*runtime.Instance {
    const steps = response_steps.get() orelse return null;
    const step = steps.body_stream_get orelse return null;
    return step(response_object);
}

/// Body mixin: `Response.bodyUsed`.
pub fn responseBodyUsed(response_object: *runtime.Instance) anyerror!bool {
    const steps = response_steps.get() orelse return false;
    const step = steps.body_used orelse return false;
    return step(response_object);
}

/// Body mixin: consume a Response body.
pub fn responseBodyConsume(response_object: *runtime.Instance, method: BodyMethod) anyerror!runtime.JSValue {
    const steps = response_steps.get() orelse return error.InvalidState;
    const step = steps.body_consume orelse return error.InvalidState;
    return step(response_object, method);
}

/// Whether `response_object`'s body can be read (`ResponseSteps.body_check`).
pub fn checkResponseBody(response_object: *runtime.Instance) error{TypeError}!void {
    const steps = response_steps.get() orelse return;
    const step = steps.body_check orelse return;
    return step(response_object);
}

/// All of `response_object`'s body, read now (`ResponseSteps.body_take_now`).
pub fn takeResponseBodyNow(response_object: *runtime.Instance, allocator: std.mem.Allocator) std.mem.Allocator.Error!?[]u8 {
    const steps = response_steps.get() orelse return null;
    const step = steps.body_take_now orelse return null;
    return step(response_object, allocator);
}

/// Body mixin: `Request.textStream()`.
pub fn requestBodyTextStream(request_object: *runtime.Instance) anyerror!*runtime.Instance {
    const steps = request_steps.get() orelse return error.InvalidState;
    const step = steps.body_text_stream orelse return error.InvalidState;
    return step(request_object);
}

/// Body mixin: `Response.textStream()`.
pub fn responseBodyTextStream(response_object: *runtime.Instance) anyerror!*runtime.Instance {
    const steps = response_steps.get() orelse return error.InvalidState;
    const step = steps.body_text_stream orelse return error.InvalidState;
    return step(response_object);
}

test "without installed steps nothing is asked of an object" {
    const request_override = request_steps.overrideForTest(null);
    defer request_override.restore();
    const response_override = response_steps.overrideForTest(null);
    defer response_override.restore();
    // Never dereferenced: with no steps nothing reads them.
    var object: runtime.Instance = undefined;
    var response: u8 = 0;
    try std.testing.expect(requestOf(&object) == null);
    try std.testing.expect(responseOf(&object) == null);
    try std.testing.expect(!try adoptRequest(&object, &response, .immutable));
    try std.testing.expect(requestBodyStream(&object) == null);
    try std.testing.expect(!adoptResponse(&object, &response, .immutable));
    try std.testing.expect(!followSignal(&object, &object));
}
