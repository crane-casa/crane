//! An attribute whose answer its object keeps for good (`runtime.KeptAnswer`: ImageData's `data`), read by V8 itself.
//!
//! A getter of the binding is a call out of JavaScript, about 45 ns. A loop over the pixels of an ImageData that reads `imageData.data` in its body makes one for
//! each byte that it touches: 22,000 for a picture of 50 by 50 in MotionMark's Images, a millisecond of it (GitHub #2015).
//!
//! What V8 has for such an answer does not help: it reads a cached private property (FunctionTemplate::NewWithCache, `window.document`'s) from the object that
//! holds the accessor alone (objects/lookup.cc LookupCachedProperty, compiler/access-info.cc), and WebIDL 3.7.6 puts this one on the prototype. A fast API call
//! returns no object (v8-fast-api-calls.h). Blink and WebKit define `data` as a property of the ImageData itself (core/html/canvas/image_data.cc
//! ImageData::AssociateWithWrapper; bindings/js/JSImageDataCustom.cpp toJSNewlyCreated) and so fail the web test that asks it to be inherited; Gecko keeps the
//! accessor, and its compiler reads the reserved slot (dom/webidl/ImageData.webidl [Cached, Constant]).
//!
//! Here the accessor stays where it is, and its getter is a function of the realm's own language: it reads a private field that the object got as its wrapper was
//! made, which V8's compilers turn into one load, and asks the binding's getter where there is none - for another object, which throws as before, and for one of
//! another realm or of an isolated world. No script can see the field (ECMA-262 PrivateFieldAdd, by a class whose base returns the object), and nothing that
//! script can change is asked for: `super` finds the binding's getter on an object that only this file has.
//!
//! The function is of a script of V8's own kind for an embedder's JavaScript (v8_wrapper.cpp `keptAnswerMaker`): its text is "[native code]" as WebIDL's
//! built-in functions have it, an error that it passes on begins at the page's own line, and no debugger, coverage or profile hears of it.
//! tests/html/speedo1_image_data_read_test.zig and tests/devtools/speedo1_kept_answers_test.zig hold all of this, so that a V8 which does another thing is found.
const std = @import("std");
const runtime = @import("runtime");
const ffi = @import("ffi.zig");
const context_manager = @import("context_manager.zig");
const protocol_agents = @import("protocol_agents.zig");
const support = @import("protocol_support.zig");

const log = std.log.scoped(.kept_answers);

/// What a realm has for an interface with such an attribute: the function that gives an object its answer to keep. OWNED by the realm's entry.
pub const Keeper = struct { vtable: *const runtime.VTable, function: *ffi.Function };

/// The objects that a clone brought, which get their answers when it is read: V8 lets no script run meanwhile (value-serializer.cc ReadObjectWrapper's
/// DisallowJavascriptExecutionScope). It lives on the stack of who reads.
pub const Owed = struct {
    allocator: std.mem.Allocator,
    record: ?*protocol_agents.AgentRecord,
    outer: ?*Owed = null,
    objects: std.ArrayListUnmanaged(struct { instance: *runtime.Instance, generation: u64 }) = .empty,

    /// From here to `end` nothing is given.
    pub fn begin(self: *Owed, isolate: *ffi.Isolate, allocator: std.mem.Allocator) void {
        self.* = .{ .allocator = allocator, .record = protocol_agents.callbackRecordOf(isolate) };
        const record = self.record orelse return;
        self.outer = record.owed_answers;
        record.owed_answers = self;
    }

    pub fn end(self: *Owed) void {
        if (self.record) |record| record.owed_answers = self.outer;
        self.objects.deinit(self.allocator);
    }

    /// The clone is read, and its value still holds what came with it.
    pub fn pay(self: *Owed, isolate: *ffi.Isolate) void {
        const record = self.record orelse return;
        if (self.outer != null) return;
        record.owed_answers = null;
        defer record.owed_answers = self;
        for (self.objects.items) |object| {
            const instance = object.instance;
            if (runtime.SlabAllocator.generationOf(instance) != object.generation) continue;
            const storage = instance.ctx.getV8WrapperCacheStorage() orelse continue;
            const cache: *@import("wrapper_cache.zig").WrapperCache = @ptrCast(@alignCast(storage));
            const realm: *ffi.Context = @ptrCast(@alignCast(instance.ctx.engine_ctx orelse continue));
            const entry = context_manager.getEntry(realm) orelse continue;
            const wrapper = cache.existingWrapper(instance) orelse continue;
            // The realm had no object of the interface before this one: its prototype is as the realm made it.
            if (keeperOf(entry, instance.vtable) == null) if (ffi.v8_Object_GetPrototype(wrapper)) |proto| {
                defer ffi.v8_Global_Dispose(proto);
                install(instance.vtable, isolate, realm, @ptrCast(proto));
            };
            keep(entry, isolate, realm, instance, wrapper);
        }
    }
};

