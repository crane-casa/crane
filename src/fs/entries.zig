//! The File and Directory Entries API (WICG; specs/w3c/entries-api.md): what a page is given of files and directories that were dropped on it, or
//! chosen for an input.
//!
//! A "file system" of this API has nothing to do with the files of a site (handles.zig): it is a tree that is read, and nobody writes. Here it is
//! made whole when its first entry is asked for, and stays as it is: a file in it is its data (file.BlobData), which is read where it is when a
//! page reads it, and is an error then if it has changed or gone. So "in parallel" has nothing to wait for, and a step's answer is a task.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const dom = @import("dom");
const html = @import("html");
const platform = @import("platform");
const blob_bytes = dom.blob_bytes;
const Instance = runtime.Instance;

const log = std.log.scoped(.file_entries);

/// A file or a directory (2.2), `Tree.arena`'s.
const Node = struct {
    /// Null: the root, whose name is empty.
    parent: ?*Node,
    name: []const u8,
    what: union(enum) {
        file: struct { data: *blob_bytes.BlobData, modified_ms: i64 },
        /// In the order in which they came.
        directory: std.StringArrayHashMapUnmanaged(*Node),
    },

    fn isDirectory(self: *const Node) bool {
        return self.what == .directory;
    }
};

/// A "file system" (2.2): its name and its root. On its realm's thread alone. Each object of a page that stands for a part of it has a reference.
const Tree = struct {
    allocator: Allocator,
    arena: std.heap.ArenaAllocator,
    refs: u32 = 1,
    /// "Implementation defined but unique to the file system".
    name: [36]u8,
    root: *Node,
    /// The object that a page has of it, as long as it has one.
    object: ?dom.custom_elements.KeptInstance = null,

    fn create(allocator: Allocator) Allocator.Error!*Tree {
        const self = try allocator.create(Tree);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .arena = .init(allocator), .name = undefined, .root = undefined };
        errdefer self.arena.deinit();
        self.root = try self.arena.allocator().create(Node);
        self.root.* = .{ .parent = null, .name = "", .what = .{ .directory = .empty } };
        var random: [16]u8 = undefined;
        platform.fillRandom(&random);
        @memcpy(self.name[0..32], &std.fmt.bytesToHex(random, .lower));
        self.name[32..36].* = ":fs/".*;
        return self;
    }

    fn retain(self: *Tree) *Tree {
        self.refs += 1;
        return self;
    }

    fn release(self: *Tree) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        letGoOf(self.root);
        self.arena.deinit();
        self.allocator.destroy(self);
    }

    fn letGoOf(node: *Node) void {
        switch (node.what) {
            .file => |file| file.data.deinit(),
            .directory => |members| for (members.values()) |member| letGoOf(member),
        }
    }

    /// The member `name` of `directory`, made if need be.
    fn add(self: *Tree, directory: *Node, name: []const u8, kind: enum { file, directory }, data: ?*blob_bytes.BlobData, modified_ms: i64) Allocator.Error!*Node {
        const arena = self.arena.allocator();
        const place = try directory.what.directory.getOrPut(arena, name);
        if (place.found_existing) return place.value_ptr.*;
        errdefer _ = directory.what.directory.pop();
        place.key_ptr.* = try arena.dupe(u8, name);
        const node = try arena.create(Node);
        node.* = .{ .parent = directory, .name = place.key_ptr.*, .what = if (kind == .directory) .{ .directory = .empty } else .{ .file = .{ .data = data.?.retain(), .modified_ms = modified_ms } } };
        place.value_ptr.* = node;
        return node;
    }

    /// The file or the directory that `file`, a File of a page, stands for, in the root.
    fn addFile(self: *Tree, file: *Instance) !*Node {
        const data = blob_bytes.dataOf(file) orelse return error.InvalidStateError;
        const name = (try interfaces.File.get_name(file)).asSlice();
        // Of two that have one name, from two places, a path finds the first; the second is a member all the same, under a name that no path has.
        var key = name;
        while (self.root.what.directory.contains(key)) key = try std.fmt.allocPrint(self.arena.allocator(), "{s}/{d}", .{ name, self.root.what.directory.count() });
        const members = html.file_selection.membersOf(data);
        const node = try self.add(self.root, key, if (members == null) .file else .directory, data, try interfaces.File.get_lastModified(file));
        node.name = node.name[0..name.len];
        for (members orelse &.{}) |member| {
            _ = try self.addPath(node, member.path, member.data, member.modified_ms);
        }
        return node;
    }

    /// What has the path `path` below `top`, with the directories that are on the way.
    fn addPath(self: *Tree, top: *Node, path: []const u8, data: ?*blob_bytes.BlobData, modified_ms: i64) Allocator.Error!?*Node {
        var at = top;
        var names = std.mem.splitScalar(u8, path, '/');
        while (names.next()) |name| {
            if (name.len == 0) continue;
            if (!at.isDirectory()) return null;
            const is_last = names.peek() == null;
            at = try self.add(at, name, if (is_last and data != null) .file else .directory, data, modified_ms);
        }
        return at;
    }

    /// "Evaluate a path" (3), of the absolute path that `path` is from `from` ("resolve a relative path"). Null: failure.
    fn evaluate(self: *Tree, from: *Node, path: []const u8) ?*Node {
        var at = if (std.mem.startsWith(u8, path, "/")) self.root else from;
        var names = std.mem.splitScalar(u8, path, '/');
        while (names.next()) |name| {
            if (name.len == 0 or std.mem.eql(u8, name, ".")) continue;
            if (std.mem.eql(u8, name, "..")) {
                at = at.parent orelse at;
                continue;
            }
            if (!at.isDirectory()) return null;
            at = at.what.directory.get(name) orelse return null;
        }
        return at;
    }
};

