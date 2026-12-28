//! Makes Crane's startup snapshot: what the build's generator writes to a file
//! (snapshot_generator.zig), and what a test makes once more from the templates
//! of its own program, to compare (tests/v8/snapshot_made_here_test.zig).
//!
//! The blob holds V8's builtins, a PLAIN default context, and two Window contexts
//! made from Window's instance template - with no interface object built.
//! Blink's model (V8ContextSnapshotImpl, Chromium
//! bindings/modules/v8/v8_context_snapshot_impl.cc, BSD; lane tmpl1):
//!
//! 1. A SnapshotCreator with the callbacks that the snapshot names
//!    (external_references.zig): V8 writes each as its place among them, which is
//!    the same in the program that restores it.
//! 2. EventTarget's and Window's templates; Window's instance template is the
//!    global's: its internal fields, an immutable [[Prototype]], the
//!    WindowProxy's indexed handlers (`frames[i]`), Window's own members
//!    (installOwnMembersOnTemplate), and every exposed
//!    construct a Window realm always has as a LAZY DATA PROPERTY
//!    (interface_bindings.installExposedConstructs) - built when a realm's
//!    script first reads it.
//! 3. The default context (the base of every Context::New in a restored
//!    isolate): plain.
//! 4. The Window contexts, for a page that is a secure context and for one that
//!    is none (protocol_realms.WindowContext): Window's function instantiated.
//!    (Their Intl and the built-ins' toLocaleString are V8's own, from ICU: until
//!    lane icu1 the generator installed Crane's here.)
//! 5. The templates attached to the isolate snapshot (AddData), which a restored
//!    isolate takes back once (interface_bindings.takeSnapshotTemplates): its one
//!    copy of them. Every other template is made on first use.
//! 6. The blob, then its build stamp: the engine build, the digests of the
//!    tables the blob addresses by position (the constructs table, the
//!    snapshot templates' member tables, the callbacks' names) and how many
//!    callbacks there are (snapshot_loader.zig `stamp_magic`).
//!
//! What it no longer holds - every interface object, in both contexts - cost
//! every restored isolate 1.42 MB and every restored realm ~860 KB it never
//! used (tmp/plans/tmpl1-measure.md).

const std = @import("std");
const v8 = @import("ffi.zig");
const context_manager = @import("context_manager.zig");
const external_references = @import("external_references.zig");
const interface_bindings = @import("interface_bindings.zig");
const invariant = @import("invariant");
const isolate_allocator = @import("isolate_allocator.zig");
const snapshot_loader = @import("snapshot_loader.zig");
const template_registry = @import("template_registry.zig");
const WindowContext = @import("protocol_realms.zig").WindowContext;

/// Where the steps say how far they are.
pub const Log = @import("snapshot_generator_log.zig").Log;

pub const Error = error{ SnapshotCreatorFailed, IsolateFailed, ContextFailed, SnapshotCreationFailed } || std.mem.Allocator.Error;