fn owedIn(isolate: *ffi.Isolate) ?*Owed {
    return (protocol_agents.callbackRecordOf(isolate) orelse return null).owed_answers;
}

fn keeperOf(entry: *const context_manager.ContextEntry, vtable: *const runtime.VTable) ?*ffi.Function {
    return for (entry.kept_answers.items) |keeper| {
        if (keeper.vtable == vtable) break keeper.function;
    } else null;
}

/// The interface of `vtable`, which has such an attribute, has its prototype `proto` in the realm of `context`: the attribute's accessor there is read in the way
/// that this file's head says from now on. On a failure it stays the binding's. (v8_wrapper.cpp `kKeptAnswersSource` has its name.)
pub fn install(vtable: *const runtime.VTable, isolate: *ffi.Isolate, context: *ffi.Context, proto: *ffi.Object) void {
    const attribute = vtable.kept_answer.?.attribute;
    const entry = context_manager.getEntry(context) orelse return;
    // An isolated world's objects are read by its extension's or its client's script now and then, and get no answer to keep.
    if (entry.world != 0 or owedIn(isolate) != null) return;
    entry.kept_answers.ensureUnusedCapacity(entry.allocator, 1) catch return;
    const keeper = ffi.v8_Prototype_AnswerFromObject(isolate, context, proto, attribute.ptr, @intCast(attribute.len)) orelse {
        log.debug("{s}.{s} stays the binding's", .{ vtable.name, attribute });
        return;
    };
    entry.kept_answers.appendAssumeCapacity(.{ .vtable = vtable, .function = keeper });
}

/// `object` was made as the wrapper of `instance` in the page's own world of the realm of `entry`: it gets its answer to keep, where the instance has it.
pub fn keep(entry: *context_manager.ContextEntry, isolate: *ffi.Isolate, realm: *ffi.Context, instance: *runtime.Instance, object: *ffi.Object) void {
    const answer = instance.vtable.kept_answer orelse return;
    if (owedIn(isolate)) |owed| {
        // Out of memory it stays the binding's.
        owed.objects.append(owed.allocator, .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance) }) catch {};
        return;
    }
    const keeper = keeperOf(entry, instance.vtable) orelse return;
    const At = struct {
        isolate: *ffi.Isolate,
        realm: *ffi.Context,
        pub fn context(at: @This()) *ffi.Context {
            return at.realm;
        }
    };
    const value = support.ownGlobal(At{ .isolate = isolate, .realm = realm }, answer.of(instance) orelse return) catch return;
    defer ffi.v8_Global_Dispose(value);
    if (!ffi.v8_Object_KeepAnswer(isolate, realm, keeper, object, value)) log.debug("a {s} did not take its answer", .{instance.vtable.name});
}

/// The realm of `entry` ends.
pub fn end(entry: *context_manager.ContextEntry) void {
    for (entry.kept_answers.items) |keeper| ffi.v8_Function_Dispose(keeper.function);
    entry.kept_answers.clearAndFree(entry.allocator);
}