// ----------------------------------------------------------------------
// The objects
// ----------------------------------------------------------------------

/// An "entry" (2.3): of a file or a directory there is one path, so it needs no other.
pub const Entry = struct {
    /// Kept in the object's own State (runtime.OwnState).
    pub const embedded_in_state = true;

    /// A reference.
    tree: *Tree,
    node: *Node,

    pub fn deinit(self: *Entry) void {
        self.tree.release();
    }
};

pub const Reader = struct {
    pub const embedded_in_state = true;

    tree: *Tree,
    directory: *Node,
    /// How many of its members it has produced.
    given: usize = 0,
    is_reading: bool = false,
    is_done: bool = false,

    pub fn deinit(self: *Reader) void {
        self.tree.release();
    }
};

pub const System = struct {
    pub const embedded_in_state = true;

    tree: *Tree,

    pub fn deinit(self: *System) void {
        self.tree.release();
    }
};

const entry_slots = runtime.OwnState(interfaces.FileSystemEntry.State, Entry);
const reader_slots = runtime.OwnState(interfaces.FileSystemDirectoryReader.State, Reader);
const system_slots = runtime.OwnState(interfaces.FileSystem.State, System);

/// The own part of each one's destruction chain.
pub fn deinitEntry(instance: *Instance) void {
    end(entry_slots, instance);
}

pub fn deinitReader(instance: *Instance) void {
    end(reader_slots, instance);
}

pub fn deinitSystem(instance: *Instance) void {
    end(system_slots, instance);
}

fn end(comptime slots: type, instance: *Instance) void {
    const own = slots.get(instance) orelse return;
    own.deinit();
    slots.remove(instance);
}

/// A new object of `slots`' interface that has `own`, with a reference to its tree for it. Unwrapped.
fn make(comptime Interface: type, comptime slots: type, realm: runtime.Context, own: anytype) !*Instance {
    const instance = try Interface.init(realm.allocator, realm);
    const generation = runtime.SlabAllocator.generationOf(instance);
    errdefer instance.releaseIfUnwrapped(generation);
    const place = try slots.create(instance);
    place.* = own;
    _ = place.tree.retain();
    return instance;
}

fn makeEntry(realm: runtime.Context, tree: *Tree, node: *Node) !*Instance {
    const own: Entry = .{ .tree = tree, .node = node };
    return if (node.isDirectory()) make(interfaces.FileSystemDirectoryEntry, entry_slots, realm, own) else make(interfaces.FileSystemFileEntry, entry_slots, realm, own);
}

fn entryOf(instance: *Instance) error{InvalidStateError}!*Entry {
    return entry_slots.get(instance) orelse error.InvalidStateError;
}

fn readerOf(instance: *Instance) error{InvalidStateError}!*Reader {
    return reader_slots.get(instance) orelse error.InvalidStateError;
}

fn treeOf(instance: *Instance) error{InvalidStateError}!*Tree {
    return (system_slots.get(instance) orelse return error.InvalidStateError).tree;
}

// ----------------------------------------------------------------------
// Where they come from
// ----------------------------------------------------------------------

