//! A document's import map, and the names that its modules have resolved (HTML 8.1.5.2).
//!
//! The map says which address a module's name stands for: by the name itself, or by the folder that the name is in - an entry whose name ends in
//! "/" - in the scopes of the script that asks, from the narrowest to the widest, and then in the map's `imports`. This is the map with its two
//! steps that need no URL parser: "resolve an imports match" as far as the entry (`find`), and "merge existing and new import maps" (`merge`).
//! html's script_execution parses a map, and its module_script makes the address of a name.
//!
//! The specification sorts the names, so that "foo/bar/" is asked before "foo/". Here a name's folders are looked up from the longest to the
//! shortest, and a script's scopes the same way: the same answer, and a map of thousands of names is no slower than one of ten.
//!
//! Every string is OWNED by the map, or by the resolved names, and freed with the allocator that it was made with.
//!
//! Spec: https://html.spec.whatwg.org/multipage/webappapis.html#import-maps

const std = @import("std");
const Allocator = std.mem.Allocator;

/// What `ImportMap.find` finds for a name. BORROWED from the map.
pub const Match = union(enum) {
    /// The address of the name itself, a serialized URL.
    address: []const u8,
    /// The name is in `folder`, whose address is `address`: `rest`, of the name, is to be parsed against it.
    within: struct { folder: []const u8, address: []const u8, rest: []const u8 },
    /// The entry of this name, or of this folder of it, has no address: the name is blocked, and nothing further is asked.
    blocked: []const u8,
};

/// The folders of `name`, itself left out, from the longest to the shortest: each ends in "/".
const Folders = struct {
    name: []const u8,
    end: usize,

    fn of(name: []const u8) Folders {
        return .{ .name = name, .end = name.len };
    }

    fn next(self: *Folders) ?[]const u8 {
        if (self.end == 0) return null;
        const slash = std.mem.lastIndexOfScalar(u8, self.name[0 .. self.end - 1], '/') orelse {
            self.end = 0;
            return null;
        };
        self.end = slash + 1;
        return self.name[0..self.end];
    }
};

/// What a value that is there already does with a new one.
pub const Already = enum { replace, keep };

/// "Module specifier map": a name, normalized, and its address, or null.
pub const Names = struct {
    entries: std.StringHashMapUnmanaged(Entry) = .empty,

    pub const Entry = struct {
        address: ?[]const u8,
        /// A page's module has resolved a name that this says something of: it is not taken into the document's map (`ImportMap.merge`).
        dropped: bool = false,
    };

    pub fn deinit(self: *Names, allocator: Allocator) void {
        var entries = self.entries.iterator();
        while (entries.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            if (entry.value_ptr.address) |address| allocator.free(address);
        }
        self.entries.deinit(allocator);
        self.* = .{};
    }

    /// Set the address of `name`; both are copied.
    pub fn put(self: *Names, allocator: Allocator, name: []const u8, address: ?[]const u8, already: Already) error{OutOfMemory}!void {
        const there = self.entries.getPtr(name);
        if (there != null and already == .keep) return;
        const copy = if (address) |a| try allocator.dupe(u8, a) else null;
        errdefer if (copy) |c| allocator.free(c);
        if (there) |entry| {
            if (entry.address) |old| allocator.free(old);
            entry.address = copy;
            return;
        }
        const owned = try allocator.dupe(u8, name);
        errdefer allocator.free(owned);
        try self.entries.putNoClobber(allocator, owned, .{ .address = copy });
    }

    /// "Resolve an imports match", to the entry. `in_folders`: the name is bare, or its URL is special.
    fn find(self: *const Names, name: []const u8, in_folders: bool) ?Match {
        if (self.entries.count() == 0) return null;
        // Step 1.1, for the longest name that can be an entry of it: itself.
        if (self.entries.getEntry(name)) |entry| return if (entry.value_ptr.address) |address| .{ .address = address } else .{ .blocked = entry.key_ptr.* };
        // Step 1.2: the folders that it is in.
        if (!in_folders) return null;
        var folders: Folders = .of(name);
        while (folders.next()) |folder| if (self.entries.getEntry(folder)) |entry| {
            const address = entry.value_ptr.address orelse return .{ .blocked = entry.key_ptr.* };
            return .{ .within = .{ .folder = entry.key_ptr.*, .address = address, .rest = name[folder.len..] } };
        };
        return null;
    }

    /// Drop what this says of the name `resolved`: its own entry, and those of the folders that it is in.
    fn drop(self: *Names, resolved: []const u8, in_folders: bool) void {
        if (self.entries.getPtr(resolved)) |entry| entry.dropped = true;
        if (!in_folders) return;
        var folders: Folders = .of(resolved);
        while (folders.next()) |folder| if (self.entries.getPtr(folder)) |entry| {
            entry.dropped = true;
        };
    }

    /// "Merge module specifier maps": what `new` has beside this, less what it dropped.
    fn merge(self: *Names, allocator: Allocator, new: *const Names) error{OutOfMemory}!void {
        var entries = new.entries.iterator();
        while (entries.next()) |entry| if (!entry.value_ptr.dropped) try self.put(allocator, entry.key_ptr.*, entry.value_ptr.address, .keep);
    }
};

