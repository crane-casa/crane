//! Runtime script errors: "report an exception".
//!
//! Spec: https://html.spec.whatwg.org/multipage/webappapis.html#report-an-exception
//!
//! Every place a script's exception escapes to the host - running a classic
//! or module script, an event listener, an event handler, a timer callback -
//! ends here: an ErrorEvent is fired at the global, and `window.onerror`
//! (called with the event's five fields - see EventTarget's event handler
//! processing) can cancel it by returning true.
//!
//! Before this, none of those paths reported anything. Classic scripts fired a
//! fake error event at their own ELEMENT (wrong target, and through a dispatch
//! that invoked no listeners), and everything else dropped the exception on the
//! floor, so a page waiting on `window.onerror` or a window "error" listener
//! waited out the harness timeout.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const dictionaries = @import("dictionaries");

const log = std.log.scoped(.report_exception);

// "In error reporting mode" (step 6.1) is the global's own flag: its realm's
// (`runtime.ContextData.in_error_reporting_mode`, a global being its realm's).
// An `onerror` that throws must not re-enter reporting for the same global,
// which would recurse without end; reporting nests across globals as deep as
// handlers make it. It was eight process-wide slots shared by every Browser on
// every thread, and a global that found them full was not guarded
// (tests/html/gs3_error_reporting_mode_test.zig).

/// omitError, for `reportErrorInfo`. (Step 4's muting is the error
/// information's own: `runtime.ErrorInfo.muted`.)
pub const ReportOptions = struct {
    /// omitError (step 5).
    omit_error: bool = false,
    /// The error is the user agent's own: no script threw it. Step 7 tells the
    /// developer console of it, and no DevTools client, for which
    /// Runtime.exceptionThrown is an error of the page's scripts: Puppeteer
    /// and Playwright raise `pageerror` (GitHub #1338). Blink does both too
    /// (main_thread_debugger.cc ExceptionThrown: the message to the browser's
    /// log, and the inspector is told where the event has the world of a
    /// script); WebKit has a line in its inspector's console (Document::
    /// reportException), Gecko the event alone (dom/base/Document.cpp).
    no_script: bool = false,
};

/// Report an exception for `global` whose error information the engine has
/// already extracted (step 2) - what an engine operation that runs script
/// hands the host's `engine.Reporter`, or `engine.extractErrorInformation`
/// returns. The thrown value is a runtime.JSValue, borrowed for the call.
///
/// Spec: https://html.spec.whatwg.org/multipage/webappapis.html#report-an-exception
/// Returns notHandled: false when an error handler canceled the event.
pub fn reportErrorInfo(global: *runtime.Instance, info: *const runtime.ErrorInfo, options: ReportOptions) bool {
    // The realm whose script threw: an isolated world's for a world's script
    // (engine section 4.2a), else the global's own.
    const realm = info.realm orelse global.ctx;
    const world = @import("dom").fire_event.reportWorldOf(realm);
    const not_handled = reportExtracted(global, info, options.omit_error, world);
    // Step 7's other consumer: an exception no handler canceled reaches the
    // agent's inspector too, in the realm that threw. (Whoever reports for a
    // realm of its own tells it itself: only a worker's host knows what became
    // of it.)
    if (not_handled and !options.no_script and !info.of_a_worker and global.ctx.report_exception == null) reportToInspector(realm, info, options.omit_error);
    return not_handled;
}

/// `info`, which an engine operation hands its `engine.Reporter`, as
/// `reportErrorInfo` takes it, with `realm` the one whose script threw. Every
/// field is BORROWED from `info`.
pub fn errorInfoOf(info: *const engine.ErrorInfo, realm: ?runtime.Context) runtime.ErrorInfo {
    return .{
        .message = info.message,
        .filename = info.filename,
        .lineno = info.lineno,
        .colno = info.colno,
        // A thrown undefined is a handle: this is the engine without a value.
        .error_value = if (info.error_value == .undefined) null else info.error_value,
        .muted = info.muted,
        .realm = realm,
        .thrown_at = info.thrown_at,
    };
}