/// The snapshot with its stamp, as the build's file has it. OWNED: `allocator`'s.
///
/// V8 is started, with the flags of snapshot_loader.initializePlatformForSnapshots:
/// with others the bytes are others. And it is the process's first isolate that the
/// snapshot is made in: the read-only heap of an earlier one would be in it.
pub fn make(allocator: std.mem.Allocator, log: *Log) Error![]u8 {
    // What the adapter keeps for the isolate - the registry its templates are in -
    // is made with an allocator of its own (isolate_allocator.zig): createAgent did
    // not make this one, and the adapter has no other to fall back on (lane alloc2,
    // queue 169). It ends after the isolate.
    var state: std.heap.ArenaAllocator = .init(allocator);
    defer state.deinit();

    external_references.registerAllExternalReferences();
    const reference_count = external_references.getExternalReferenceCount();
    log.print("The snapshot names {d} callbacks\n", .{reference_count});

    const creator = v8.v8_SnapshotCreator_New(external_references.getRuntimeExternalReferencesPtr()) orelse {
        log.print("ERROR: V8 made no SnapshotCreator\n", .{});
        return error.SnapshotCreatorFailed;
    };
    // It disposes of the isolate too.
    defer v8.v8_SnapshotCreator_Dispose(creator);
    const isolate = v8.v8_SnapshotCreator_GetIsolate(creator) orelse {
        log.print("ERROR: the SnapshotCreator has no isolate\n", .{});
        return error.IsolateFailed;
    };
    isolate_allocator.initIsolateAllocator(isolate, state.allocator(), false) catch |err| switch (err) {
        error.OutOfMemory => |e| return e,
        error.AllocatorAlreadyInitialized => |e| invariant.unexpected(e, @src()), // a new isolate
    };

    {
        v8.v8_Isolate_Enter(isolate);
        defer v8.v8_Isolate_Exit(isolate); // CreateBlob wants it exited
        // The Global handles made from here on are counted, so that they can be
        // reset before CreateBlob, which allows none. The contexts are captured by
        // then: SetDefaultContext and AddContext have what they need.
        v8.v8_Snapshot_EnableMode();
        defer v8.v8_Snapshot_DisableMode();
        defer v8.v8_Snapshot_ClearGlobalHandles();
        try fill(creator, isolate, log);
    }

    var data: ?[*]const u8 = null;
    var size: c_int = 0;
    // Clear: no compiled code, so that V8 can give the strings new hashes.
    if (!v8.v8_SnapshotCreator_CreateBlob(creator, @backingInt(v8.FunctionCodeHandling.Clear), &data, &size) or data == null) {
        log.print("ERROR: V8 made no blob\n", .{});
        return error.SnapshotCreationFailed;
    }
    defer v8.v8_Snapshot_FreeData(data);
    const blob = data.?[0..@intCast(size)];

    // The build stamp: the loader restores only a blob made by its own engine
    // build from its own tables, against the same callbacks
    // (snapshot_loader.splitStamp).
    const made = try allocator.alloc(u8, blob.len + snapshot_loader.stamp_len);
    @memcpy(made[0..blob.len], blob);
    snapshot_loader.writeStamp(made[blob.len..][0..snapshot_loader.stamp_len], reference_count, snapshot_loader.build_id);
    const tables = snapshot_loader.tablesHere();
    log.print("Blob: {d} bytes. Stamp: engine build {s}, constructs {x:0>16} ({d} entries), templates {x:0>16}, callbacks {x:0>16}\n", .{ blob.len, snapshot_loader.build_id, tables.constructs, tables.constructs_count, tables.templates, tables.references });
    return made;
}

