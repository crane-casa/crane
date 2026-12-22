//! node650 (GitHub #650): a member's FunctionTemplate is made once in an
//! isolate, and each realm makes its function from it.
//!
//! Crane made one for every realm that installed the member: a page's window
//! was 398 templates, a frame's 398 more, a namespace's functions 184. V8
//! numbers a template at its first instantiation in an isolate, keeps the
//! first 1,024 in each realm's array and hashes the rest
//! (TemplateInfo::kFastTemplateInstantiationsCacheSize), so by a page's first
//! script the array was spent on templates no other realm would ever use, and
//! the interfaces the page made objects of were looked up in the hash table:
//! 350 instructions more for each `new Event('x')`.
//!
//! Blink's templates are the isolate's (V8PerIsolateData::
//! FindV8TemplateMap), a member's included, and the realm decides what of an
//! interface it installs (IDLMemberInstaller, InstallConditionalFeatures);
//! Gecko and WebKit describe members in static tables (JSPropertySpec,
//! HashTable) that no realm copies.
//!
//! What a realm has is decided as it installs a member, never kept in the
//! template: a secure and an insecure realm of one isolate each show their
//! own, in either order.

const std = @import("std");
const testing = std.testing;
const engine = @import("engine");
const runtime = @import("runtime");
const v8 = @import("v8");
const ffi = v8.ffi;
const page_mod = @import("evt657_page.zig");
const Page = page_mod.Page;

fn templatesMade(page: *const Page) u64 {
    return ffi.v8_Debug_FunctionTemplatesMade(@ptrCast(@alignCast(page.agent)));
}

/// Reaches one member of each kind the binding installs realm by realm - the
/// Window's are installed as the realm is made - so that each is installed.
/// `Image` is made at its first read; only a window with a document constructs
/// one, and these realms have none.
const touch_members =
    \\(() => {
    \\  console.time.name; CSS.escape('a');
    \\  AbortSignal.abort();
    \\  for (const pair of new Headers([['a', '1']])) pair;
    \\  new Highlight().size;
    \\  ReadableStream.prototype.values;
    \\  Image.name;
    \\  return 'ok';
    \\})()
;

test "node650: a second realm and a navigation ask the isolate for no function template" {
    var page = try Page.make();
    defer page.end();
    try page_mod.ok(page.realm, touch_members);
    const first = templatesMade(&page);
    try testing.expect(first > 0);

    // A same-origin frame's realm.
    const frame = try page.realmWith(.{});
    var frame_ended = false;
    errdefer if (!frame_ended) engine.destroyWindowRealm(frame, .global_detached);
    try page_mod.ok(frame, touch_members);
    try testing.expectEqual(first, templatesMade(&page));

    // The frame navigates: a new Window behind the same WindowProxy.
    const next = try page.realmWith(.{ .global_this = .{ .window_proxy_of = frame } });
    defer engine.destroyWindowRealm(next, .global_detached);
    engine.destroyWindowRealm(frame, .global_detached);
    frame_ended = true;
    try page_mod.ok(next, touch_members);
    try testing.expectEqual(first, templatesMade(&page));
}

test "node650: each realm's function for a member is its own, and one" {
    var page = try Page.make();
    defer page.end();
    const frame = try page.frameRealm();
    const theirs = try page_mod.global(frame, "globalThis");
    defer ffi.v8_Global_Dispose(theirs);
    try page_mod.setGlobal(page.realm, "frame", theirs);
    try page_mod.ok(page.realm,
        \\(() => {
        \\  const own = (w, name) => Object.getOwnPropertyDescriptor(w, name);
        \\  const pairs = [
        \\    ['close', w => w.close],
        \\    ['get name', w => own(w, 'name').get],
        \\    ['set name', w => own(w, 'name').set],
        \\    ['console.log', w => w.console.log],
        \\    ['AbortSignal.abort', w => w.AbortSignal.abort],
        \\    ['Headers entries', w => w.Headers.prototype.entries],
        \\  ];
        \\  for (const [what, of] of pairs) {
        \\    if (of(window) === of(frame)) return what + ' is shared';
        \\    if (of(window) !== of(window)) return what + ' is two';
        \\    if (Object.getPrototypeOf(of(window)) !== Function.prototype) return what + ' is not of the page';
        \\    if (Object.getPrototypeOf(of(frame)) !== frame.Function.prototype) return what + ' is not of the frame';
        \\  }
        \\  // Each runs on the window it is asked for.
        \\  window.name = 'page'; frame.name = 'frame';
        \\  if (own(window, 'name').get.call(frame) !== 'frame') return 'the getter reads its own realm';
        \\  return window.name === 'page' ? 'ok' : window.name;
        \\})()
    );
}

/// `caches` ([SecureContext], the window's own), `locks` ([SecureContext], a
/// prototype's) and `fetch` (everywhere).
const exposure_probe =
    \\[typeof Object.getOwnPropertyDescriptor(self, 'caches')?.get, 'locks' in Navigator.prototype,
    \\ typeof Object.getOwnPropertyDescriptor(self, 'fetch').value].join()
;
const secure_answer = "function,true,function";
const insecure_answer = "undefined,false,function";

test "node650: a secure and an insecure realm of one isolate each show their own members, whichever was first" {
    for ([_]bool{ true, false }) |secure_first| {
        var page = try Page.makeWith(.{ .secure_context = secure_first });
        defer page.end();
        try page_mod.expect(page.realm, exposure_probe, if (secure_first) secure_answer else insecure_answer);
        const other = try page.realmWith(.{ .secure_context = !secure_first });
        defer engine.destroyWindowRealm(other, .global_detached);
        try page_mod.expect(other, exposure_probe, if (secure_first) insecure_answer else secure_answer);
        // And a realm like the first, after the other's.
        const again = try page.realmWith(.{ .secure_context = secure_first });
        defer engine.destroyWindowRealm(again, .global_detached);
        try page_mod.expect(again, exposure_probe, if (secure_first) secure_answer else insecure_answer);
        try page_mod.expect(page.realm, exposure_probe, if (secure_first) secure_answer else insecure_answer);
    }
}

test "node650: the bridge and the adapter agree on a member function's layout" {
    const F = ffi.MemberFunction;
    var layout: [8]usize = undefined;
    ffi.v8_MemberFunction_Layout(&layout);
    try testing.expectEqualSlices(usize, &.{
        @sizeOf(F),
        @offsetOf(F, "name"),
        @offsetOf(F, "cache_key"),
        @offsetOf(F, "name_length"),
        @offsetOf(F, "cache_key_length"),
        @offsetOf(F, "length"),
        @offsetOf(F, "kind"),
        @offsetOf(F, "accepts_any_receiver"),
    }, &layout);
}

fn answerSeven(info: *const ffi.FunctionCallbackInfo) callconv(.c) void {
    ffi.FunctionCallbackInfo.v8_FunctionCallbackInfo_SetReturnValueInt32(info, 7);
}

test "node650: one constant for a member's description, another for another's" {
    const operation = ffi.MemberFunction.of(.{ .kind = .operation, .name = "node650", .callback = answerSeven });
    try testing.expectEqual(operation, ffi.MemberFunction.of(.{ .kind = .operation, .name = "node650", .callback = answerSeven }));
    try testing.expect(operation != ffi.MemberFunction.of(.{ .kind = .getter, .name = "node650", .callback = answerSeven }));
    try testing.expect(operation != ffi.MemberFunction.of(.{ .kind = .operation, .name = "node650", .callback = answerSeven, .length = 1 }));
    try testing.expectEqualStrings("node650", operation.name[0..@intCast(operation.name_length)]);
}
