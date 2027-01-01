//! DOM "activation behavior" (DOM 2.9): what an element does when a click
//! event dispatched through it is not cancelled - an `a` follows its
//! hyperlink, a checkbox toggles. Each element type's behaviour reads and
//! writes that type's state, so the type's impl installs it here, and
//! EventTarget's dispatch asks, without importing any element.
//!
//! An owner installs one `Behavior` with a brand check (`is`), since dispatch
//! holds only an EventTarget. Behaviours that need the legacy hooks - a
//! checkbox's legacy-pre-activation and legacy-canceled-activation - supply
//! them; the rest leave them null.
//!
//! Spec: https://dom.spec.whatwg.org/#eventtarget-activation-behavior
//!
//! lint-impls: hook for HTMLAnchorElement, HTMLAreaElement, HTMLButtonElement, HTMLDetailsElement, HTMLInputElement, HTMLLabelElement, SVGAElement

const std = @import("std");
const hook = @import("hook.zig");
const runtime = @import("runtime");
const node_holds = @import("node_holds.zig");
const hot = @import("invariant").hot;

/// One element type's activation behaviour.
pub const Behavior = struct {
    /// The interface that each target it is for has: no other target is asked `has`. A click asks of every node on its path, and
    /// eight calls to be told no were 100 instructions a node (GitHub #947). Null: any may have it.
    only_of: ?*const runtime.VTable = null,
    /// Whether `target` is of this type: whether it has something to do with a click `run` finds, once the click's listeners have run.
    has: *const fn (target: *runtime.Instance) bool,
    /// The activation behaviour, given the event and the node it was dispatched at - which the event's own target is not
    /// when that node is in a shadow tree: the dispatch leaves the target retargeted, or null.
    /// Whether it ends the click: it has done what it is there for. Else the next one around it has its turn (`Way`).
    run: *const fn (target: *runtime.Instance, event: *runtime.Instance, dispatched_at: *runtime.Instance) bool,
    /// Legacy-pre-activation behaviour, run before the event's listeners.
    legacy_pre_activation: ?*const fn (target: *runtime.Instance) void = null,
    /// Legacy-canceled-activation behaviour, run when the event was cancelled.
    legacy_canceled_activation: ?*const fn (target: *runtime.Instance) void = null,
};

/// The elements that a click may activate after the event's activationTarget, which is the first: those on its path farther out that are of a type with a
/// behaviour. Most clicks have none, and pay a look at the kind of each (`mayHave`; GitHub #2602).
///
/// DOM 2.9 has one activation target, chosen before any listener runs, and HTML has each button and each input be one, so that a button which does nothing ends the click on the link around it. No
/// browser does: the click goes from its target outward, once its listeners have run, until an element has done something with it (whatwg/html#10032; docs/deviations.md). What a checkbox and a radio
/// button do before the listeners (legacy-pre-activation) is the one's that the text chooses.
pub const Way = struct {
    /// The first `len` of them. (Every dispatch has one of these.)
    places: [most]node_holds.RefHold = undefined,
    len: usize = 0,

    /// (A link in a label in a link is three.)
    const most = 8;

    /// `target` is farther out on the path than the last one.
    pub fn add(self: *Way, target: *runtime.Instance) callconv(hot) void {
        if (mayHave(target)) self.addFound(target);
    }

    noinline fn addFound(self: *Way, target: *runtime.Instance) void {
        if (self.len == most or of(target) == null) return;
        self.places[self.len] = .{};
        self.places[self.len].set(target);
        self.len += 1;
    }

    pub fn release(self: *Way) callconv(hot) void {
        if (self.len != 0) self.letGo();
    }

    fn letGo(self: *Way) void {
        for (self.places[0..self.len]) |*place| place.release();
        self.len = 0;
    }

    /// `event`, dispatched at `target`, has run its listeners, and none prevented it; and the activationTarget had nothing to do with it.
    pub fn run(self: *Way, event: *runtime.Instance, target: *runtime.Instance) void {
        for (self.places[0..self.len]) |*place| {
            // (One before it may have taken it away.)
            const element = place.get() orelse continue;
            const behavior = of(element) orelse continue;
            if (behavior.run(element, event, target)) return;
        }
    }
};

const max_behaviors = 16;

const Table = struct {
    list: hook.List(Behavior, max_behaviors) = .empty,
    /// The kinds of target that a behaviour may be for (`kindOf`).
    kinds: u64 = 0,
};

/// Process-wide, written once at start-up (hook.zig).
var behaviors: hook.Hook(Table) = .init(.{});

/// One bit for the interface that `vtable` is of. Some of them share one: of what is often around something that is clicked none shares it with an interface that
/// has a behaviour ("the kinds of what is around most things have no behaviour").
fn kindOf(vtable: *const runtime.VTable) callconv(hot) u64 {
    return kindOfKey(vtable.interface_key);
}

fn kindOfKey(key: u32) callconv(hot) u64 {
    return @as(u64, 1) << @truncate(key >> 2);
}

