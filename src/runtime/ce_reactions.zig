//! [CEReactions] reaches the HTML owner without importing its implementation.
//!
//! HTML 4.13.6: a [CEReactions] member pushes an element queue, runs its steps, and pops the queue, invoking what was
//! put in it. The bracket is around every appendChild and every attribute set, and with no custom element concerned the
//! queue stays empty. So a Window realm's member counts its scope up and down here, in the reactions stack's own count
//! (infra.ReactionScopes, found from the realm in one load), and the stack's code (html/custom_elements) runs only when
//! a reaction was queued. Blink, WebKit and Gecko make the queue lazily too: CEReactionsScope::EnqueueToCurrentQueue
//! pushes it, CustomElementReactionStack::m_queue starts null, AutoCEReaction enters the stack and creates no queue.
const infra = @import("infra");
const hot = @import("invariant").hot;
const Instance = @import("instance.zig").Instance;
const Agent = @import("engine_types.zig").Agent;
const Hook = @import("process").Hook;

/// Borrowed agent-owned state captured before the member can run script.
/// A null `scopes` needs no pop. An empty definition set still tracks
/// depth. This never keeps the member's receiver or its realm.
pub const Scope = struct {
    agent: ?*Agent = null,
    scopes: ?*infra.ReactionScopes = null,
};

pub const Hooks = struct {
    begin: *const fn (?*Instance) Scope,
    end: *const fn (Scope) void,
    /// Invoke the one reaction that a direct writer of the stack's agent owes (`settle`).
    settle: *const fn (*infra.ReactionScopes) void,
};
// process-wide: immutable function pointers installed once before Browsers start; each call resolves its own relevant agent, so threads and Browsers share no reaction state
var hooks: Hook(?Hooks) = .init(null);

/// CustomElementRegistry installs this while the process starts; the slot
/// refuses any other write (`Hook`, the process module).
pub fn install(implementation: Hooks) void {
    hooks.install(implementation);
}

/// [CEReactions] step 1: push an element queue on the relevant agent's stack - `instance`'s, or a static member's
/// current realm's.
pub fn begin(instance: ?*Instance) callconv(hot) Scope {
    if (instance) |object| {
        if (object.ctx.reaction_scopes) |scopes| {
            scopes.depth += 1;
            return .{ .agent = object.ctx.agent, .scopes = scopes };
        }
    }
    return beginInOwner(instance);
}

/// The realm holds no stack (a worker's, a ShadowRealm's, a static member's): the owner finds it.
fn beginInOwner(instance: ?*Instance) Scope {
    return (hooks.get() orelse return .{}).begin(instance);
}

/// [CEReactions] steps 3 and 4: pop the queue, and invoke what is in it.
pub fn end(scope: Scope) callconv(hot) void {
    const scopes = scope.scopes orelse return;
    // Looked at after the steps, whatever ran in them: script inside this very member may have defined the first
    // custom element, and the reaction it caused is in this scope's queue.
    if (!scopes.has_records) {
        scopes.depth -= 1;
        return;
    }
    endInOwner(scope);
}

fn endInOwner(scope: Scope) void {
    (hooks.get() orelse return).end(scope);
}

/// [CEReactions] for a member that opened no scope: a direct writer, which runs no script, leaves the reaction of the attribute
/// it changed to its exit (gc_integration.zig `Owing.change`), in the stack whose scopes are `stack`.
pub fn settle(stack: *infra.ReactionScopes) void {
    (hooks.get() orelse return).settle(stack);
}