/// webkitGetAsEntry() (6), steps 3 to 5, of the item `id` of `store`: a new object each time. Every file item is in the root of the one file system
/// that the store has ("unique to the drag data store"), until its item list is another.
pub fn ofItem(realm: runtime.Context, store: *dom.drag_data_store.Store, id: u32) !?*Instance {
    const tree: *Tree = if (store.file_system) |made| @ptrCast(@alignCast(made.context)) else tree: {
        const tree = try Tree.create(store.allocator);
        errdefer tree.release();
        for (store.items.items) |*item| if (dom.drag_data_store.Store.fileOf(item)) |file| {
            _ = try tree.addFile(file);
        };
        store.file_system = .{ .context = tree, .release = releaseTree };
        break :tree tree;
    };
    // The members of the root are the file items, in their order.
    var at: usize = 0;
    for (store.items.items) |*item| {
        if (dom.drag_data_store.Store.fileOf(item) == null) continue;
        if (item.id == id) return try makeEntry(realm, tree, tree.root.what.directory.values()[at]);
        at += 1;
    }
    return null;
}

fn releaseTree(context: *anyopaque) void {
    const tree: *Tree = @ptrCast(@alignCast(context));
    tree.release();
}

/// webkitEntries (5): the entries of `files`, the selected files of an input. Of a directory that was chosen the files say where they are in it
/// (webkitRelativePath), and it is the directory that was selected. OWNED, in `realm`'s memory, each unwrapped.
///
/// Chrome 160, Firefox 162 and Safari 27.3 have them only of a drop, and an empty array of a chooser (asked on January 1, 2027); the text says
/// "the current selected files", so here it is both.
pub fn ofFiles(realm: runtime.Context, files: *Instance) ![]*Instance {
    const allocator = realm.allocator;
    const tree = try Tree.create(allocator);
    defer tree.release();
    for (0..try interfaces.FileList.get_length(files)) |i| {
        const file = (try interfaces.FileList.call_item(files, @intCast(i))) orelse continue;
        const path = try interfaces.File.get_webkitRelativePath(file);
        defer file.ctx.allocator.free(path);
        if (path.len == 0) {
            _ = try tree.addFile(file);
        } else {
            _ = try tree.addPath(tree.root, path, blob_bytes.dataOf(file) orelse continue, try interfaces.File.get_lastModified(file));
        }
    }
    const members = tree.root.what.directory.values();
    return makeEntries(realm, tree, members);
}

fn makeEntries(realm: runtime.Context, tree: *Tree, nodes: []const *Node) ![]*Instance {
    const allocator = realm.allocator;
    const out = try allocator.alloc(*Instance, nodes.len);
    var made: usize = 0;
    errdefer {
        for (out[0..made]) |entry| Instance.deinit(entry);
        allocator.free(out);
    }
    for (nodes, out) |node, *slot| {
        slot.* = try makeEntry(realm, tree, node);
        made += 1;
    }
    return out;
}

// ----------------------------------------------------------------------
// FileSystemEntry (7.1), FileSystem (7.5)
// ----------------------------------------------------------------------

pub fn isDirectory(instance: *Instance) !bool {
    return (try entryOf(instance)).node.isDirectory();
}

/// BORROWED.
pub fn nameOf(instance: *Instance) ![]const u8 {
    return (try entryOf(instance)).node.name;
}

/// OWNED.
pub fn fullPath(instance: *Instance, allocator: Allocator) ![]u8 {
    var length: usize = 0;
    const node = (try entryOf(instance)).node;
    var at = node;
    while (at.parent) |parent| : (at = parent) length += 1 + at.name.len;
    if (length == 0) return allocator.dupe(u8, "/");
    const out = try allocator.alloc(u8, length);
    at = node;
    while (at.parent) |parent| : (at = parent) {
        length -= at.name.len;
        @memcpy(out[length..][0..at.name.len], at.name);
        length -= 1;
        out[length] = '/';
    }
    return out;
}

/// "This's file system": the same object as long as a page has it.
pub fn systemOf(instance: *Instance) !*Instance {
    const tree = (try entryOf(instance)).tree;
    if (tree.object) |kept| if (kept.get()) |object| return object;
    const object = try make(interfaces.FileSystem, system_slots, instance.ctx, System{ .tree = tree });
    tree.object = .of(object);
    return object;
}

/// BORROWED.
pub fn systemName(system: *Instance) ![]const u8 {
    return &(try treeOf(system)).name;
}

pub fn rootOf(system: *Instance) !*Instance {
    const tree = try treeOf(system);
    return makeEntry(system.ctx, tree, tree.root);
}

