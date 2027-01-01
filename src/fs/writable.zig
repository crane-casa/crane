//! FileSystemWritableFileStream (File System 2.5): a WritableStream whose sink writes into a content of its own, which is the file's once the
//! stream is closed.
//!
//! The stream's [[buffer]] is where the files are (storage/files/store.zig, `openStream`), and its [[seekOffset]] is here. The shared lock on the
//! file goes with the open stream: with close(), with abort(), with an error, and with the stream itself where nobody ended it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dom = @import("dom");
const storage = @import("storage");
const Id = storage.files.store.Id;
const steps = @import("steps.zig");
const Outcome = steps.Outcome;
const js = dom.streams_js;
const streams = dom.streams_writable;
const blob_bytes = dom.blob_bytes;
const FileReadError = blob_bytes.FileReadError;
const ChunkType = typedefs.FileSystemWriteChunkType;

/// How much of a Blob one step writes: a Blob may be larger than all memory.
const blob_piece = 4 << 20;

/// What the stream's controller has of its file, and each step that is under way. On the realm's thread.
const File = struct {
    allocator: Allocator,
    realm: runtime.Context,
    source: steps.Source,
    refs: u32 = 1,
    /// Null: closed, or let go.
    open: ?Id,
    /// [[seekOffset]].
    at: u64 = 0,

    fn retain(self: *File) *File {
        self.refs += 1;
        return self;
    }

    fn release(self: *File) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        self.letGo();
        self.allocator.destroy(self);
    }

    /// "Release the lock", and nothing of what was written is the file's.
    fn letGo(self: *File) void {
        const open = self.open orelse return;
        self.open = null;
        self.source.letGo(open);
    }

    fn of(context: ?*anyopaque) *File {
        return @ptrCast(@alignCast(context.?));
    }
};

/// "Create a new FileSystemWritableFileStream" for the open stream `open`, which is this one's whatever happens. OWNED.
pub fn create(realm: runtime.Context, source: steps.Source, open: Id) !engine.Owned {
    const file = realm.allocator.create(File) catch |err| {
        source.letGo(open);
        return err;
    };
    file.* = .{ .allocator = realm.allocator, .realm = realm, .source = source, .open = open };
    // 3-8. Its high water mark is 1, and so is the size of each chunk. (The sink is the callee's.)
    const stream = try streams.createWritableStreamOf(interfaces.FileSystemWritableFileStream, try js.Realm.ofContext(realm), realm, .{ .ctx = file, .vtable = &sink }, 1, .one, null);
    return engine.retainValue(realm, runtime.JSValue.fromInstance(stream));
}

const sink: streams.Sink.VTable = .{
    .start = start,
    .write = write,
    .close = close,
    .abort = abort,
    .deinit = deinit,
};

fn start(_: ?*anyopaque, realm: js.Realm, _: *runtime.Instance) js.Error!js.Started {
    return .{ .normal = try realm.undefinedValue() };
}

/// The controller has no algorithms any more: the stream was closed or aborted, has failed, or is gone.
fn deinit(context: ?*anyopaque, _: Allocator) void {
    File.of(context).release();
}

/// abortAlgorithm (2.5, step 5).
fn abort(context: ?*anyopaque, realm: js.Realm, _: *runtime.Instance, _: js.Value) js.Error!js.Value {
    File.of(context).letGo();
    return realm.promiseResolvedWithUndefined();
}

/// closeAlgorithm (2.5, step 4).
fn close(context: ?*anyopaque, realm: js.Realm, _: *runtime.Instance) js.Error!js.Promised {
    const file = File.of(context);
    const open = file.open orelse return rejection(realm, error.NotFound);
    // The step ends it, however that comes out.
    file.open = null;
    return asked(realm, Settling.ask(file, .{ .close = open }, file.at));
}

/// "Write a chunk" (2.5).
fn write(context: ?*anyopaque, realm: js.Realm, _: *runtime.Instance, chunk: js.Value) js.Error!js.Promised {
    return asked(realm, writeChunk(File.of(context), chunk));
}

/// `promise`, or one rejected with what it failed with.
fn asked(realm: js.Realm, promise: anyerror!js.Promised) js.Error!js.Promised {
    return promise catch |err| rejection(realm, err);
}