/// `function` inside the bracket: a member's steps, whose first parameter is the instance the queue's agent is found by.
/// For a member whose function is its impl's own (webidl/codegen/held_results.zig); an ordinary member's generated
/// delegate has the bracket in its body.
pub fn reacting(comptime function: anytype) @TypeOf(function) {
    const signature = @typeInfo(@TypeOf(function)).@"fn";
    const P = signature.param_types;
    const R = signature.return_type.?;
    return switch (P.len) {
        1 => struct {
            fn steps(a: P[0].?) R {
                const scope = begin(a);
                defer end(scope);
                return function(a);
            }
        }.steps,
        2 => struct {
            fn steps(a: P[0].?, b: P[1].?) R {
                const scope = begin(a);
                defer end(scope);
                return function(a, b);
            }
        }.steps,
        3 => struct {
            fn steps(a: P[0].?, b: P[1].?, c: P[2].?) R {
                const scope = begin(a);
                defer end(scope);
                return function(a, b, c);
            }
        }.steps,
        4 => struct {
            fn steps(a: P[0].?, b: P[1].?, c: P[2].?, d: P[3].?) R {
                const scope = begin(a);
                defer end(scope);
                return function(a, b, c, d);
            }
        }.steps,
        else => @compileError("CEReactions.reacting: a member of more than three arguments"),
    };
}

/// A stack's owner for these tests: what `instance.state` points at.
const TestOwner = struct {
    scopes: infra.ReactionScopes = .{},
    begins: usize = 0,
    ends: usize = 0,
    settled: usize = 0,

    const steps: Hooks = .{ .begin = enter, .end = leave, .settle = pay };

    fn enter(instance: ?*Instance) Scope {
        const object = instance orelse return .{};
        const self: *TestOwner = @ptrCast(@alignCast(object.state));
        self.begins += 1;
        self.scopes.depth += 1;
        return .{ .scopes = &self.scopes };
    }
    fn leave(scope: Scope) void {
        const self: *TestOwner = @alignCast(@fieldParentPtr("scopes", scope.scopes.?));
        self.ends += 1;
        self.scopes.depth -= 1;
    }
    fn pay(scopes: *infra.ReactionScopes) void {
        const self: *TestOwner = @alignCast(@fieldParentPtr("scopes", scopes));
        self.settled += 1;
    }
};

test "a reaction scope survives destruction of the original receiver" {
    const testing = @import("std").testing;
    const override = hooks.overrideForTest(TestOwner.steps);
    defer override.restore();
    var owner: TestOwner = .{};
    var realm = try @import("context.zig").createNullContext(testing.allocator);
    defer realm.deinit();
    const receiver = try testing.allocator.create(Instance);
    receiver.* = .{ .vtable = undefined, .ctx = &realm, .state = &owner };
    const scope = begin(receiver);
    try testing.expectEqual(@as(usize, 1), owner.scopes.depth);
    testing.allocator.destroy(receiver);
    end(scope);
    try testing.expectEqual(@as(usize, 0), owner.scopes.depth);
    end(begin(null));
    // A realm that names no stack: the owner counts the scope, and one with nothing queued ends here.
    try testing.expectEqual(@as(usize, 1), owner.begins);
    try testing.expectEqual(@as(usize, 0), owner.ends);
    // What a direct writer owes is the owner's, by the stack alone.
    settle(&owner.scopes);
    try testing.expectEqual(@as(usize, 1), owner.settled);
}

test "a realm's own stack counts a scope with no call to the owner, which runs only once a reaction was queued" {
    const testing = @import("std").testing;
    const override = hooks.overrideForTest(TestOwner.steps);
    defer override.restore();
    var owner: TestOwner = .{};
    var realm = try @import("context.zig").createNullContext(testing.allocator);
    defer realm.deinit();
    realm.reaction_scopes = &owner.scopes;
    var receiver: Instance = .{ .vtable = undefined, .ctx = &realm, .state = &owner };
    const outer = begin(&receiver);
    const inner = begin(&receiver);
    try testing.expectEqual(@as(usize, 2), owner.scopes.depth);
    end(inner);
    try testing.expectEqual(@as(usize, 1), owner.scopes.depth);
    try testing.expectEqual(@as(usize, 0), owner.begins + owner.ends);
    // The outer scope's steps queued one: its end is the owner's.
    owner.scopes.has_records = true;
    end(outer);
    try testing.expectEqual(@as(usize, 0), owner.begins);
    try testing.expectEqual(@as(usize, 1), owner.ends);
    try testing.expectEqual(@as(usize, 0), owner.scopes.depth);
}
