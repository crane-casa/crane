//! Permissions 6.2: query a supported permission in this object's realm.
//! Spec: https://w3c.github.io/permissions/#query-method
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const engine = @import("engine");
const dom = @import("dom");
const permissions = @import("permissions");

pub const State = interfaces.Permissions.State;
pub const InternalState = struct {};
pub const ImplError = error{ NotImplemented, InvalidStateError, TypeError, OutOfMemory };

pub fn installHooks() void {
    dom.local_network.install(&reachesLocalNetwork);
    dom.storage_access.install(&storageAccessState);
}

/// dom.storage_access: what the Browser has of the permission of `global`'s pair of sites.
fn storageAccessState(global: *runtime.Instance) error{OutOfMemory}!?dom.storage_access.State {
    const scope = global.ctx.browserScope() orelse return null;
    const store = scope.existing(permissions.BrowserStore) orelse return null;
    const settings = dom.global_settings.of(global) orelse return null;
    const descriptor: permissions.PermissionDescriptor = .simple(.storage_access);
    const key = (try permissionKey(global.ctx, global, settings, descriptor)) orelse return null;
    defer global.ctx.allocator.free(key);
    return switch (store.get(key, descriptor) orelse return null) {
        inline else => |state| @field(dom.storage_access.State, @tagName(state)),
    };
}

/// dom.local_network: whether `global`'s settings object has one of the two
/// permissions of Local Network Access. Its state is the Browser's word for
/// its permission key; with none it is "prompt", and nobody is asked.
fn reachesLocalNetwork(global: *runtime.Instance, permission: dom.local_network.Permission) error{OutOfMemory}!bool {
    const scope = global.ctx.browserScope() orelse return false;
    const store = scope.existing(permissions.BrowserStore) orelse return false;
    const settings = dom.global_settings.of(global) orelse return false;
    const descriptor: permissions.PermissionDescriptor = .simple(switch (permission) {
        .local_network => .local_network,
        .loopback_network => .loopback_network,
    });
    const key = (try permissionKey(global.ctx, global, settings, descriptor)) orelse return false;
    defer global.ctx.allocator.free(key);
    return store.get(key, descriptor) == .granted;
}

// These legacy members remain in the pinned IDL; they are not Permissions
// query algorithms and do not fabricate grants or revoke a Browser's state.
pub fn call_revoke(instance: *runtime.Instance, permissionDesc: runtime.JSValue) anyerror!runtime.JSValue {
    _ = .{ instance, permissionDesc };
    return error.NotImplemented;
}

pub fn call_request(instance: *runtime.Instance, permissionDesc: runtime.JSValue) anyerror!runtime.JSValue {
    _ = .{ instance, permissionDesc };
    return error.NotImplemented;
}

pub fn call_query(instance: *runtime.Instance, permissionDesc: runtime.JSValue) anyerror!runtime.JSValue {
    const realm = instance.ctx;
    // Step 1. Deviation from the spec text, which checks the CURRENT settings
    // object's document: use this's RELEVANT document, as WebKit
    // Permissions::query and Gecko Permissions::Query do, including calls
    // through another window. All three browsers agree (wpt.fyi,
    // permissions/non-fully-active.https.html subtest 1: Chrome 155,
    // Firefox 157, Safari 27 pass); pinned by crane/pm-inactive.https.html.
    if (realm.isWindow()) {
        const window = relevantGlobal(realm);
        if (window == null or !dom.document_activity.fullyActive(window.?, runtime.SlabAllocator.generationOf(window.?))) {
            const reason = try engine.createDOMException(realm, "InvalidStateError", "The document is not fully active.");
            defer reason.release();
            return (try engine.createRejectedPromise(realm, reason.value)).take();
        }
    }

    // Steps 2-6: catch the whole conversion, preserving thrown values even
    // when they are undefined, null or a primitive. No descriptor survives
    // as a script object: the task owns only the converted native value.
    var conversion = Conversion{ .realm = realm, .input = permissionDesc };
    if (try engine.completionOf(realm, Conversion.run, &conversion)) |exception| {
        defer exception.release();
        return (try engine.createRejectedPromise(realm, exception.value)).take();
    }
    const descriptor = conversion.result.?;

    // Step 7. Both this owned capability and the returned owned promise must
    // survive until the caller / the queued task takes its respective part.
    var capability = try engine.createPromise(realm);
    errdefer engine.releasePromiseCapability(&capability);
    engine.promiseAnswerComes(&capability);
    const promise = try engine.retainValue(realm, capability.promiseValue().?);
    errdefer promise.release();
    const task = try realm.allocator.create(QueryTask);
    errdefer realm.allocator.destroy(task);
    task.* = .{
        .allocator = realm.allocator,
        .realm = realm,
        .capability = capability,
        .descriptor = descriptor,
        .asked = try .now(realm, descriptor),
    };
    // Step 8: create the status in the task, so no native platform object is
    // held across turns. enqueue takes the record, including on queue drop.
    enqueue(realm, task);
    return promise.take();
}

