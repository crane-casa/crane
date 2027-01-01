//! Implementation for FileSystem interface (File and Directory Entries API 7.5; src/fs/entries.zig).
//!
//! Spec: https://wicg.github.io/entries-api/#filesystem

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const entries = @import("fs").entries;

pub const State = interfaces.FileSystem.State;
pub const InternalState = entries.System;

pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    return runtime.Instance.init(allocator, StateType, vtable, ctx);
}

pub fn deinit(instance: *runtime.Instance) void {
    entries.deinitSystem(instance);
}

/// Getter for name. OWNED by the binding, as every USVString result.
pub fn get_name(instance: *runtime.Instance) anyerror!runtime.USVString {
    return instance.ctx.allocator.dupe(u8, try entries.systemName(instance));
}

/// Getter for root
pub fn get_root(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return entries.rootOf(instance);
}
