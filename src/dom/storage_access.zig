//! Storage Access API 3: whether a document below another site's page has the cookies that its site has where it is the page itself, and how it asks for them: `document.hasStorageAccess()` and
//! `document.requestStorageAccess()`.
//!
//! Who has them without asking is a setting of the Browser (cookiestore/controls.zig): everybody, as it comes, which is the text's "explicitly allows". Where it keeps them, a document asks for
//! itself: what it has then is a flag of its own (3.1, "has storage access"), that its requests, its sockets and its workers go by (`global_settings.hasStorageAccessOf`), and that the next page which it loads
//! into its frame by itself has too (3.3). The permission is the Browser's, for the pair of sites; nobody is asked where no client has said anything, and that is a refusal.
//!
//! Of the whole only cookies go by it (3.5). FedCM's connections (step 16.10) are not looked at: Crane has none.
//!
//! lint-impls: hook for Permissions
//!
//! Spec: https://privacycg.github.io/storage-access/

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const cookiestore = @import("cookiestore");

const hook = @import("hook.zig");
const document_activity = @import("document_activity.zig");
const document_internals = @import("document_internals.zig");
const document_scripts = @import("document_scripts.zig");
const global_settings = @import("global_settings.zig");
const policy_containers = @import("policy_containers.zig");

/// A permission's, as the `permissions` module names them.
pub const State = enum { granted, denied, prompt };

/// What the Browser has of the `storage-access` permission of `global`'s pair of sites (4, its key); null: nobody said anything. The Permissions interface's to answer.
pub const StateOf = *const fn (global: *runtime.Instance) error{OutOfMemory}!?State;

// process-wide: a hook, written once by crane.Process while it starts (process_start.zig) and read-only after; the Permissions interface's answer is the same function for every instance and thread
var state_of: hook.Hook(?StateOf) = .init(null);

pub fn install(answer: StateOf) void {
    state_of.install(answer);
}

/// "Has storage access" of `document`'s relevant settings object.
pub fn hasStorageAccess(document: *runtime.Instance) bool {
    const rare = (document_internals.getInternal(document) orelse return false).rareData() orelse return false;
    return rare.has_storage_access;
}

/// It has from now on. Without memory for it, it has not.
pub fn give(document: *runtime.Instance) void {
    const internal = document_internals.getInternal(document) orelse return;
    const rare = internal.ensureRareData(document) catch return;
    rare.has_storage_access = true;
}

/// The two methods: they have the same beginning and another end.
const Question = enum { has, request };

/// 3.2, `document.hasStorageAccess()`.
pub fn has(document: *runtime.Instance) !runtime.JSValue {
    return ask(document, .has);
}

/// 3.2, `document.requestStorageAccess()`.
pub fn request(document: *runtime.Instance) !runtime.JSValue {
    return ask(document, .request);
}

fn ask(document: *runtime.Instance, question: Question) !runtime.JSValue {
    const realm = document.ctx;
    // 1, 2.
    if (!document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document))) return rejected(realm, "InvalidStateError", "The document is not fully active.");
    const window = (interfaces.Document.get_defaultView(document) catch null) orelse return rejected(realm, "InvalidStateError", "The document is not fully active.");
    const settings = global_settings.of(window) orelse return rejected(realm, "InvalidStateError", "The document is not fully active.");
    // 3-6 of the one, 5-9 of the other.
    if (try refusalOf(document, window, settings, question)) |why| return switch (question) {
        .has => (try engine.createResolvedPromise(realm, .{ .boolean = false })).take(),
        .request => rejected(realm, "NotAllowedError", why),
    };
    // 7 on, 10 on: "in parallel", and a global task on the networking task source.
    const allocator = realm.allocator;
    var capability = try engine.createPromise(realm);
    errdefer engine.releasePromiseCapability(&capability);
    const promise = try engine.retainValue(realm, capability.promiseValue() orelse return error.InvalidStateError);
    errdefer promise.release();
    const answer = try allocator.create(Answer);
    answer.* = .{
        .allocator = allocator,
        .realm = realm,
        .document = .{ .instance = document, .generation = runtime.SlabAllocator.generationOf(document) },
        .window = window,
        .capability = capability,
        .question = question,
        // 15.
        .has_activation = question == .request and @import("html").user_activation.hasTransientActivation(window),
    };
    runtime.global_tasks.queueGlobalTask(window, .networking, Answer.run, answer, Answer.drop) catch Answer.drop(answer);
    return promise.take();
}