/// An `engine.Reporter.report` whose host is a realm: "report an exception"
/// for the global of the realm that the engine names - the callback's
/// associated realm - or else of the host. Its script threw, so the error is
/// told to the listeners of that realm's world alone, and to a DevTools client
/// as that world's: what a client's own script in an isolated world throws in
/// an observer is no error of the page (GitHub #1353).
pub fn reportForRealm(host: ?*anyopaque, info: *const engine.ErrorInfo) void {
    const fallback: runtime.Context = @ptrCast(@alignCast(host orelse return));
    const realm = info.realm orelse fallback;
    if (!realm.hasEngine()) return;
    const record = realm.getRealm() orelse return;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return));
    const extracted = errorInfoOf(info, realm);
    _ = reportErrorInfo(global, &extracted, .{});
}

/// The reporter of the callbacks that objects of `realm` run.
pub fn realmReporter(realm: runtime.Context) engine.Reporter {
    return .{ .report = reportForRealm, .host = realm };
}

/// Step 4: what script is shown of `info` - an ErrorEvent's fields. "If
/// script is a classic script and script's muted errors is true, then set
/// errorInfo[error] to null, errorInfo[message] to "Script error.",
/// errorInfo[filename] to the empty string, errorInfo[lineno] to 0, and
/// errorInfo[colno] to 0."
///
/// Step 3's script is "found in an implementation-defined way", and here it
/// is the one that threw: a page's function that throws in the other
/// script's listener is the page's own error, and the other script's
/// function that throws in the page's listener is muted (GitHub #770).
/// Chrome 159 and Safari 27.3 do so for everything that runs after the
/// script's own run - a listener, a timer, a microtask, an observer, a
/// reaction, reportError() (V8's Message::IsSharedCrossOrigin of the throw
/// site, core v8_initializer.cc MessageHandlerInMainThread; WebKit's
/// ScriptExecutionContext::canIncludeErrorDetails). Firefox 161 mutes only a
/// thrown value that is no Error object, and keeps its file name; an Error
/// it gives in full, message, place and value. That tells a page what the
/// other origin's script held, so it is not Crane's.
///
/// The script's own run has the same rule, though step 3 goes on "this
/// should usually be the running script (most notably during run a classic
/// script)": what it throws, and its parse error, are its own and muted; a
/// function of the page's it calls - a JSONP callback - that throws is
/// reported in full, as Chrome 159 and Firefox 161 report it. The page's own
/// error tells it nothing it does not know. Safari 27.3 mutes that one, by
/// the running script.
///
/// Only what script sees: step 7's developer console and the inspector are
/// given `info` itself, as Blink's (ExecutionContext::DispatchErrorEvent
/// fires ErrorEvent::CreateSanitizedError and hands ExceptionThrown the
/// original event) and WebKit's (ScriptExecutionContext::reportException:
/// logExceptionToConsole of the original).
pub fn shownToScript(info: *const runtime.ErrorInfo) runtime.ErrorInfo {
    if (!info.muted) return info.*;
    return .{
        .message = "Script error.",
        .filename = "",
        .lineno = 0,
        .colno = 0,
        .error_value = null,
        .muted = true,
        .realm = info.realm,
    };
}

/// HostHooks.reportPromiseJobException, of every agent - a window's and a
/// worker's: HTML HostEnqueuePromiseJob step 2.4, "report the exception given
/// by result.[[Value]] for realm's global object".
pub fn promiseJobHook(_: ?*anyopaque, realm: runtime.Context, info: *const engine.ErrorInfo) void {
    const record = realm.getRealm() orelse return;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return));
    const extracted = errorInfoOf(info, realm);
    _ = reportErrorInfo(global, &extracted, .{});
}