/// getParent(): a root's is the root itself, and a tree that stays as it is has every parent.
pub fn getParent(instance: *Instance, success: ?callbacks.FileSystemEntryCallback) !void {
    const entry = try entryOf(instance);
    try tell(instance.ctx, entry.tree, .dom_manipulation, success, .{ .entry = entry.node.parent orelse entry.node });
}

// ----------------------------------------------------------------------
// FileSystemDirectoryEntry (7.2), FileSystemFileEntry (7.4)
// ----------------------------------------------------------------------

pub fn createReader(instance: *Instance) !*Instance {
    const entry = try entryOf(instance);
    return make(interfaces.FileSystemDirectoryReader, reader_slots, instance.ctx, Reader{ .tree = entry.tree, .directory = entry.node });
}

pub const Want = enum { file, directory };

/// getFile() and getDirectory().
pub fn getChild(instance: *Instance, want: Want, given: ?[]const u8, create: bool, success: ?callbacks.FileSystemEntryCallback, failure: ?callbacks.ErrorCallback) !void {
    const entry = try entryOf(instance);
    const realm = instance.ctx;
    // 1. "If path is undefined or null let path be the empty string."
    const path = given orelse "";
    const node = found: {
        // 2. "If path is not a valid path".
        if (std.mem.findAny(u8, path, "\x00\\") != null) break :found error.TypeMismatch;
        // 3. Nobody makes anything here.
        if (create) break :found error.Security;
        // 4-6.
        const node = entry.tree.evaluate(entry.node, path) orelse break :found error.NotFound;
        // 7.
        break :found if (node.isDirectory() == (want == .directory)) node else error.TypeMismatch;
    } catch |err| return tell(realm, entry.tree, .dom_manipulation, failure, .{ .failure = err });
    // 8-9.
    try tell(realm, entry.tree, .dom_manipulation, success, .{ .entry = node });
}

/// file(): a new File of the same data. What is no longer there, or has changed, its reader hears.
pub fn getFile(instance: *Instance, success: callbacks.FileCallback) !void {
    const entry = try entryOf(instance);
    try tell(instance.ctx, entry.tree, .dom_manipulation, success, .{ .file = entry.node });
}

// ----------------------------------------------------------------------
// FileSystemDirectoryReader (7.3)
// ----------------------------------------------------------------------

/// How many entries one answer has: Chrome's 100 (MDN, readEntries()). A page that takes the first answer for all of them has met that there.
const at_once = 100;

pub fn readEntries(instance: *Instance, success: callbacks.FileSystemEntriesCallback, failure: ?callbacks.ErrorCallback) !void {
    const reader = try readerOf(instance);
    const realm = instance.ctx;
    // 1.
    if (reader.is_reading) return tell(realm, reader.tree, .file_reading, failure, .{ .failure = error.InvalidState });
    // 2. A tree that stays as it is gives no error.
    // 3.
    if (reader.is_done) return tell(realm, reader.tree, .file_reading, success, .{ .entries = &.{} });
    // 5.2.
    const members = reader.directory.what.directory.values();
    const next = members[reader.given..@min(members.len, reader.given + at_once)];
    try tellReader(instance, reader, success, next);
    // 4.
    reader.is_reading = true;
    reader.given += next.len;
}

// ----------------------------------------------------------------------
// Tasks
// ----------------------------------------------------------------------

const Failure = error{ TypeMismatch, Security, NotFound, InvalidState };

const Said = union(enum) {
    entry: *Node,
    file: *Node,
    entries: []const *Node,
    failure: Failure,
};

/// "Queue a task to invoke `callback` (if given) with « `said` » and "report"".
fn tell(realm: runtime.Context, tree: *Tree, source: runtime.global_tasks.Source, callback: ?runtime.BorrowedCallbackFunction, said: Said) !void {
    try Task.queue(realm, tree, source, callback orelse return, said, null);
}

/// Of a reader, whose flags the task sets first (5.4).
fn tellReader(instance: *Instance, reader: *Reader, callback: runtime.BorrowedCallbackFunction, next: []const *Node) !void {
    const held = try engine.retainValue(instance.ctx, runtime.JSValue.fromInstance(instance));
    errdefer held.release();
    try Task.queue(instance.ctx, reader.tree, .file_reading, callback, .{ .entries = next }, .{ .held = held, .instance = instance });
}

