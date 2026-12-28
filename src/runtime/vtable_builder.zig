//! Compile-time VTable construction for WebIDL interfaces
//!
//! This module provides compile-time utilities for building VTables from
//! interface delegate functions.
//!
//! Design:
//! - VTable is populated at compile time
//! - Method slots are filled by name matching
//! - Type-erased function pointers for polymorphism
//! - Zero runtime overhead (all resolved at compile time)
//!
//! Example usage:
//!   const delegates = .{
//!       .deinit = &Node.deinit,  // Optional: auto-extracted if present
//!       .call_appendChild = &Node.call_appendChild,
//!       .get_nodeType = &Node.get_nodeType,
//!   };
//!   const vtable = buildVTable(&delegates, "Node", NodeState);

const std = @import("std");
const Method = @import("instance.zig").Method;
const MethodMap = @import("instance.zig").MethodMap;
const VTable = @import("instance.zig").VTable;
const Instance = @import("instance.zig").Instance;

/// The key of the interface named `name` (`VTable.interface_key`): FNV-1a in
/// 32 bits, never 0. That no two interfaces share one is checked at compile
/// time where a table is made of them (the V8 adapter's interface_bindings).
pub fn interfaceKey(name: []const u8) u32 {
    var hash: u32 = 0x811C9DC5;
    for (name) |byte| hash = (hash ^ byte) *% 0x01000193;
    return if (hash == 0) 1 else hash;
}

/// Build a VTable from delegate functions using compile-time reflection
///
/// Takes a pointer to a const delegates struct. If the struct has a `.deinit` field,
/// it will be automatically extracted and used for cleanup when V8 GC collects the wrapper.
/// Uses compile-time reflection - NO Method enum required!
///
/// Example:
///   const delegates = .{
///       .deinit = &deinit,  // Auto-extracted for VTable.deinit
///       .call_appendChild = &impl.appendChild,
///       .get_nodeType = &impl.getNodeType,
///       .set_textContent = &impl.setTextContent,
///   };
///   const vtable = buildVTable(&delegates, "Node", NodeState);
///
/// The delegates must be const and have a stable address (global or static).
/// The deinit function is called when the GC collects the JS wrapper object.
/// If delegates doesn't have .deinit, defaults to null (no cleanup).
pub fn buildVTable(comptime delegates_ptr: anytype, comptime name: []const u8, comptime State: type) VTable {
    @setEvalBranchQuota(20000);
    // A program that runs no interface's steps says so in its root, and is
    // compiled in seconds. One that has them all the same is the whole browser,
    // compiled once more (GitHub #1816).
    // hasdecl: only the root of such a program declares it, pub.
    if (@hasDecl(@import("root"), "has_no_interfaces")) @compileError("this program has " ++ name ++ " in it, and its root says has_no_interfaces: the trace shows what brought it in, and that declaration's comment what to do about it");

    const PtrInfo = @typeInfo(@TypeOf(delegates_ptr));
    if (PtrInfo != .pointer) {
        @compileError("buildVTable expects a pointer to delegates struct");
    }

    const DelegatesType = PtrInfo.pointer.child;
    const delegates_info = @typeInfo(DelegatesType);

    if (delegates_info != .@"struct") {
        @compileError("delegates must be a struct");
    }

    // Auto-extract .deinit from delegates if it exists
    const deinit_fn: ?*const fn (*Instance) void = if (@hasField(DelegatesType, "deinit"))
        delegates_ptr.deinit
    else
        null;

    return VTable{
        .name = name,
        .interface_key = comptime interfaceKey(name),
        // Ancestry table: retires the assumption that every `base` sits at offset 0.
        // See Instance.stateAs and tests/runtime/state_brand_test.zig.
        .ancestors = @import("instance.zig").ancestorsOf(State),
        // Lets the free path return this state to the right size class without
        // knowing the type. Free, since State is already here.
        .state_size = @sizeOf(State),
        .state_align = @alignOf(State),
        // A node's wrapper owns a counted reference; every other type's
        // owns its instance outright (null).
        .counted = @import("lifetime.zig").countedOf(State),
        // The nodes it holds for script, traced (the wrapper redesign's P6).
        .trace_held_nodes = @import("lifetime.zig").heldNodesOf(State),
        // The object that one of its instances is a part of.
        .root_of = @import("lifetime.zig").rootFinderOf(State),
        // The attribute whose answer its objects keep for good (GitHub #2015).
        .kept_answer = comptime @import("lifetime.zig").keptAnswerOf(State),
        // The places its wrappers have for its traced edges.
        .traced_fields = comptime @import("lifetime.zig").tracedFieldsOf(State),
        // Its DOM steps by kind (dom.node_steps; lane ins653).
        .node_steps = @import("node_steps_of.zig").nodeStepsOf(State),
        // What its nodes are freed by when every level says so (dom.plain_teardown; lane parse2).
        .plain_teardown = @import("plain_teardown_of.zig").plainTeardownOf(State),
        // Whether one that is no node has nothing to end, when every level answers (GitHub #650).
        .ends_plainly = @import("plain_end_of.zig").endsPlainlyOf(State),
        // That of a row of them, when they leave their storage with their realm (GitHub #973).
        .ends_row = comptime if (@import("dead_objects.zig").placeOf(name, State) != 0) @import("plain_end_of.zig").endsRowOf(State) else null,
        // Whether such a one is its wrapper's alone.
        .lone = comptime @import("dead_objects.zig").isLone(name),
        // What that end will write, asked for ahead of its turn (GitHub #829).
        .ends_ahead = @import("plain_end_of.zig").endsAheadOf(State),
        // Whether such a one leaves its storage with its realm.
        .keeps_storage = @import("dead_objects.zig").placeOf(name, State),
        .deinit = deinit_fn,
        .methods_ptr = @ptrCast(delegates_ptr),
    };
}

