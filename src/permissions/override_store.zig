//! Permissions 3.2: the Browser's automation overrides, before the platform
//! default. A BrowserScope supplement owns this store; it contains values,
//! never realms, platform objects, or script handles.
//!
//! The caller supplies the feature's already-generated permission key.
//! Key generation belongs to the environment settings object (5.1 step 5),
//! not to this store: an origin or site guessed from a URL is not a key.
const std = @import("std");
const types = @import("types.zig");
const Descriptor = types.PermissionDescriptor;
const State = types.PermissionState;

pub const OverrideStore = struct {
    allocator: std.mem.Allocator,
    mutex: std.Io.Mutex = .init,
    entries: std.HashMapUnmanaged(Key, States, KeyContext, 80) = .empty,

    /// The key of what is set for every origin at once (CDP Browser.setPermission and
    /// grantPermissions with no `origin`), which stands where a permission key has none of
    /// its own: no permission key is empty.
    pub const everywhere = "";

    /// The permission keys of one origin, as the features' key generators give them.
    pub const Keys = struct {
        /// The top-level origin (Permissions 5.1, the default).
        origin: []const u8 = everywhere,
        /// Storage Access 4: the pair of the top-level site and the requester's.
        sites: []const u8 = everywhere,

        pub fn of(self: Keys, name: types.PermissionName) []const u8 {
            return if (name == .storage_access) self.sites else self.origin;
        }
    };

    const Key = struct { permission_key: []const u8, name: types.PermissionName };
    const States = [2]?State;
    const KeyContext = struct {
        pub fn hash(_: @This(), key: Key) u64 {
            var h = std.hash.Wyhash.init(0);
            h.update(key.permission_key);
            h.update(&.{@backingInt(key.name)});
            return h.final();
        }

        pub fn eql(_: @This(), a: Key, b: Key) bool {
            return a.name == b.name and std.mem.eql(u8, a.permission_key, b.permission_key);
        }
    };

    pub fn init(allocator: std.mem.Allocator) OverrideStore {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *OverrideStore) void {
        var entries = self.entries.keyIterator();
        while (entries.next()) |key| self.allocator.free(key.permission_key);
        self.entries.deinit(self.allocator);
    }

    /// Permissions 3.2 "get a permission store entry", steps 1-2. Absence
    /// is distinct from an explicit prompt, which overrides a platform grant.
    pub fn get(self: *OverrideStore, permission_key: []const u8, descriptor: Descriptor) ?State {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        const names = partsOf(descriptor.name);
        if (names.len == 1) return self.entryOf(permission_key, descriptor);
        // Granted where each of them is, and denied where one is.
        var found: ?State = null;
        for (names, 0..) |name, index| {
            const state = self.entryOf(permission_key, .simple(name));
            if (state == .denied) return .denied;
            found = if (index == 0 or std.meta.eql(state, found)) state else .prompt;
        }
        return found;
    }

    /// The permissions that `name` stands for: itself, but for the older name of
    /// the two of Local Network Access (2.6, the note). Chrome 160 keeps a state
    /// of its own for that one, which a client's grant of the two leaves at
    /// "denied": here it says what a request will come to (GitHub #1679).
    pub fn partsOf(name: types.PermissionName) []const types.PermissionName {
        return switch (name) {
            .local_network_access => &.{ .local_network, .loopback_network },
            inline else => |one| &.{one},
        };
    }

    /// `get` for a permission with a state of its own. Under the lock.
    fn entryOf(self: *const OverrideStore, permission_key: []const u8, descriptor: Descriptor) ?State {
        for ([_][]const u8{ permission_key, everywhere }) |key| {
            const states = self.entries.get(.{ .permission_key = key, .name = descriptor.name }) orelse continue;
            if (states[strength(descriptor)]) |state| return state;
        }
        return null;
    }

    /// Permissions 3.2 "set a permission store entry", steps 1-3. Returns
    /// whether any descriptor's value changed. A replacement allocates
    /// nothing; a failed insertion leaves all entries unchanged. `descriptor` is
    /// of a permission with a state of its own (`partsOf`).
    pub fn set(self: *OverrideStore, permission_key: []const u8, descriptor: Descriptor, state: State) std.mem.Allocator.Error!bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        const key: Key = .{ .permission_key = permission_key, .name = descriptor.name };
        if (self.entries.getPtr(key)) |states| return update(states, descriptor, state);

        const owned_key = try self.allocator.dupe(u8, permission_key);
        errdefer self.allocator.free(owned_key);
        var states: States = @splat(null);
        _ = update(&states, descriptor, state);
        try self.entries.put(self.allocator, .{ .permission_key = owned_key, .name = descriptor.name }, states);
        return true;
    }

    /// `granted` are granted for `keys`, and every other permission is denied,
    /// whatever was set before (Chromium PermissionOverrides::GrantPermissions). A
    /// failure leaves all entries unchanged.
    pub fn grantAlone(self: *OverrideStore, keys: Keys, granted: []const Descriptor) std.mem.Allocator.Error!void {
        const names = comptime std.enums.values(types.PermissionName);
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var owned: [names.len][]u8 = undefined;
        var made: usize = 0;
        errdefer for (owned[0..made]) |key| self.allocator.free(key);
        for (names) |name| {
            if (partsOf(name).len != 1) continue;
            if (self.entries.contains(.{ .permission_key = keys.of(name), .name = name })) continue;
            owned[made] = try self.allocator.dupe(u8, keys.of(name));
            made += 1;
        }
        try self.entries.ensureUnusedCapacity(self.allocator, @intCast(made));
        var next: usize = 0;
        for (names) |name| {
            if (partsOf(name).len != 1) continue;
            if (self.entries.getPtr(.{ .permission_key = keys.of(name), .name = name })) |states| {
                states.* = @splat(.denied);
                continue;
            }
            self.entries.putAssumeCapacity(.{ .permission_key = owned[next], .name = name }, @splat(.denied));
            next += 1;
        }
        for (granted) |descriptor| for (partsOf(descriptor.name)) |name| {
            _ = update(self.entries.getPtr(.{ .permission_key = keys.of(name), .name = name }).?, .{ .name = name, .extra = descriptor.extra }, .granted);
        };
    }

    /// What the store has for one permission, as another process is told it (away.zig).
    pub const Entry = struct {
        name: types.PermissionName,
        /// For every key at once (`everywhere`), and not for the one that was asked for.
        is_everywhere: bool,
        /// `strength`'s two.
        weak: ?State,
        strong: ?State,
    };

    /// All that `get` could answer for `permission_key`. `arena`'s.
    pub fn entriesOf(self: *OverrideStore, arena: std.mem.Allocator, permission_key: []const u8) std.mem.Allocator.Error![]const Entry {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var found: std.ArrayListUnmanaged(Entry) = .empty;
        var each = self.entries.iterator();
        while (each.next()) |entry| {
            const is_everywhere = entry.key_ptr.permission_key.len == 0;
            if (!is_everywhere and !std.mem.eql(u8, entry.key_ptr.permission_key, permission_key)) continue;
            try found.append(arena, .{ .name = entry.key_ptr.name, .is_everywhere = is_everywhere, .weak = entry.value_ptr[0], .strong = entry.value_ptr[1] });
        }
        return found.items;
    }

    /// `entries` is all that there is for `permission_key` and for every key at once. For want
    /// of memory less of it.
    pub fn replace(self: *OverrideStore, permission_key: []const u8, entries: []const Entry) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        // (A key stays, with nothing said of it: no more come than sites.)
        for (std.enums.values(types.PermissionName)) |name| for ([_][]const u8{ permission_key, everywhere }) |key| {
            if (self.entries.getPtr(.{ .permission_key = key, .name = name })) |states| states.* = @splat(null);
        };
        for (entries) |entry| {
            const said: States = .{ entry.weak, entry.strong };
            const key: Key = .{ .permission_key = if (entry.is_everywhere) everywhere else permission_key, .name = entry.name };
            if (self.entries.getPtr(key)) |states| {
                states.* = said;
                continue;
            }
            const owned_key = self.allocator.dupe(u8, key.permission_key) catch return;
            self.entries.put(self.allocator, .{ .permission_key = owned_key, .name = key.name }, said) catch return self.allocator.free(owned_key);
        }
    }

    /// Every override gone: the store as a new Browser's (the automation's
    /// reset, BrowserStore.resetOverrides).
    pub fn clear(self: *OverrideStore) void {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        var entries = self.entries.keyIterator();
        while (entries.next()) |key| self.allocator.free(key.permission_key);
        self.entries.clearAndFree(self.allocator);
    }

    fn update(states: *States, descriptor: Descriptor, state: State) bool {
        const before = states.*;
        const index = strength(descriptor);
        states[index] = state;
        // Permissions 4's partial order: granting the stronger descriptor
        // grants the weaker; denying the weaker denies the stronger. When
        // resetting either side to prompt, remove an incompatible prior
        // grant/denial on the other side. Both states change under one lock.
        // Compare Chromium PermissionOverrides::Set (content/browser/
        // permissions/permission_overrides.cc): related MIDI overrides are
        // updated together before subscriptions are notified.
        if (hasStrength(descriptor.name)) {
            if (index == 1) {
                if (state == .granted or states[0] == .denied) states[0] = state;
            } else if (state == .denied or states[1] == .granted) {
                states[1] = state;
            }
        }
        return !std.meta.eql(before, states.*);
    }

    fn hasStrength(name: types.PermissionName) bool {
        return switch (name) {
            .midi, .camera, .push => true,
            else => false,
        };
    }

    /// `strength`, as a word that crosses to another process (away.zig), and back.
    pub fn isStrong(descriptor: Descriptor) bool {
        return strength(descriptor) == 1;
    }

    pub fn descriptorOf(name: types.PermissionName, is_strong: bool) Descriptor {
        return .{ .name = name, .extra = switch (name) {
            .midi => .{ .midi = .{ .sysex = is_strong } },
            .camera => .{ .camera = .{ .pan_tilt_zoom = is_strong } },
            .push => .{ .push = .{ .user_visible_only = !is_strong } },
            else => .none,
        } };
    }

    /// The feature specifications' descriptor defaults and partial orders:
    /// MIDI sysex and camera panTiltZoom strengthen a grant; push's
    /// userVisibleOnly restricts one, so false is the stronger descriptor.
    fn strength(descriptor: Descriptor) u1 {
        return @intFromBool(switch (descriptor.name) {
            .midi => descriptor.extra == .midi and descriptor.extra.midi.sysex,
            .camera => descriptor.extra == .camera and descriptor.extra.camera.pan_tilt_zoom,
            .push => descriptor.extra != .push or !descriptor.extra.push.user_visible_only,
            else => false,
        });
    }
};