const Task = struct {
    allocator: Allocator,
    global: *Instance,
    global_generation: u64,
    callback: engine.CallbackFunction,
    /// A reference, which keeps the nodes of `said`.
    tree: *Tree,
    said: Said,
    reader: ?struct { held: engine.Owned, instance: *Instance },

    fn queue(realm: runtime.Context, tree: *Tree, source: runtime.global_tasks.Source, given: runtime.BorrowedCallbackFunction, said: Said, reader: @FieldType(Task, "reader")) !void {
        const record = realm.getRealm() orelse return error.InvalidStateError;
        const global: *Instance = @ptrCast(@alignCast(record.global_object orelse return error.InvalidStateError));
        const allocator = realm.allocator;
        const self = try allocator.create(Task);
        errdefer allocator.destroy(self);
        self.* = .{ .allocator = allocator, .global = global, .global_generation = runtime.SlabAllocator.generationOf(global), .callback = given.keep(), .tree = tree.retain(), .said = said, .reader = reader };
        errdefer {
            self.callback.release();
            tree.release();
        }
        try runtime.global_tasks.queueGlobalTask(global, source, run, self, drop);
    }

    fn deinit(self: *Task) void {
        self.callback.release();
        self.tree.release();
        if (self.reader) |reader| reader.held.release();
        self.allocator.destroy(self);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *Task = @ptrCast(@alignCast(data.?));
        self.deinit();
    }

    fn run(data: ?*anyopaque) void {
        const self: *Task = @ptrCast(@alignCast(data.?));
        defer self.deinit();
        // A realm that has gone runs nothing.
        if (runtime.SlabAllocator.generationOf(self.global) != self.global_generation) return;
        const realm = self.global.ctx;
        if (!realm.hasEngine()) return;
        if (self.reader) |its| if (reader_slots.get(its.instance)) |reader| {
            // 5.4.1-2.
            if (self.said.entries.len == 0) reader.is_done = true;
            reader.is_reading = false;
        };
        self.invoke(realm) catch |err| log.debug("a callback was not invoked: {s}", .{@errorName(err)});
    }

    fn invoke(self: *Task, realm: runtime.Context) !void {
        const call = callbacks.call;
        const report: engine.ExceptionBehavior = .{ .report = html.report_exception.realmReporter(realm) };
        switch (self.said) {
            .entry => |node| {
                const entry = try makeEntry(realm, self.tree, node);
                const generation = runtime.SlabAllocator.generationOf(entry);
                defer entry.releaseIfUnwrapped(generation);
                letGo(try call.FileSystemEntryCallback.invoke(realm, &self.callback, .undefined, .{ .entry = entry }, report, self.allocator), self.allocator);
            },
            .file => |node| {
                const its = node.what.file;
                const data = its.data.retain();
                const file = blob_bytes.createFileFromData(realm, data, node.name, its.modified_ms, "") catch |err| {
                    data.deinit();
                    return err;
                };
                const generation = runtime.SlabAllocator.generationOf(file);
                defer file.releaseIfUnwrapped(generation);
                letGo(try call.FileCallback.invoke(realm, &self.callback, .undefined, .{ .file = file }, report, self.allocator), self.allocator);
            },
            .entries => |nodes| {
                const entries = try makeEntries(realm, self.tree, nodes);
                defer realm.allocator.free(entries);
                const generations = try self.allocator.alloc(u64, entries.len);
                defer self.allocator.free(generations);
                for (entries, generations) |entry, *generation| generation.* = runtime.SlabAllocator.generationOf(entry);
                defer for (entries, generations) |entry, generation| entry.releaseIfUnwrapped(generation);
                letGo(try call.FileSystemEntriesCallback.invoke(realm, &self.callback, .undefined, .{ .entries = entries }, report, self.allocator), self.allocator);
            },
            .failure => |failure| {
                const name: []const u8, const message: []const u8 = switch (failure) {
                    error.TypeMismatch => .{ "TypeMismatchError", "The path names no such thing, or is none" },
                    error.Security => .{ "SecurityError", "Nothing can be made here" },
                    error.NotFound => .{ "NotFoundError", "Nothing has this path" },
                    error.InvalidState => .{ "InvalidStateError", "The reader is reading already" },
                };
                const exception = try interfaces.DOMException.call_constructor(realm, webidl.Opt(runtime.DOMString).passed(.initInterned(message)), webidl.Opt(runtime.DOMString).passed(.initInterned(name)));
                const generation = runtime.SlabAllocator.generationOf(exception);
                defer exception.releaseIfUnwrapped(generation);
                letGo(try call.ErrorCallback.invoke(realm, &self.callback, .undefined, .{ .err = exception }, report, self.allocator), self.allocator);
            },
        }
    }

    fn letGo(returned: anytype, allocator: Allocator) void {
        switch (returned) {
            .normal => |held| held.release(allocator),
            .throw => |thrown| thrown.release(),
        }
    }
};