const Conversion = struct {
    realm: runtime.Context,
    input: runtime.JSValue,
    result: ?permissions.PermissionDescriptor = null,

    fn run(data: ?*anyopaque) engine.Error!void {
        const self: *Conversion = @ptrCast(@alignCast(data.?));
        // The IDL argument is object; the dictionary requires a name.
        if (engine.typeOf(self.realm, self.input) != .object) return error.TypeError;
        const name = try self.readName();
        var descriptor = permissions.PermissionDescriptor.simple(name);
        // Step 5 deviation: all three engines convert plain descriptors
        // once. Gecko and WebKit also convert camera/push only once (no
        // panTiltZoom/userVisibleOnly reads). Only MIDI is converted twice
        // by both supporting engines, Blink and Gecko; WPT midi-permission
        // pins it. Sources: dom/permission/Permissions.cpp (Gecko),
        // Modules/permissions/Permissions.cpp (WebKit), and Blink's
        // modules/permissions/permission_utils.cc, ParsePermissionDescriptor.
        if (name == .midi) {
            // Both engines validate the second name but retain the kind
            // selected by the first conversion, even when that name changes.
            _ = try self.readName();
            descriptor = permissions.PermissionDescriptor.midi((try engine.getPropertyBoolean(self.realm, self.input, "sysex")) orelse false);
        }
        // Clipboard API 9's ClipboardPermissionDescriptor, by step 5: the
        // name is read again. Blink, which alone supports the two names, does
        // so too.
        if (name == .clipboard_read or name == .clipboard_write) {
            _ = try self.readName();
            descriptor = .clipboard(name, (try engine.getPropertyBoolean(self.realm, self.input, "allowWithoutGesture")) orelse false);
        }
        self.result = descriptor;
    }

    fn readName(self: *Conversion) engine.Error!permissions.PermissionName {
        const value = try engine.getProperty(self.realm, self.input, "name");
        defer value.release();
        if (engine.typeOf(self.realm, value.value) == .undefined) return error.TypeError;
        const name = try engine.convertToDOMString(self.realm, value.value, self.realm.allocator);
        defer self.realm.allocator.free(name);
        // Step 4, and the supporting engines' enum conversion for MIDI's
        // second read: exact comparison, including embedded NULs.
        return permissions.query.supportedName(name) orelse error.TypeError;
    }
};

fn relevantGlobal(realm: runtime.Context) ?*runtime.Instance {
    const record = realm.getRealm() orelse return null;
    return @ptrCast(@alignCast(record.global_object orelse return null));
}

fn queryState(secure: bool, is_top_level_origin: bool, descriptor: permissions.PermissionDescriptor) permissions.PermissionState {
    // (Step 4 is `isAllowedByPolicy`, asked before.)
    // Steps 5-7 are the status's construction: it reads and subscribes to
    // the Browser's overrides atomically with its generated permission key.
    // Step 8. TODO(platform recipes step 7): once it supplies Requester,
    // use platform.platformPermissionState(browser,
    // &html.platform_state.requester(realm, id), &descriptor) inside
    // if (platform.capabilities.os_permissions != .unsupported).
    const state = permissions.query.defaultStateOf(descriptor.name, secure, is_top_level_origin);
    return permissions.query.resultState(descriptor, state);
}

/// The policy-controlled feature of the permission `name` (Permissions 5.1 step 4); null for one that has none.
fn policyFeatureOf(name: permissions.PermissionName) ?dom.policy_containers.permissions_policy.Feature {
    return switch (name) {
        .geolocation => .geolocation,
        .midi => .midi,
        .camera => .camera,
        .microphone => .microphone,
        .screen_wake_lock => .screen_wake_lock,
        .clipboard_read => .clipboard_read,
        .clipboard_write => .clipboard_write,
        .local_network, .local_network_access => .local_network,
        .loopback_network => .loopback_network,
        else => null,
    };
}

/// Permissions 5.1 step 4: whether `global`'s document, if it has one, is "allowed to use" the feature that `name` is the permission of. One that is not has
/// "denied", whatever anybody has granted the page. It is a question and no use, so nothing is reported.
fn isAllowedByPolicy(global: *runtime.Instance, name: permissions.PermissionName) bool {
    const feature = policyFeatureOf(name) orelse return true;
    if (!global.ctx.isWindow()) return true;
    const document = interfaces.Window.get_document(global) catch return true;
    return dom.policy_containers.allowedToUseWith(document, feature, .{ .report = false }) catch false;
}