/// Why `document` may not ask at all; null: it may.
fn refusalOf(document: *runtime.Instance, window: *runtime.Instance, settings: global_settings.Settings, question: Question) error{OutOfMemory}!?[]const u8 {
    if (!settings.is_secure_context(window)) return "The document is not in a secure context.";
    if (question == .request and !(policy_containers.allowedToUse(document, .storage_access) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => false,
    })) return "The permissions policy of the document does not allow it.";
    const origin = settings.origin(window) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else "The document has no origin.";
    defer window.ctx.allocator.free(origin);
    if (std.mem.eql(u8, origin, "null")) return "The document has an opaque origin.";
    const top = (try global_settings.topLevelOriginOf(window)) orelse return "The page around the document has an opaque origin.";
    window.ctx.allocator.free(top);
    if (question == .request and document_scripts.activeSandboxingFlags(document).storage_access_by_user_activation) return "The document is in a sandbox without allow-storage-access-by-user-activation.";
    return null;
}

const Answer = struct {
    allocator: std.mem.Allocator,
    realm: runtime.Context,
    /// A weak link.
    document: struct { instance: *runtime.Instance, generation: u64 },
    /// `realm`'s global object: there as long as the realm is (`answerInRealm`).
    window: *runtime.Instance,
    capability: engine.PromiseCapability,
    question: Question,
    has_activation: bool,

    fn run(data: ?*anyopaque) void {
        const self: *Answer = @ptrCast(@alignCast(data.?));
        defer drop(self);
        _ = runtime.global_tasks.answerInRealm(self.realm, steps, self);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *Answer = @ptrCast(@alignCast(data.?));
        engine.releasePromiseCapability(&self.capability);
        self.allocator.destroy(self);
    }

    fn steps(data: ?*anyopaque) void {
        const self: *Answer = @ptrCast(@alignCast(data.?));
        // A document that was its frame's first one may have given the window to the next one meanwhile: who asked is answered all the same (html/semantics/
        // embedded-content/the-iframe-element/srcdoc-lifecycle-crash-crbug-1472607.https.html).
        const document: ?*runtime.Instance = if (runtime.SlabAllocator.generationOf(self.document.instance) == self.document.generation) self.document.instance else null;
        const window = self.window;
        const said = decide(document, window, self) catch return;
        switch (self.question) {
            .has => engine.resolvePromise(&self.capability, .{ .boolean = said }) catch {},
            // 16.1, "process permission state".
            .request => if (said) {
                if (document) |own| give(own);
                engine.resolvePromise(&self.capability, .undefined) catch {};
            } else {
                @import("html").user_activation.consume(window);
                const reason = engine.createDOMException(self.realm, "NotAllowedError", "The document may not have storage access.") catch return;
                defer reason.release();
                engine.rejectPromise(&self.capability, reason.borrow()) catch {};
            },
        }
    }

    /// 10.3 of the one, 16.3 to 16.14 of the other.
    fn decide(document: ?*runtime.Instance, window: *runtime.Instance, self: *const Answer) error{OutOfMemory}!bool {
        // "Allow" (and, 10.3.4 and 10.3.5, 16.6: nobody of another site is around it).
        const user = try userOf(window);
        if (!try isKept(window, user)) return true;
        const may = switch (self.question) {
            .has => if (document) |own| hasStorageAccess(own) else false,
            .request => true,
        };
        // 10.3.6, 16.7.
        if (try isOfTopSite(window, user.?)) return may;
        // 10.3.7, 10.3.8, 16.8, 16.9.
        const isGranted = state_of.get() orelse return false;
        return switch ((try isGranted(window)) orelse .prompt) {
            .granted => may,
            .denied => false,
            // 16.12-16.14: with a click or without one. There is nobody to ask, which is a refusal (platform.Capabilities.os_permissions).
            .prompt => false,
        };
    }
};

fn userOf(window: *runtime.Instance) error{OutOfMemory}!?cookiestore.PartitionKey {
    var user = (try global_settings.cookiePartitionOf(window)) orelse return null;
    user.has_storage_access = false;
    return user;
}

/// Whether the cookies of `window`'s document are kept from who has no storage access there.
fn isKept(window: *runtime.Instance, user: ?cookiestore.PartitionKey) error{OutOfMemory}!bool {
    const jar = global_settings.cookieJarOf(window) orelse return false;
    const url = cookiestore.RequestUrl.of(global_settings.cookieUrlOf(window) orelse return false) orelse return false;
    return jar.blocks(user, url.host);
}

fn isOfTopSite(window: *runtime.Instance, user: cookiestore.PartitionKey) error{OutOfMemory}!bool {
    return cookiestore.sameSite(window.ctx.allocator, user.top_level_site, global_settings.cookieUrlOf(window) orelse return false) catch |err| if (err == error.OutOfMemory) error.OutOfMemory else false;
}

fn rejected(realm: runtime.Context, name: []const u8, message: []const u8) !runtime.JSValue {
    const reason = try engine.createDOMException(realm, name, message);
    defer reason.release();
    return (try engine.createRejectedPromise(realm, reason.borrow())).take();
}