fn rejection(realm: js.Realm, err: anyerror) js.Error!js.Promised {
    const promise = steps.rejected(realm.ctx, err) catch |failed| return if (failed == error.OutOfMemory) error.OutOfMemory else error.V8Failure;
    return .{ .promise = .{ .value = promise, .realm = realm.ctx } };
}

/// A (BufferSource or Blob or USVString), converted: the bytes that are written.
const Data = union(enum) {
    /// OWNED (`Source.allocator`).
    bytes: []u8,
    /// BORROWED.
    blob: *runtime.Instance,

    fn deinit(self: Data, memory: Allocator) void {
        if (self == .bytes) memory.free(self.bytes);
    }
};

/// A FileSystemWriteChunkType, converted.
const Input = union(enum) {
    /// 3.2.2: a chunk that is no dictionary is one to write.
    /// Null data is not the same as none.
    write: struct { data: ?Data, position: ?u64 = null, has_data: bool = true },
    seek: ?u64,
    truncate: ?u64,

    fn deinit(self: Input, memory: Allocator) void {
        if (self == .write) if (self.write.data) |data| data.deinit(memory);
    }
};

/// "Converting chunk to a FileSystemWriteChunkType" (WebIDL 3.2.25), as steps whose exception is caught. What the value refers to is copied here
/// and now: script may change it before the sink is asked for the next chunk.
const Conversion = struct {
    realm: runtime.Context,
    memory: Allocator,
    value: runtime.JSValue,
    input: Input = undefined,

    fn run(data: ?*anyopaque) engine.Error!void {
        const self: *Conversion = @ptrCast(@alignCast(data.?));
        if (try self.objectData(self.value)) |its| {
            self.input = .{ .write = .{ .data = its } };
        } else if (switch (engine.typeOf(self.realm, self.value)) {
            .object, .undefined, .null => true,
            else => false,
        }) {
            self.input = try self.params();
        } else self.input = .{ .write = .{ .data = .{ .bytes = try engine.convertToUSVString(self.realm, self.value, self.memory) } } };
    }

    /// Of a BufferSource or a Blob; null of anything else.
    fn objectData(self: *Conversion, value: runtime.JSValue) engine.Error!?Data {
        if (try engine.getCopyOfBufferSourceBytes(self.realm, value, self.memory)) |bytes| return .{ .bytes = bytes };
        const object = engine.convertToPlatformObject(self.realm, value) orelse return null;
        return if (blob_bytes.dataOf(object) != null) .{ .blob = object } else null;
    }

    /// To a WriteParams dictionary (WebIDL 3.2.18): its members in the order of their names.
    fn params(self: *Conversion) engine.Error!Input {
        if (isNullish(self.realm, self.value)) return error.TypeError;
        var has_data = true;
        const data: ?Data = data: {
            const value = try engine.getProperty(self.realm, self.value, "data");
            defer value.release();
            has_data = engine.typeOf(self.realm, value.borrow()) != .undefined;
            if (isNullish(self.realm, value.borrow())) break :data null;
            break :data try self.objectData(value.borrow()) orelse .{ .bytes = try engine.convertToUSVString(self.realm, value.borrow(), self.memory) };
        };
        errdefer if (data) |its| its.deinit(self.memory);
        const position = try self.number("position");
        const size = try self.number("size");
        const kind = try engine.getProperty(self.realm, self.value, "type");
        defer kind.release();
        // It is the required one.
        if (isNullish(self.realm, kind.borrow())) return error.TypeError;
        const command = (try engine.convertFromJS(enums.WriteCommandType, self.realm, kind.borrow(), self.memory)).value;
        if (command != ._write_) if (data) |its| its.deinit(self.memory);
        return switch (command) {
            ._write_ => .{ .write = .{ .data = data, .position = position, .has_data = has_data } },
            ._seek_ => .{ .seek = position },
            ._truncate_ => .{ .truncate = size },
        };
    }

    /// An (unsigned long long?), which is no more there as null than where it is missing.
    fn number(self: *Conversion, name: []const u8) engine.Error!?u64 {
        const value = try engine.getProperty(self.realm, self.value, name);
        defer value.release();
        if (isNullish(self.realm, value.borrow())) return null;
        return (try engine.convertFromJS(u64, self.realm, value.borrow(), self.memory)).value;
    }
};

fn isNullish(realm: runtime.Context, value: runtime.JSValue) bool {
    return switch (engine.typeOf(realm, value)) {
        .undefined, .null => true,
        else => false,
    };
}

