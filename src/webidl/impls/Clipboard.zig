//! Implementation for Clipboard interface
//!
//! Clipboard API and events 7.3 (specs/w3c/clipboard-apis.md): read(),
//! readText(), write() and writeText() on navigator.clipboard. The steps are
//! html.async_clipboard's, shared with ClipboardItem; this impl supplies what
//! only it may read - the states of the Browser's two clipboard permissions.
//!
//! A Clipboard is an EventTarget made by the generated construction chain
//! (Navigator's getter, `interfaces.Clipboard.init`): it has no state of its
//! own. Lane clip1 (GitHub #125): every method was the codegen stub, and its
//! hand-written `init` skipped EventTarget's part of the chain.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dom = @import("dom");
const engine = @import("engine");
const permissions = @import("permissions");
const async_clipboard = @import("html").async_clipboard;
const Clipboard = interfaces.Clipboard;

pub const State = Clipboard.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {};

/// Operation: read
pub fn call_read(instance: *runtime.Instance, formats: webidl.Opt(dictionaries.ClipboardUnsanitizedFormats)) anyerror!runtime.JSValue {
    const unsanitized: ?[]const runtime.DOMString = if (formats.was_passed) formats.value.unsanitized else null;
    return async_clipboard.read(instance, unsanitized, permission(instance, .clipboard_read));
}

/// Operation: write
/// `data` is ClipboardItems, a typedef'd sequence<ClipboardItem>: the binding
/// converted it - any iterable, each element a ClipboardItem (WebIDL 3.2.21,
/// 3.2.15) - in its place in the argument list (GitHub #505).
pub fn call_write(instance: *runtime.Instance, data: []const *runtime.Instance) anyerror!runtime.JSValue {
    return async_clipboard.write(instance, data, permission(instance, .clipboard_write));
}

/// Operation: readText
pub fn call_readText(instance: *runtime.Instance) anyerror!runtime.JSValue {
    return async_clipboard.readText(instance, permission(instance, .clipboard_read));
}

/// Operation: writeText
pub fn call_writeText(instance: *runtime.Instance, data: runtime.DOMString) anyerror!runtime.JSValue {
    return async_clipboard.writeText(instance, data.asSlice(), permission(instance, .clipboard_write));
}

/// The state of the clipboard's permission `name` that permissions.query()
/// answers with here (GitHub #1679): what the Browser's store holds for this
/// realm's permission key (Permissions 5.1 step 5: the top-level origin), or
/// the default - [ruling clip1-1] R3: Chrome's CLIPBOARD_READ_WRITE permission
/// and Gecko's exact ALLOW/DENY site permission ("clipboard-read",
/// widget/nsBaseClipboard.cpp GetDataSnapshot) decide a read before the
/// same-origin rule does; and, since [ruling cmds1-41], a client that has taken
/// "clipboard-write" away keeps the page from writing, as in Chrome.
fn permission(instance: *runtime.Instance, name: permissions.PermissionName) async_clipboard.PermissionState {
    const default = permissions.query.defaultState(name, true);
    const state = stateInStore(instance, name) catch null orelse default;
    return switch (state) {
        .granted => .granted,
        .denied => .denied,
        .prompt => .prompt,
    };
}

fn stateInStore(instance: *runtime.Instance, name: permissions.PermissionName) !?permissions.PermissionState {
    const scope = instance.ctx.browserScope() orelse return null;
    const store = scope.existing(permissions.BrowserStore) orelse return null;
    const window = @import("html").user_activation.windowOfRealm(instance.ctx) orelse return null;
    const settings = dom.global_settings.of(window) orelse return null;
    const top_level_origin = settings.top_level_origin orelse return null;
    // The settings hooks allocate with the global's allocator.
    const key = (try top_level_origin(window)) orelse return null;
    defer window.ctx.allocator.free(key);
    return store.get(key, .simple(name));
}