test "the kinds of what is around most things have no behaviour" {
    var active: u64 = 0;
    for ([_][]const u8{ "HTMLAnchorElement", "HTMLAreaElement", "HTMLButtonElement", "HTMLElement", "HTMLInputElement", "HTMLLabelElement", "MathMLAnchorElement", "SVGAElement" }) |name| active |= kindOfKey(runtime.interfaceKey(name));
    for ([_][]const u8{
        "Window",             "Document",             "HTMLDocument",        "ShadowRoot",           "HTMLHtmlElement",         "HTMLBodyElement",  "HTMLDivElement",
        "HTMLSpanElement",    "HTMLParagraphElement", "HTMLHeadingElement",  "HTMLFormElement",      "HTMLFieldSetElement",     "HTMLUListElement", "HTMLOListElement",
        "HTMLLIElement",      "HTMLTableElement",     "HTMLTableRowElement", "HTMLTableCellElement", "HTMLTableSectionElement", "HTMLImageElement", "HTMLPictureElement",
        "HTMLUnknownElement", "HTMLSlotElement",      "HTMLDetailsElement",  "HTMLPreElement",       "SVGSVGElement",           "SVGGElement",      "SVGPathElement",
    }) |name| {
        errdefer std.debug.print("{s}\n", .{name});
        try std.testing.expectEqual(0, active & kindOfKey(runtime.interfaceKey(name)));
    }
}

/// Whether `target` is of a kind that may have a behaviour. No is exact.
pub fn mayHave(target: *runtime.Instance) callconv(hot) bool {
    return behaviors.read().kinds & kindOf(target.vtable) != 0;
}

/// Install `behavior`. Idempotent: installing the same behaviour again adds
/// nothing - and a behaviour is the same only if EVERY function it names is
/// the installed one's. `of` answers with the first behaviour whose check
/// accepts the target.
///
/// Not keyed by `has`: a release build folds functions with identical code
/// into one (LLVM), so two owners' checks that are distinct in Debug can share
/// an address there, and replacing the entry with the same `has` made the
/// LAST behaviour win in release builds and the first in Debug. Folding can
/// make two checks equal but never two whole behaviours that differ, so this
/// table holds what a Debug build's holds, less exact duplicates
/// (docs/lessons/debugging-equal-constants-share-one-address-in-a-release-build.md).
pub fn install(behavior: Behavior) void {
    const installed = behaviors.installing();
    if (installed.list.contains(behavior)) return;
    installed.list.append(behavior);
    installed.kinds |= if (behavior.only_of) |interface| kindOf(interface) else std.math.maxInt(u64);
}

/// The activation behaviour `target` has, or null.
pub fn of(target: *runtime.Instance) ?Behavior {
    if (!mayHave(target)) return null;
    for (behaviors.read().list.slice()) |*behavior| {
        if (behavior.only_of) |interface| if (target.vtable != interface) continue;
        if (behavior.has(target)) return behavior.*;
    }
    return null;
}

const test_vtable_methods: u8 = 0;
const test_vtable: runtime.VTable = .{ .name = "Target", .deinit = null, .methods_ptr = &test_vtable_methods };

test "a target has the behaviour whose brand check accepts it, installed once" {
    // The test's behaviour: its count lives in the test, not in the product.
    const Test = struct {
        var runs: usize = 0;
        fn has(_: *runtime.Instance) bool {
            return true;
        }
        fn run(_: *runtime.Instance, _: *runtime.Instance, _: *runtime.Instance) bool {
            runs += 1;
            return true;
        }
    };
    // The test's own empty table, given back whole at its end: this test's
    // always-true brand check must not stay for the process's later tests.
    const override = behaviors.overrideForTest(.{});
    defer override.restore();
    defer Test.runs = 0;
    // Nothing installed reads more of the target than its interface.
    var target: runtime.Instance = undefined;
    target.vtable = &test_vtable;
    try std.testing.expect(of(&target) == null);
    install(.{ .has = &Test.has, .run = &Test.run });
    install(.{ .has = &Test.has, .run = &Test.run });
    try std.testing.expectEqual(@as(usize, 1), behaviors.get().list.len);
    const behavior = of(&target) orelse return error.TestExpectedBehavior;
    try std.testing.expect(behavior.run(&target, &target, &target));
    try std.testing.expectEqual(@as(usize, 1), Test.runs);
}

test "behaviours that share a check stay two, and the first installed answers: a release build can make two checks one function" {
    // Two owners whose `has` functions have the same body are ONE function in
    // a release build. The table and the answer must be Debug's: both
    // behaviours, the first one installed first.
    const override = behaviors.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        var runs: usize = 0;
        fn has(_: *runtime.Instance) bool {
            return true;
        }
        fn run(_: *runtime.Instance, _: *runtime.Instance, _: *runtime.Instance) bool {
            runs += 1;
            return true;
        }
        fn later(_: *runtime.Instance, _: *runtime.Instance, _: *runtime.Instance) bool {
            runs += 10;
            return true;
        }
    };
    defer Test.runs = 0;
    var target: runtime.Instance = undefined;
    target.vtable = &test_vtable;
    install(.{ .has = &Test.has, .run = &Test.run });
    install(.{ .has = &Test.has, .run = &Test.later });
    const behavior = of(&target) orelse return error.TestExpectedBehavior;
    try std.testing.expect(behavior.run(&target, &target, &target));
    try std.testing.expectEqual(@as(usize, 1), Test.runs);
}