fn writeChunk(file: *File, chunk: js.Value) !js.Promised {
    const realm = file.realm;
    const memory = file.source.allocator();
    // 1. What it throws is what the promise is rejected with.
    var conversion: Conversion = .{ .realm = realm, .memory = memory, .value = chunk.value };
    if (try engine.completionOf(realm, Conversion.run, &conversion)) |thrown| {
        defer thrown.release();
        return .{ .promise = .{ .value = (try engine.createRejectedPromise(realm, thrown.borrow())).take(), .realm = realm } };
    }
    switch (conversion.input) {
        .write => |its| {
            // 3.1. Where the command lacks what it needs the specification has a TypeError. Chrome, Firefox and Safari have a "SyntaxError"
            // DOMException, and the web tests ask for it (docs/deviations.md); a null is the TypeError in all of them.
            const data = its.data orelse return if (its.has_data) error.TypeError else error.SyntaxError;
            errdefer data.deinit(memory);
            // 3.3-16.
            const open = file.open orelse return error.NotFound;
            const position = its.position orelse file.at;
            const bytes = switch (data) {
                .blob => |blob| return BlobWrite.begin(file, blob, position),
                .bytes => |bytes| bytes,
            };
            const end = std.math.add(u64, position, bytes.len) catch return error.QuotaExceeded;
            return Settling.ask(file, .{ .write = .{ .open = open, .offset = position, .bytes = bytes } }, end) catch |err| {
                // (`ask` has taken them.)
                return rejection(try js.Realm.ofContext(realm), err);
            };
        },
        .seek => |position| {
            // 4.2.
            file.at = position orelse return error.SyntaxError;
            return .resolved;
        },
        .truncate => |size| {
            // 5.2.
            const its = size orelse return error.SyntaxError;
            return Settling.ask(file, .{ .resize = .{ .open = file.open orelse return error.NotFound, .size = its } }, @min(file.at, its));
        },
    }
}

/// A promise that settles with one step, behind which the stream's [[seekOffset]] is `at`.
const Settling = struct {
    /// A reference.
    file: *File,
    at: u64,

    /// `work` is taken.
    fn ask(file: *File, work: steps.Work, at: u64) !js.Promised {
        const promise = try steps.promise(file.realm, file.source, "", work, Settling{ .file = file.retain(), .at = at }, settle);
        return .{ .promise = .{ .value = promise, .realm = file.realm } };
    }

    fn settle(self: *Settling, _: runtime.Context, _: *Outcome) anyerror!engine.Owned {
        self.file.at = self.at;
        return .{ .value = .undefined };
    }

    pub fn deinit(self: *Settling, _: runtime.Context) void {
        self.file.release();
    }
};