/// Permissions 5.1 step 5 and each feature's key generator. A missing or
/// opaque top-level origin has no representable key yet; never collapse
/// distinct opaque origins into the serialized string "null".
fn permissionKey(realm: runtime.Context, global: *runtime.Instance, settings: dom.global_settings.Settings, descriptor: permissions.PermissionDescriptor) error{OutOfMemory}!?[]u8 {
    const origin_of = settings.top_level_origin orelse return null;
    const top = (try origin_of(global)) orelse return null;
    if (descriptor.name != .storage_access) return top;
    defer realm.allocator.free(top);
    // Storage Access 4: a (top-level site, requester site) pair, rather
    // than the default permission key's top-level origin.
    const origin = settings.origin(global) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    defer realm.allocator.free(origin);
    const sites = @import("html").agent_clusters;
    const top_site = sites.siteOf(realm.allocator, top) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    defer realm.allocator.free(top_site);
    const requester_site = sites.siteOf(realm.allocator, origin) catch |err| return if (err == error.OutOfMemory) error.OutOfMemory else null;
    defer realm.allocator.free(requester_site);
    return try std.mem.concat(realm.allocator, u8, &.{ top_site, "\x00", requester_site });
}

/// What a query finds as the page asks (step 8: the steps run in parallel from the call on). A change after that is one that the page hears of: read in the
/// task, which a client's command may come before, it was the first state, and no `change` told of it (GitHub #2672). Chrome's browser process has the
/// page's question first, for it was sent first.
const Asked = struct {
    /// The permission key. OWNED; null: nobody can say anything of it.
    key: ?[]u8 = null,
    /// What it is where nobody has said anything.
    fallback: permissions.PermissionState,
    state: permissions.PermissionState,

    fn now(realm: runtime.Context, descriptor: permissions.PermissionDescriptor) error{OutOfMemory}!Asked {
        // Permission state 5.1 step 2: read the settings' secure-context
        // flag once for both the key and fallback. The Window hook computes
        // it from the document and ancestors.
        const global = relevantGlobal(realm);
        const settings = if (global) |g| dom.global_settings.of(g) else null;
        const secure = if (settings) |s| s.is_secure_context(global.?) and isAllowedByPolicy(global.?, descriptor.name) else false;
        const key = if (secure) try permissionKey(realm, global.?, settings.?, descriptor) else null;
        const is_top_level_origin = if (global) |g| dom.global_settings.hasTopLevelOrigin(g) catch false else false;
        const fallback = queryState(secure, is_top_level_origin, descriptor);
        const store = if (key != null) if (realm.browserScope()) |scope| scope.existing(permissions.BrowserStore) else null else null;
        const said = if (store) |its| its.get(key.?, descriptor) else null;
        return .{ .key = key, .fallback = fallback, .state = permissions.query.resultState(descriptor, said orelse fallback) };
    }
};

/// The feature task owns only a capability, its existing runtime Context,
/// and values: the descriptor, and what was there as the page asked. It holds no Instance.
const QueryTask = struct {
    allocator: std.mem.Allocator,
    realm: runtime.Context,
    capability: engine.PromiseCapability,
    descriptor: permissions.PermissionDescriptor,
    asked: Asked,

    fn run(data: ?*anyopaque) void {
        const self: *QueryTask = @ptrCast(@alignCast(data.?));
        defer self.finish();
        _ = runtime.global_tasks.answerInRealm(self.realm, steps, self);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *QueryTask = @ptrCast(@alignCast(data.?));
        self.finish();
    }

    fn steps(data: ?*anyopaque) void {
        const self: *QueryTask = @ptrCast(@alignCast(data.?));
        // 8.1-8.3 and 6.3.1: EventTarget construction, [[query]], name and
        // the computed state, all in the Permissions object's relevant realm.
        const status = interfaces.PermissionStatus.initWith(self.allocator, self.realm, .{
            .permission_descriptor = self.descriptor,
            .permission_state = self.asked.fallback,
            .permission_asked = self.asked.state,
            .permission_key_owner = &self.asked.key,
        }) catch {
            engine.rejectPromise(&self.capability, runtime.JSValue.fromStringRef("Permission status allocation failed")) catch {};
            return;
        };
        // 8.4. resolvePromise uses the wrapper in the promise's realm.
        engine.resolvePromise(&self.capability, .{ .instance = status }) catch {};
    }

    fn finish(self: *QueryTask) void {
        engine.releasePromiseCapability(&self.capability);
        if (self.asked.key) |key| self.allocator.free(key);
        self.allocator.destroy(self);
    }
};

fn enqueue(realm: runtime.Context, task: *QueryTask) void {
    // Permissions query() step 8.4: "queue a global task on the permissions
    // task source with this's relevant global object", in an answer's form:
    // held with a page that is kept, and given to a removed frame's window
    // too, as in Safari (runtime.global_tasks; GitHub #156). No loop (a
    // context built for tests): the steps run now.
    runtime.global_tasks.queueAnswer(realm, .permissions, QueryTask.run, task, QueryTask.drop) catch QueryTask.run(task);
}