pub const ImportMap = struct {
    imports: Names = .{},
    /// By the address of the one script that a scope is for, or of the folder - with "/" at its end - of the scripts that it is for.
    scopes: std.StringHashMapUnmanaged(Names) = .empty,
    /// "Module integrity map": a module's address and its integrity metadata.
    integrity: std.StringHashMapUnmanaged([]const u8) = .empty,

    pub fn deinit(self: *ImportMap, allocator: Allocator) void {
        self.imports.deinit(allocator);
        var scopes = self.scopes.iterator();
        while (scopes.next()) |scope| {
            allocator.free(scope.key_ptr.*);
            scope.value_ptr.deinit(allocator);
        }
        self.scopes.deinit(allocator);
        var integrity = self.integrity.iterator();
        while (integrity.next()) |entry| {
            allocator.free(entry.key_ptr.*);
            allocator.free(entry.value_ptr.*);
        }
        self.integrity.deinit(allocator);
        self.* = .{};
    }

    /// The scope of `prefix`, which is copied, made if there is none. BORROWED until the next scope is made.
    pub fn scopeOf(self: *ImportMap, allocator: Allocator, prefix: []const u8) error{OutOfMemory}!*Names {
        if (self.scopes.getPtr(prefix)) |names| return names;
        const owned = try allocator.dupe(u8, prefix);
        errdefer allocator.free(owned);
        try self.scopes.putNoClobber(allocator, owned, .{});
        return self.scopes.getPtr(owned).?;
    }

    /// Set the integrity metadata of the module at `url`; both are copied.
    pub fn putIntegrity(self: *ImportMap, allocator: Allocator, url: []const u8, metadata: []const u8, already: Already) error{OutOfMemory}!void {
        const there = self.integrity.getPtr(url);
        if (there != null and already == .keep) return;
        const copy = try allocator.dupe(u8, metadata);
        errdefer allocator.free(copy);
        if (there) |value| {
            allocator.free(value.*);
            value.* = copy;
            return;
        }
        const owned = try allocator.dupe(u8, url);
        errdefer allocator.free(owned);
        try self.integrity.putNoClobber(allocator, owned, copy);
    }

    /// "Resolve a module specifier", steps 10 and 11: what `name` - a specifier, or the URL that it is - stands for in a script of `base`.
    /// `in_folders`: the name is bare, or its URL is special. Null: the map says nothing of it.
    pub fn find(self: *const ImportMap, name: []const u8, base: []const u8, in_folders: bool) ?Match {
        // Step 10: the script's own address, then the folders that it is in.
        if (self.scopes.count() != 0) {
            if (self.scopes.getPtr(base)) |names| if (names.find(name, in_folders)) |match| return match;
            var folders: Folders = .of(base);
            while (folders.next()) |folder| if (self.scopes.getPtr(folder)) |names| if (names.find(name, in_folders)) |match| return match;
        }
        // Step 11.
        return self.imports.find(name, in_folders);
    }

    /// "Merge existing and new import maps": what `new` says beside this map, of names that no module has `resolved`. `new` is emptied.
    ///
    /// STATED DEVIATION (docs/deviations.md): step 6.1.1 drops an entry of the new map's `imports` whose name BEGINS WITH a resolved one, which would
    /// take "/app/helper2" for "/app/helper" and leave the folder "/app/" that says another address for it. The example below the step, step 4.1 for
    /// the scopes, Chrome 160 and Firefox 162 drop the name itself and the folders that it is in, as here (Firefox also "lod" for "lodash", as the
    /// repair that waits upstream has it: whatwg/html#12167).
    pub fn merge(self: *ImportMap, allocator: Allocator, new: *ImportMap, resolved: *const Resolved) error{OutOfMemory}!void {
        defer new.deinit(allocator);
        // Steps 4.1 and 6.
        var records = resolved.records.keyIterator();
        while (records.next()) |record| {
            const name = resolved.strings.keys()[record.name];
            new.imports.drop(name, record.in_folders);
            if (new.scopes.count() == 0) continue;
            const base = resolved.strings.keys()[record.base];
            if (new.scopes.getPtr(base)) |names| names.drop(name, record.in_folders);
            var folders: Folders = .of(base);
            while (folders.next()) |folder| if (new.scopes.getPtr(folder)) |names| names.drop(name, record.in_folders);
        }
        // Steps 4.2 and 4.3.
        var scopes = new.scopes.iterator();
        while (scopes.next()) |scope| try (try self.scopeOf(allocator, scope.key_ptr.*)).merge(allocator, scope.value_ptr);
        // Step 5.
        var integrity = new.integrity.iterator();
        while (integrity.next()) |entry| try self.putIntegrity(allocator, entry.key_ptr.*, entry.value_ptr.*, .keep);
        // Step 7.
        try self.imports.merge(allocator, &new.imports);
    }
};