/// What the snapshot holds, made in `isolate`, which is entered, and given to
/// `creator`.
fn fill(creator: *v8.SnapshotCreator, isolate: *v8.Isolate, log: *Log) Error!void {
    // EventTarget's template first, and registered: Window's inherits from the
    // one that is registered, or makes one of its own.
    const event_target_template = interface_bindings.EventTarget.createTemplate(isolate);
    template_registry.register("EventTarget", event_target_template, isolate);
    // Window's, whose instance template is the global's: then the global's
    // prototype chain is Window.prototype, the named properties object,
    // EventTarget.prototype, and `window instanceof Window` is true.
    const window_template = interface_bindings.Window.createTemplate(isolate);
    template_registry.register("Window", window_template, isolate);
    const global_template = v8.v8_FunctionTemplate_InstanceTemplate(window_template);

    // frames[index]: a WindowProxy's indexed properties.
    v8.v8_ObjectTemplate_SetIndexedPropertyHandlerWithDefiner(
        global_template,
        context_manager.windowIndexedPropertyGetter,
        context_manager.windowIndexedPropertySetter, // WindowProxy [[Set]] for an index
        context_manager.windowIndexedPropertyQuery,
        context_manager.windowIndexedPropertyDeleter, // WindowProxy [[Delete]] for an index
        context_manager.windowIndexedPropertyEnumerator,
        context_manager.windowIndexedPropertyDefiner, // WindowProxy [[DefineOwnProperty]] for an index
        null, // descriptor - the query's attributes and the getter's value
    );
    // No named property handler on the global itself. WebIDL puts a [Global]
    // interface's named properties on its named properties object
    // (WindowProperties, window_properties.zig), which sits in the global's
    // prototype chain - below its own properties. An interceptor here answered
    // BEFORE them, so `<div id=log>` shadowed the page's `log` function, and it
    // ran on every global identifier lookup. Named elements and child
    // navigable names are both WindowProperties' job.

    // Every Window realm's exposed constructs (WebIDL 3.7): lazy data
    // properties of the global's template, so the snapshot's context - and
    // every context restored from it - has them and builds none of them
    // (Blink: IDLMemberInstaller::InstallExposedConstructs on Window's
    // instance template). The snapshot holds no interface object: until lane
    // tmpl1 both of its contexts held all of them, and every realm restored
    // from it deserialized and replaced them - keeping both - while the
    // isolate kept the templates twice (tmp/plans/tmpl1-measure.md).
    interface_bindings.installExposedConstructs(.Window, global_template);
    // And its members, which a [Global] interface's globals have as their own
    // (WebIDL 3.7.6, 3.7.7): accessors whose functions a realm gets when something
    // reads them, and operations. Blink's snapshot has them too
    // (V8ContextSnapshotImpl, InstallInterfaceTemplates).
    interface_bindings.Window.installOwnMembersOnTemplate(.Window, global_template);
    log.print("Window's template: its members, and its constructs as lazy data properties\n", .{});

    // The DEFAULT context - the one every Context::New in a restored
    // isolate starts from (a worker or worklet realm's, a plain utility
    // global's) - plain, with nothing of the Window's: Blink's
    // V8ContextSnapshotImpl::TakeSnapshot, "SetDefaultContext(
    // v8::Context::New(isolate))". It held every interface object, and every
    // such Context::New deserialized it and copied them onto its global.
    const default_context = v8.v8_Context_New(isolate) orelse {
        log.print("ERROR: V8 made no default context\n", .{});
        return error.ContextFailed;
    };
    v8.v8_SnapshotCreator_SetDefaultContext(creator, default_context);

    // The Window contexts (what Context::FromSnapshot(isolate, index) restores),
    // each with a global that is an instance of Window's instance template: one for
    // a page that is no secure context, and one for a page that is, which has the
    // [SecureContext] members and constructs besides.
    for (std.enums.values(WindowContext)) |which| {
        const window_context = v8.v8_Context_NewWithGlobalTemplate(isolate, global_template, null) orelse {
            log.print("ERROR: V8 made no Window context\n", .{});
            return error.ContextFailed;
        };
        v8.v8_Context_Enter(window_context);
        // Window's function instantiated in the context, so the context's
        // template instantiation cache carries it: a restored realm's lazily
        // built Window interface object is then this one, whose prototype the
        // global's chain has. Instantiated only - not set up as an interface
        // object (that is each realm's, as it is first read: its [SecureContext]
        // members depend on the realm).
        if (v8.v8_FunctionTemplate_GetFunction(window_template, window_context)) |window_function| v8.v8_Function_Dispose(window_function);
        switch (which) {
            .insecure => {
                // realm-global: a context of the generator's, which has its first one
                const global = v8.v8_Context_Global(window_context) orelse return error.ContextFailed;
                defer v8.v8_Object_Dispose(global);
                interface_bindings.Window.removeSecureContextMembers(isolate, window_context, global);
            },
            .secure => interface_bindings.installSecureConstructs(.Window, window_context),
        }
        v8.v8_Context_Exit(window_context);
        const context_index = v8.v8_SnapshotCreator_AddContext(creator, window_context);
        if (context_index != @backingInt(which)) {
            log.print("ERROR: the {t} Window context went to index {d}, not {d}\n", .{ which, context_index, @backingInt(which) });
            return error.ContextFailed;
        }
    }

    // The templates those contexts were made from, attached to the isolate
    // snapshot for a restored isolate to take back once
    // (interface_bindings.snapshot_templates, takeSnapshotTemplates; Blink:
    // TakeSnapshotForWorld's AddData) - its one copy of them.
    for (interface_bindings.snapshot_templates, 0..) |name, expected_index| {
        const template = template_registry.getTemplateForIsolate(name, isolate) orelse {
            log.print("ERROR: no {s} template to attach\n", .{name});
            return error.ContextFailed;
        };
        const data_index = v8.v8_SnapshotCreator_AddFunctionTemplate(creator, template);
        if (data_index != expected_index) {
            log.print("ERROR: {s}'s template went to data index {d}, not {d}\n", .{ name, data_index, expected_index });
            return error.ContextFailed;
        }
    }
    log.print("A plain default context, {d} Window contexts, {d} templates\n", .{ std.enums.values(WindowContext).len, interface_bindings.snapshot_templates.len });
}