/// A Blob on its way into the stream, a piece at a time: read, written, and then the next. What is written of one that fails is nobody's, since
/// the stream fails with it.
const BlobWrite = struct {
    /// A reference.
    file: *File,
    capability: engine.PromiseCapability,
    /// Null once it is over.
    read: ?*blob_bytes.ChunkedRead = null,
    at: u64,

    fn begin(file: *File, blob: *runtime.Instance, position: u64) !js.Promised {
        const realm = file.realm;
        const data = blob_bytes.dataOf(blob) orelse return error.TypeError;
        const self = try realm.allocator.create(BlobWrite);
        errdefer realm.allocator.destroy(self);
        self.* = .{ .file = file, .capability = try engine.createPromise(realm), .at = position };
        errdefer engine.releasePromiseCapability(&self.capability);
        const promise = try engine.retainValue(realm, self.capability.promiseValue().?);
        errdefer promise.release();
        self.read = (try blob_bytes.ChunkedRead.start(realm, data, blob_piece, .snapshot, .{ .context = self, .chunk = piece, .end = end, .failed = failed, .dropped = dropped })) orelse return error.InvalidStateError;
        _ = file.retain();
        self.read.?.next();
        return .{ .promise = .{ .value = promise.take(), .realm = realm } };
    }

    fn of(context: *anyopaque) *BlobWrite {
        return @ptrCast(@alignCast(context));
    }

    fn piece(context: *anyopaque, bytes: []const u8) void {
        const self = of(context);
        self.writePiece(bytes) catch |err| self.fail(err);
    }

    fn writePiece(self: *BlobWrite, bytes: []const u8) !void {
        const file = self.file;
        const open = file.open orelse return error.NotFound;
        const next = std.math.add(u64, self.at, bytes.len) catch return error.QuotaExceeded;
        const copy = try file.source.allocator().dupe(u8, bytes);
        try steps.ask(file.realm, file.source, "", .{ .write = .{ .open = open, .offset = self.at, .bytes = copy } }, .{ .context = self, .heard = written, .dropped = dropped });
        self.at = next;
    }

    fn written(context: *anyopaque, outcome: *Outcome) void {
        const self = of(context);
        if (outcome.* == .failure) return self.fail(outcome.failure);
        self.read.?.next();
    }

    /// Every piece is written.
    fn end(context: *anyopaque) void {
        const self = of(context);
        defer self.destroy();
        self.file.at = self.at;
        engine.resolvePromise(&self.capability, .undefined) catch {};
    }

    fn failed(context: *anyopaque, err: FileReadError) void {
        of(context).fail(switch (err) {
            error.NotFoundError => error.NotFound,
            error.NotReadableError => error.Changed,
            error.OutOfMemory => error.OutOfMemory,
        });
    }

    fn fail(self: *BlobWrite, err: anyerror) void {
        defer self.destroy();
        const exception = steps.exceptionOf(self.file.realm, err) catch return;
        defer exception.release();
        engine.rejectPromise(&self.capability, exception.borrow()) catch {};
    }

    /// The realm has ended.
    fn dropped(context: *anyopaque) void {
        of(context).destroy();
    }

    fn destroy(self: *BlobWrite) void {
        const file = self.file;
        const allocator = file.realm.allocator;
        if (self.read) |read| read.cancel();
        engine.releasePromiseCapability(&self.capability);
        allocator.destroy(self);
        file.release();
    }
};

// ----------------------------------------------------------------------
// write(), seek() and truncate() (2.5.1 to 2.5.3)
// ----------------------------------------------------------------------

/// What the three do: "get a writer" for the stream, "write a chunk" to it, and "release" it. A locked stream is a TypeError.
pub fn writeOne(stream: *runtime.Instance, chunk: ChunkType) !runtime.JSValue {
    const realm = try js.Realm.of(stream);
    const value = try valueOf(realm.ctx, chunk);
    defer value.release();
    const writer = try streams.acquireWriterFor(stream);
    defer streams.writerRelease(writer);
    return streams.give(try streams.writerWrite(realm, streams.writerOf(writer).?, .{ .value = value.borrow(), .realm = realm.ctx }));
}

/// "Converting" a converted chunk back to an ECMAScript value, which the stream's queue has. OWNED.
fn valueOf(realm: runtime.Context, chunk: ChunkType) !engine.Owned {
    const params = switch (chunk) {
        .buffer_source => |buffer| return valueOfData(realm, .{ .buffer_source = buffer }),
        .blob => |blob| return valueOfData(realm, .{ .blob = blob }),
        .usvstring => |text| return valueOfData(realm, .{ .usvstring = text }),
        .write_params => |params| params,
    };
    var members: [4]engine.DictionaryMember = undefined;
    var count: usize = 0;
    // (A null is there, and is not the same as none.)
    const data: ?engine.Owned = if (!params.data.was_passed) null else if (params.data.value) |data| try valueOfData(realm, data) else .{ .value = .null };
    defer if (data) |its| its.release();
    if (data) |its| {
        members[count] = .{ .name = "data", .value = its.borrow() };
        count += 1;
    }
    inline for (.{ "position", "size" }) |name| if (@field(params, name).was_passed) {
        members[count] = .{ .name = name, .value = if (@field(params, name).value) |number| .fromNumber(@floatFromInt(number)) else .null };
        count += 1;
    };
    members[count] = .{ .name = "type", .value = .fromStringRef(enums.WriteCommandType.idl_values[@backingInt(params.type)]) };
    return engine.createDictionaryObject(realm, members[0 .. count + 1]);
}

fn valueOfData(realm: runtime.Context, data: typedefs.BufferSourceOrBlobOrUSVString) !engine.Owned {
    return switch (data) {
        .buffer_source => |buffer| engine.retainValue(realm, buffer.jsValue(runtime.JSValue) orelse return error.TypeError),
        .blob => |blob| engine.retainValue(realm, .fromInstance(blob)),
        .usvstring => |text| engine.retainValue(realm, .fromStringRef(text)),
    };
}