/// Build a VTable with explicit deinit function
///
/// NOTE: Prefer using buildVTable() with .deinit in delegates struct instead.
/// This function is kept for backward compatibility but is no longer needed
/// since buildVTable() now auto-extracts .deinit from the delegates.
pub fn buildVTableWithDeinit(comptime delegates_ptr: anytype, comptime deinit_fn: ?*const fn (*Instance) void, comptime name: []const u8) VTable {
    @setEvalBranchQuota(20000);

    const PtrInfo = @typeInfo(@TypeOf(delegates_ptr));
    if (PtrInfo != .pointer) {
        @compileError("buildVTable expects a pointer to delegates struct");
    }

    const DelegatesType = PtrInfo.pointer.child;
    const delegates_info = @typeInfo(DelegatesType);

    if (delegates_info != .@"struct") {
        @compileError("delegates must be a struct");
    }

    return VTable{
        .name = name,
        .deinit = deinit_fn,
        .methods_ptr = @ptrCast(delegates_ptr),
    };
}

/// Helper to validate a delegate struct at compile time
///
/// Checks that all delegate function pointers are valid.
/// This is called automatically by buildVTable.
pub fn validateDelegates(comptime delegates: anytype) void {
    const DelegatesType = @TypeOf(delegates);
    const delegates_info = @typeInfo(DelegatesType);

    if (delegates_info != .@"struct") {
        @compileError("delegates must be a struct");
    }

    // Verify each field
    inline for (delegates_info.@"struct".field_names, delegates_info.@"struct".field_types) |field_name, field_type| {
        // Check that field name maps to a Method
        _ = std.meta.stringToEnum(Method, field_name) orelse {
            @compileError("Unknown method name in delegates: " ++ field_name);
        };

        // Check that field type is a function pointer
        const field_info = @typeInfo(field_type);
        if (field_info != .pointer) {
            @compileError("Delegate field must be a pointer: " ++ field_name);
        }

        if (field_info.pointer.size != .One) {
            @compileError("Delegate must be a single-item pointer: " ++ field_name);
        }

        const child_info = @typeInfo(field_info.pointer.child);
        if (child_info != .@"fn") {
            @compileError("Delegate must point to a function: " ++ field_name);
        }
    }
}

/// Build an empty VTable (for testing or base interfaces)
pub fn emptyVTable(comptime deinit: ?*const fn (*Instance) void) VTable {
    const empty_delegates = .{}; // Empty delegates struct
    return VTable{
        .deinit = deinit,
        .methods_ptr = &empty_delegates,
    };
}