/// An exception step 7 reports, to the agent's inspector (engine section
/// 4.2b [inspector_protocol]): Runtime.exceptionThrown to the sessions of
/// the realm's group - Blink's LocalDOMWindow::ExceptionThrown ->
/// MainThreadDebugger::ExceptionThrown, which ExecutionContext::
/// DispatchErrorEvent calls when no handler canceled the error event
/// (third_party/blink/renderer/core/execution_context/execution_context.cc).
/// A muted error is given as it was thrown, as Blink gives it (the original
/// event): Runtime.exceptionThrown's text is the detailed message and it has
/// the URL, line and column, but no `exception` - V8's inspector leaves that
/// out for a script that is not shared cross-origin (v8-console-message.cc
/// V8ConsoleMessage::reportToFrontend). Nothing where the engine has no
/// inspector protocol (-Dcdp=false) or the realm is registered with no
/// inspector.
pub fn reportToInspector(realm: runtime.Context, info: *const runtime.ErrorInfo, omit_error: bool) void {
    if (engine.capabilities.inspector_protocol != .unsupported) {
        const value: runtime.JSValue = if (omit_error) runtime.JSValue.jsUndefined else info.error_value orelse runtime.JSValue.jsUndefined;
        const text = consoleText(realm, info.message);
        defer if (text.ptr != info.message.ptr) realm.allocator.free(text);
        _ = engine.inspectorExceptionThrown(realm, value, &detailsOf(info, text));
    }
}

/// Blink passes "Uncaught" as the message (exceptionDetails.text) and
/// the error event's console message as the detailed one
/// (MainThreadDebugger::ExceptionThrown, main_thread_debugger.cc).
fn detailsOf(info: *const runtime.ErrorInfo, text: []const u8) engine.InspectorExceptionDetails {
    return .{ .message = "Uncaught", .detailed_message = text, .url = info.filename, .line = info.lineno, .column = info.colno, .thrown_at = info.thrown_at };
}

/// What `reportToInspector` would tell of an exception in `realm`, for who does not know yet whether it is handled (engine.inspectorKeepException).
/// OWNED. Null: there is nobody to tell.
pub fn keepForInspector(realm: runtime.Context, info: *const runtime.ErrorInfo) ?*engine.InspectorException {
    if (engine.capabilities.inspector_protocol == .unsupported) return null;
    const text = consoleText(realm, info.message);
    defer if (text.ptr != info.message.ptr) realm.allocator.free(text);
    return engine.inspectorKeepException(realm, info.error_value orelse runtime.JSValue.jsUndefined, &detailsOf(info, text));
}

/// Tell the inspector of `kept`, or not, and let go of it.
pub fn settleKept(kept: *engine.InspectorException, tell: bool) void {
    if (engine.capabilities.inspector_protocol == .unsupported) return;
    if (tell) _ = engine.inspectorTellException(kept);
    engine.inspectorReleaseException(kept);
}

/// Steps 1 and 4-7, given steps 2-3's error information.
fn reportExtracted(global: *runtime.Instance, info: *const runtime.ErrorInfo, omit_error: bool, world: u32) bool {
    // Step 1: Let notHandled be true.
    var not_handled = true;

    // A realm whose host owns its "report an exception" - a worker's, whose
    // host fires the ErrorEvent at the WorkerGlobalScope and, unhandled, at
    // the Worker (runtime.ContextData.report_exception) - is handed the error
    // information instead of the steps below: step 4 is its own to do
    // (`shownToScript`), since its developer console hears the original.
    if (global.ctx.report_exception) |host_report| {
        var handed = info.*;
        // Step 5: omitError.
        if (omit_error) handed.error_value = null;
        host_report(global.ctx, &handed);
        return not_handled;
    }

    // Step 4: muted errors.
    var shown = shownToScript(info);
    // Step 5: omitError.
    if (omit_error) shown.error_value = null;

    // Step 6: If global is not in error reporting mode, then:
    if (!global.ctx.in_error_reporting_mode) {
        // 6.1: Set global's in error reporting mode to true.
        global.ctx.in_error_reporting_mode = true;
        // 6.3: ...and back to false.
        defer global.ctx.in_error_reporting_mode = false;

        // 6.2: Set notHandled to the result of firing an event named error
        // at global, using ErrorEvent, cancelable, with errorInfo.
        not_handled = fireErrorEvent(global, &shown, world);
    }

    // Step 7: If notHandled is true, the user agent may report exception to a
    // developer console - its Browser's, when its host shows one
    // (dom.developer_console), with the message and the source location
    // DevTools shows beside it: the exception's own, muted or not. (Dedicated
    // workers forward to their Worker object instead; that path lives with
    // the worker.)
    if (not_handled and !reportToDeveloperConsole(global.ctx, info)) {
        log.debug("Uncaught {s} ({s}:{d}:{d})", .{ info.message, info.filename, info.lineno, info.colno });
    }

    return not_handled;
}