/// "Resolved module set": which names the page's scripts have resolved, each with the address of the script that asked. A map that comes later
/// changes none of them. The records are small, since a page has one for every import of every module: two indices into one table of strings.
pub const Resolved = struct {
    strings: std.StringArrayHashMapUnmanaged(void) = .empty,
    records: std.AutoHashMapUnmanaged(Record, void) = .empty,

    const Record = struct {
        base: u32,
        name: u32,
        /// "Specifier as a URL": null, or special.
        in_folders: bool,
    };

    pub fn deinit(self: *Resolved, allocator: Allocator) void {
        for (self.strings.keys()) |string| allocator.free(string);
        self.strings.deinit(allocator);
        self.records.deinit(allocator);
        self.* = .{};
    }

    fn indexOf(self: *Resolved, allocator: Allocator, string: []const u8) error{OutOfMemory}!u32 {
        if (self.strings.getIndex(string)) |index| return @intCast(index);
        const owned = try allocator.dupe(u8, string);
        errdefer allocator.free(owned);
        try self.strings.put(allocator, owned, {});
        return @intCast(self.strings.count() - 1);
    }

    /// "Add module to resolved module set".
    pub fn add(self: *Resolved, allocator: Allocator, base: []const u8, name: []const u8, in_folders: bool) error{OutOfMemory}!void {
        const record: Record = .{ .base = try self.indexOf(allocator, base), .name = try self.indexOf(allocator, name), .in_folders = in_folders };
        try self.records.put(allocator, record, {});
    }
};

const testing = std.testing;

