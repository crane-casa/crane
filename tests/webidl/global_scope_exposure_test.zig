//! WebIDL [Exposed] for the worklet global scopes: each worklet's realm
//! installs what is exposed to its own global name and to "Worklet" (every
//! worklet global scope's [Global] lists "Worklet"), and nothing a worker or
//! a Window alone has. Pinned before installForScope relies on it - the
//! defaults included: an unknown identifier and the worker names expose
//! nothing to a worklet.

const std = @import("std");
const testing = std.testing;
const webidl = @import("webidl");
const helpers = webidl.helpers;
const GlobalScope = helpers.GlobalScope;

const worklet_scopes = [_]GlobalScope{ .PaintWorklet, .LayoutWorklet, .AnimationWorklet, .AudioWorklet };

test "every worklet global scope matches [Exposed=Worklet] and its own name, and no other" {
    for (worklet_scopes) |scope| {
        try testing.expect(scope.matchesExposure("Worklet"));
        try testing.expect(scope.matchesExposure(scope.toString()));
        try testing.expect(!scope.matchesExposure("Worker"));
        try testing.expect(!scope.matchesExposure("Window"));
        try testing.expect(!scope.matchesExposure("DedicatedWorker"));
        try testing.expect(!scope.matchesExposure("NoSuchGlobal"));
        for (worklet_scopes) |other| {
            if (other == scope) continue;
            try testing.expect(!scope.matchesExposure(other.toString()));
        }
    }
    try testing.expect(!GlobalScope.Window.matchesExposure("Worklet"));
    try testing.expect(!GlobalScope.DedicatedWorker.matchesExposure("Worklet"));
    try testing.expectEqual(GlobalScope.PaintWorklet, GlobalScope.fromString("PaintWorklet").?);
}

test "where an interface is exposed is what each scope by itself is told, for every form of [Exposed]" {
    const forms = .{
        struct {
            pub const exposed_in_all_contexts = true;
        },
        struct {
            pub const exposed_in_all_contexts = false;
            pub const extended_attributes = .{ .{ .name = "SecureContext", .value = .{} }, .{ .name = "Exposed", .value = .{ .identifier = "*" } } };
        },
        struct {
            pub const extended_attributes = .{.{ .name = "Exposed", .value = .{ .identifier = "Window" } }};
        },
        struct {
            pub const extended_attributes = .{.{ .name = "Exposed", .value = .{ .identifier = "Worker" } }};
        },
        struct {
            pub const extended_attributes = .{.{ .name = "Exposed", .value = .{ .identifier = "NoSuchGlobal" } }};
        },
        struct {
            pub const extended_attributes = .{ .{ .name = "Exposed", .value = .{ .identifier_list = [_][]const u8{ "Window", "Worklet", "ServiceWorker" } } }, .{ .name = "Exposed", .value = .{ .identifier = "*" } } };
        },
        struct {
            pub const extended_attributes = .{.{ .name = "Exposed", .value = {} }};
        },
        struct {
            pub const extended_attributes = .{.{ .name = "Transferable", .value = .{} }};
        },
        struct {},
    };
    var exposed: usize = 0;
    inline for (forms) |Form| {
        const Interface = struct {
            pub const Meta = Form;
        };
        const scopes = comptime helpers.exposureOf(Interface);
        for (std.enums.values(GlobalScope)) |scope| {
            try testing.expectEqual(helpers.isExposedIn(Interface, scope), scopes.contains(scope));
            exposed += @intFromBool(scopes.contains(scope));
        }
    }
    // Ten of everything twice, a Window, four workers, and a Window with five worklets and a worker.
    try testing.expectEqual(2 * std.enums.values(GlobalScope).len + 1 + 4 + 7, exposed);
}