/// An exception's message as DevTools words it: "Uncaught TypeError: ...".
/// V8's message for a script's throw says "Uncaught" already; a callback's (a
/// timer's, a listener's) is the error's own "TypeError: ...". `message`
/// itself, or a copy of `realm`'s allocator for the caller to free.
fn consoleText(realm: runtime.Context, message: []const u8) []const u8 {
    if (std.mem.startsWith(u8, message, "Uncaught")) return message;
    return std.mem.concat(realm.allocator, u8, &.{ "Uncaught ", message }) catch message;
}

/// Step 7's report to `realm`'s Browser's developer console: whether one
/// took it (none is attached: the debug log has it, as before).
fn reportToDeveloperConsole(realm: runtime.Context, info: *const runtime.ErrorInfo) bool {
    const developer_console = @import("dom").developer_console;
    if (!developer_console.isAttached(realm)) return false;
    const text = consoleText(realm, info.message);
    defer if (text.ptr != info.message.ptr) realm.allocator.free(text);
    return developer_console.report(&.{
        .realm = realm,
        .kind = .exception,
        .level = .@"error",
        .text = text,
        .location = .{ .url = info.filename, .line = info.lineno, .column = info.colno },
    });
}

/// Fire an ErrorEvent named "error" at `global`. Returns false when canceled.
fn fireErrorEvent(global: *runtime.Instance, shown: *const runtime.ErrorInfo, world: u32) bool {
    const ctx = global.ctx;
    const init = dictionaries.ErrorEventInit{
        .base = .{ .bubbles = false, .cancelable = true, .composed = false },
        .message = runtime.DOMString.initInterned(shown.message),
        .filename = shown.filename,
        .lineno = shown.lineno,
        .colno = shown.colno,
        // The event takes its own reference to the value; ours stays the
        // caller's.
        .@"error" = shown.error_value orelse runtime.JSValue.jsNull,
    };
    const event = interfaces.ErrorEvent.call_constructor(
        ctx,
        runtime.DOMString.initInterned("error"),
        webidl.Opt(dictionaries.ErrorEventInit).passed(init),
    ) catch |err| {
        log.debug("could not create ErrorEvent: {}", .{err});
        return true;
    };

    const generation = runtime.SlabAllocator.generationOf(event);
    // Fired by the user agent, so trusted (DOM 2.10) - and for the listeners
    // of the world whose script threw only: Blink's ErrorEvent records the
    // world it was created for and EventTarget skips a listener of another
    // world (ErrorEvent::CanBeDispatchedInWorld, JSBasedEventListener::
    // Invoke; third_party/blink/renderer/core/events/error_event.h, BSD-3 -
    // reproduced, not copied), so a page's onerror never sees an isolated
    // world's error, nor a world's listener the page's. Without worlds
    // `world` is every listener's (fire_event.reportWorldOf): the dispatch
    // checks nothing.
    const not_canceled = @import("dom").fire_event.dispatchTrustedInWorld(global, event, world) catch true;

    // An event no listener ever saw was never wrapped, so V8 holds no
    // reference to it and nothing else will ever free it - including the
    // Global of the exception it keeps. One that was wrapped belongs to the
    // wrapper cache from here on (a handler may have stored it).
    event.releaseIfUnwrapped(generation);
    return not_canceled;
}