fn expectMatch(expected: ?Match, found: ?Match) !void {
    const wanted = expected orelse return testing.expect(found == null);
    const match = found orelse return error.TestExpectedMatch;
    try testing.expectEqual(std.meta.activeTag(wanted), std.meta.activeTag(match));
    switch (wanted) {
        .address => |address| try testing.expectEqualStrings(address, match.address),
        .blocked => |name| try testing.expectEqualStrings(name, match.blocked),
        .within => |within| {
            try testing.expectEqualStrings(within.folder, match.within.folder);
            try testing.expectEqualStrings(within.address, match.within.address);
            try testing.expectEqualStrings(within.rest, match.within.rest);
        },
    }
}

test "a name is found by itself, then by the longest folder that it is in" {
    const allocator = testing.allocator;
    var map: ImportMap = .{};
    defer map.deinit(allocator);
    for ([_]struct { []const u8, ?[]const u8 }{
        .{ "a/", "https://x.test/a/" },
        .{ "a/b/", "https://x.test/ab/" },
        .{ "a/b/c", "https://x.test/c.js" },
        .{ "a/none/", null },
        .{ "https://x.test/old/", "https://x.test/new/" },
    }) |entry| try map.imports.put(allocator, entry[0], entry[1], .replace);
    const base = "https://x.test/page";
    try expectMatch(.{ .address = "https://x.test/c.js" }, map.find("a/b/c", base, true));
    try expectMatch(.{ .within = .{ .folder = "a/b/", .address = "https://x.test/ab/", .rest = "d/e" } }, map.find("a/b/d/e", base, true));
    try expectMatch(.{ .within = .{ .folder = "a/", .address = "https://x.test/a/", .rest = "bc" } }, map.find("a/bc", base, true));
    try expectMatch(.{ .address = "https://x.test/a/" }, map.find("a/", base, true));
    try expectMatch(.{ .blocked = "a/none/" }, map.find("a/none/x", base, true));
    try expectMatch(.{ .within = .{ .folder = "https://x.test/old/", .address = "https://x.test/new/", .rest = "x.js" } }, map.find("https://x.test/old/x.js", base, true));
    // A URL that is not special is looked for by its whole name.
    try expectMatch(null, map.find("a/x", base, false));
    try expectMatch(null, map.find("a", base, true));
    try expectMatch(null, map.find("", base, true));
}

test "a script's scopes are asked from the narrowest to the widest, then the imports" {
    const allocator = testing.allocator;
    var map: ImportMap = .{};
    defer map.deinit(allocator);
    try map.imports.put(allocator, "a", "https://x.test/0", .replace);
    try map.imports.put(allocator, "d", "https://x.test/d", .replace);
    for ([_][3][]const u8{
        .{ "https://x.test/", "a", "https://x.test/1" },
        .{ "https://x.test/", "b", "https://x.test/b1" },
        .{ "https://x.test/js/", "a", "https://x.test/2" },
        .{ "https://x.test/js/main", "a", "https://x.test/3" },
    }) |row| try (try map.scopeOf(allocator, row[0])).put(allocator, row[1], row[2], .replace);
    try expectMatch(.{ .address = "https://x.test/3" }, map.find("a", "https://x.test/js/main", true));
    // A scope without "/" at its end is one address, no prefix.
    try expectMatch(.{ .address = "https://x.test/2" }, map.find("a", "https://x.test/js/main2", true));
    try expectMatch(.{ .address = "https://x.test/2" }, map.find("a", "https://x.test/js/", true));
    try expectMatch(.{ .address = "https://x.test/b1" }, map.find("b", "https://x.test/js/main", true));
    try expectMatch(.{ .address = "https://x.test/1" }, map.find("a", "https://x.test/js", true));
    try expectMatch(.{ .address = "https://x.test/0" }, map.find("a", "https://y.test/", true));
    try expectMatch(.{ .address = "https://x.test/d" }, map.find("d", "https://x.test/js/main", true));
}

