//! The callbacks that Crane's snapshot names, and where this program has them.
//!
//! V8 writes a callback into a snapshot as its place in a table of addresses,
//! and reads it back through the table of the program that restores it
//! (v8::Isolate::CreateParams::external_references). So the program that makes
//! the snapshot and each that restores it have the same callbacks in the same
//! places: `registerAllExternalReferences` writes the table for all of them, one
//! callback after the other, in one order.
//!
//! The table has the callbacks that the snapshot can name, and no other: those
//! of the templates it holds (interface_bindings.snapshot_templates) and of the
//! global it is made with. Every other template a program makes for itself, and
//! V8 asks the table about nothing in it. (Until GitHub #1816 it had every
//! callback of every interface, 9,234 of them, from the time when a snapshot
//! held every interface object.) One that is missing ends the generator: V8 says
//! "Unknown external reference" and no snapshot is written.
//!
//! Each is registered with its name, and the table's layout - the names in their
//! order - is in the snapshot's stamp (snapshot_loader.zig `Tables.references`):
//! a program with another layout refuses the snapshot when it starts. Addresses
//! are in no stamp. They differ between builds, and an optimizer gives two
//! functions that do the same one address: such a pair keeps its two places, and
//! V8 names the first ("This can happen due to ICF. See
//! http://crbug.com/726896.", src/codegen/external-reference-encoder.cc).

const std = @import("std");
const v8 = @import("ffi.zig");

/// The most entries that the table has room for, its terminator among them:
/// Window's 400 callbacks are most of what it holds.
const capacity = 1024;

/// The process's external reference table, null-terminated at
/// `runtime_registration.count`: what V8 resolves a snapshot's callbacks against, by
/// index. Filled by `registerAllExternalReferences` - the engine's start
/// (protocol_agents.initializeEngine, through usableSnapshot) or the snapshot
/// generator - while no isolate exists, and only read after: every isolate
/// is made with a pointer to it (V8's CreateParams::external_references,
/// "must outlive the isolate").
// process-wide: V8's external reference table - one per process, because the process's one snapshot names every callback by its index in it and every isolate restores against it; written only by the engine's start (or the snapshot generator) while no isolate exists, read-only while any isolate lives.
var runtime_refs: [capacity]isize = @splat(0);
// process-wide: the length of V8's external reference table (runtime_refs) and the digest of its layout; written with it by the engine's start while no isolate exists, read-only after.
var runtime_registration: Registration = .{};

/// How far the table is filled, and with what: its length, and a digest of its
/// layout - each callback's name in its turn, never an address. A snapshot is
/// stamped with the layout it was made against and restored only against the same
/// one: with one callback more in one place and one less in another, or two in each
/// other's place, the length is the same, and V8 would call one for the other
/// (GitHub #105, #1816).
pub const Registration = struct {
    count: usize = 0,
    /// FNV-1a 64 over the names so far (`layoutDigest` adds the final length).
    layout: u64 = std.hash.Fnv1a_64.init().value,

    /// The layout's digest with the table's final length folded in.
    pub fn layoutDigest(self: Registration) u64 {
        var h: std.hash.Fnv1a_64 = .{ .value = self.layout };
        foldCount(&h, self.count);
        return h.final();
    }

    /// The next callback is `name`.
    pub fn add(self: *Registration, name: []const u8) void {
        var h: std.hash.Fnv1a_64 = .{ .value = self.layout };
        foldCount(&h, name.len);
        h.update(name);
        self.layout = h.final();
        self.count += 1;
    }

    fn foldCount(h: *std.hash.Fnv1a_64, n: usize) void {
        var bytes: [8]u8 = undefined;
        std.mem.writeInt(u64, &bytes, n, .little);
        h.update(&bytes);
    }
};

/// Whether this program is the snapshot generator, which gives V8 the address of
/// each callback that the snapshot names and runs none of them. There such a
/// callback has no steps: its first statement is
///
///     if (comptime external_references.names_only) external_references.called(@src());
///
/// and the compiler reads no further. So no interface comes into that program, and
/// it is compiled in seconds. With the steps it was the whole browser, compiled a
/// second time beside every test program and every release (GitHub #1816). One
/// that has not the line brings its steps with it, and the compiler says so
/// (snapshot_generator.zig `has_no_interfaces`).
// hasdecl: the generator's root declares it, pub, and no other program's.
pub const names_only = @hasDecl(@import("root"), "has_no_interfaces");

/// What such a callback does if V8 calls it while the snapshot is made.
pub fn called(comptime callback: std.builtin.SourceLocation) noreturn {
    @panic("the snapshot generator called " ++ callback.fn_name ++ " of " ++ callback.file ++ ", which has no steps there (external_references.zig names_only)");
}

/// The callback at `address` takes the table's next place, by its `name`:
/// "Owner.function". One whose address the table has already takes a place all the
/// same: which callbacks share an address is the optimizer's doing, and the table
/// is the same in every build.
pub fn register(name: []const u8, address: usize) void {
    // One place stays for the terminator.
    if (runtime_registration.count + 1 >= capacity) std.debug.panic("the snapshot names more callbacks than the {d} that external_references.zig has room for", .{capacity});
    runtime_refs[runtime_registration.count] = @intCast(address);
    runtime_registration.add(name);
    runtime_refs[runtime_registration.count] = 0;
}

/// Empty the table, before it is filled again (the engine's start, with no
/// isolate alive).
pub fn clearRuntimeReferences() void {
    runtime_registration = .{};
    runtime_refs[0] = 0;
}

/// Fill the table: the snapshot generator before it makes the snapshot, every
/// other program before it offers one to V8.
pub fn registerAllExternalReferences() void {
    clearRuntimeReferences();
    // Window's template: its global's interceptors and access check, its lazy
    // constructs, and the named properties object between it and EventTarget's.
    @import("window_properties.zig").registerExternalReferences();
    @import("context_manager.zig").registerExternalReferences();
    @import("cross_origin.zig").registerExternalReferences();
    @import("global_constructor_handler.zig").registerExternalReferences();
    // And what the binding of each of the interfaces puts in its own.
    const interfaces = @import("interfaces");
    inline for (@import("interface_bindings.zig").snapshot_templates) |name| {
        // hasdecl: a name of snapshot_templates is a generated interface or window_properties.template_name.
        if (comptime !@hasDecl(interfaces, name)) continue;
        @import("interface.zig").V8Interface(@field(interfaces, name)).registerExternalReferences();
    }
}

/// The table, for V8: null-terminated. Reads only - every isolate's creation asks
/// for it, from any thread.
pub fn getRuntimeExternalReferencesPtr() [*]const isize {
    return &runtime_refs;
}

/// The table with its terminator.
pub fn getRuntimeExternalReferences() []const isize {
    return runtime_refs[0 .. runtime_registration.count + 1];
}

/// How many callbacks the table has.
pub fn getExternalReferenceCount() usize {
    return runtime_registration.count;
}

/// The digest of the table's layout (`Registration.layoutDigest`): what a
/// snapshot's stamp carries.
pub fn getLayoutDigest() u64 {
    return runtime_registration.layoutDigest();
}