test "a further map changes neither what the first says nor what was resolved" {
    const allocator = testing.allocator;
    var map: ImportMap = .{};
    defer map.deinit(allocator);
    var resolved: Resolved = .{};
    defer resolved.deinit(allocator);
    try map.imports.put(allocator, "first", "https://x.test/1", .replace);
    try map.putIntegrity(allocator, "https://x.test/1", "sha256-1", .replace);
    try resolved.add(allocator, "https://x.test/js/main", "https://x.test/app/helper", true);
    try resolved.add(allocator, "https://x.test/js/main", "https://x.test/app/helper", true);
    try testing.expectEqual(1, resolved.records.count());
    var new: ImportMap = .{};
    for ([_][2][]const u8{
        .{ "first", "https://x.test/2" },
        .{ "second", "https://x.test/2" },
        .{ "https://x.test/app/", "https://x.test/folder/" },
        .{ "https://x.test/app/helper", "https://x.test/helper" },
        .{ "https://x.test/app/helper2", "https://x.test/helper2" },
    }) |row| try new.imports.put(allocator, row[0], row[1], .replace);
    try (try new.scopeOf(allocator, "https://x.test/js/")).put(allocator, "https://x.test/app/", "https://x.test/scoped/", .replace);
    try (try new.scopeOf(allocator, "https://x.test/else/")).put(allocator, "https://x.test/app/", "https://x.test/else/", .replace);
    try new.putIntegrity(allocator, "https://x.test/1", "sha256-2", .replace);
    try new.putIntegrity(allocator, "https://x.test/2", "sha256-2", .replace);
    try map.merge(allocator, &new, &resolved);
    try testing.expectEqual(0, new.imports.entries.count());
    const base = "https://x.test/js/main";
    try expectMatch(.{ .address = "https://x.test/1" }, map.find("first", base, true));
    try expectMatch(.{ .address = "https://x.test/2" }, map.find("second", base, true));
    try expectMatch(null, map.find("https://x.test/app/helper", base, true));
    try expectMatch(null, map.find("https://x.test/app/other", base, true));
    try expectMatch(.{ .address = "https://x.test/helper2" }, map.find("https://x.test/app/helper2", base, true));
    // The scope of other scripts keeps what it says of the name.
    try expectMatch(.{ .within = .{ .folder = "https://x.test/app/", .address = "https://x.test/else/", .rest = "helper" } }, map.find("https://x.test/app/helper", "https://x.test/else/x", true));
    try testing.expectEqualStrings("sha256-1", map.integrity.get("https://x.test/1").?);
    try testing.expectEqualStrings("sha256-2", map.integrity.get("https://x.test/2").?);
}

test "a map that finds no memory is whole" {
    const Try = struct {
        fn run(allocator: Allocator) !void {
            var map: ImportMap = .{};
            defer map.deinit(allocator);
            var resolved: Resolved = .{};
            defer resolved.deinit(allocator);
            try resolved.add(allocator, "https://x.test/", "a", true);
            try map.imports.put(allocator, "b/", "https://x.test/b/", .replace);
            var new: ImportMap = .{};
            errdefer new.deinit(allocator);
            try new.imports.put(allocator, "a", "https://x.test/a", .replace);
            try new.imports.put(allocator, "c", null, .replace);
            try new.imports.put(allocator, "c", "https://x.test/c", .replace);
            try (try new.scopeOf(allocator, "https://x.test/")).put(allocator, "d", "https://x.test/d", .replace);
            try new.putIntegrity(allocator, "https://x.test/a", "sha256-1", .replace);
            try new.putIntegrity(allocator, "https://x.test/a", "sha256-2", .replace);
            try map.merge(allocator, &new, &resolved);
        }
    };
    try testing.checkAllAllocationFailures(testing.allocator, Try.run, .{});
}
