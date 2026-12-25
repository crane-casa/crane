//! The audio and the video tracks of a media element's resource (HTML 4.8.11.10; GitHub #223): AudioTrackList, VideoTrackList, and what is in them.
//!
//! They are what the decoder told and nothing else: so many tracks of a kind (platform.MediaMetadata), of which the first is the one that plays. It says no
//! more of a track, so its `id` is its number, from "1" on, the first one's `kind` is "main", and its label and its language are not known.
//!
//! Safari has them; Chrome and Firefox have them behind a flag. The objects are made when script asks for a list, and an element that nobody asks keeps two
//! numbers.

const std = @import("std");
const common = @import("runtime.zig");
const dom = @import("dom");
const engine = @import("engine");
const interfaces = @import("interfaces");
const invariant = @import("invariant");
const runtime = @import("runtime");

const Allocator = std.mem.Allocator;
const Instance = runtime.Instance;
const Link = dom.same_object.Link;

pub const Kind = enum { audio, video };

/// What an AudioTrack and a VideoTrack hold.
pub const Track = struct {
    pub const embedded_in_state = true;

    /// Its place among the tracks of its kind in the resource, from 1 on.
    number: u32 = 0,
    /// Enabled, or selected.
    is_on: bool = false,
    /// The list that it is in: none once its element has another resource.
    list: ?Link = null,
};

/// What an AudioTrackList and a VideoTrackList hold.
pub const List = struct {
    pub const embedded_in_state = true;

    tracks: std.ArrayList(Link) = .empty,
    /// The media element, which the list's events are queued for.
    media: ?Link = null,

    fn at(self: *const List, index: usize) ?*Instance {
        if (index >= self.tracks.items.len or !self.tracks.items[index].isLive()) return null;
        return self.tracks.items[index].instance;
    }
};

pub const audio = Of(.audio);
pub const video = Of(.video);

/// The steps of the two interfaces of a kind.
fn Of(comptime kind: Kind) type {
    const TrackInterface = switch (kind) {
        .audio => interfaces.AudioTrack,
        .video => interfaces.VideoTrack,
    };
    const ListInterface = switch (kind) {
        .audio => interfaces.AudioTrackList,
        .video => interfaces.VideoTrackList,
    };
    return struct {
        const TrackOwn = runtime.OwnState(TrackInterface.State, Track);
        const ListOwn = runtime.OwnState(ListInterface.State, List);
        const list_slot: engine.TracedSlot = .{ .name = TrackInterface.Meta.name ++ ":list" };

        fn trackSlot(buffer: *[40]u8, track: *const Instance) engine.TracedSlot {
            return .{ .name = std.fmt.bufPrint(buffer, "track:{x}", .{@intFromPtr(track)}) catch |err| invariant.unexpected(err, @src()) };
        }

        pub fn initTrack(track: *Instance, _: Allocator, comptime Made: type, _: anytype) !void {
            TrackOwn.createFor(Made, track).* = .{};
        }
        pub fn deinitTrack(track: *Instance) void {
            engine.forgetTracedChild(track, list_slot);
            TrackOwn.remove(track);
        }
        pub fn initList(list: *Instance, _: Allocator, comptime Made: type, _: anytype) !void {
            ListOwn.createFor(Made, list).* = .{};
        }
        pub fn deinitList(list: *Instance) void {
            const own = ListOwn.get(list) orelse return;
            // (By their names: the collector may have taken a track first.)
            for (own.tracks.items) |track| {
                var buffer: [40]u8 = undefined;
                engine.forgetTracedChild(list, trackSlot(&buffer, track.instance));
            }
            own.tracks.deinit(list.ctx.allocator);
            ListOwn.remove(list);
        }

        /// The list of `media`, whose resource has `count` tracks of the kind.
        pub fn create(media: *Instance, count: u32) !*Instance {
            const list = try ListInterface.init(media.ctx.allocator, media.ctx);
            errdefer list.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(list));
            (ListOwn.get(list) orelse return error.InvalidStateError).media = .to(media);
            while (lengthOf(list) < count) _ = try add(list);
            return list;
        }

        /// 4.8.11.5, "If the media resource is found to have an audio track", or a video track: the ones up to `count`.
        pub fn found(list: *Instance, count: u32) !void {
            while (lengthOf(list) < count) {
                // 1-6.
                const track = try add(list);
                // 7. "Fire an event named addtrack at this AudioTrackList object, using TrackEvent" (in a task of its own, as the events of the element).
                try queueEvent(list, try .track(list, "addtrack", track));
            }
        }

        fn add(list: *Instance) !*Instance {
            const own = ListOwn.get(list) orelse return error.InvalidStateError;
            const allocator = list.ctx.allocator;
            try own.tracks.ensureUnusedCapacity(allocator, 1);
            // 1.
            const track = try TrackInterface.init(allocator, list.ctx);
            errdefer track.releaseIfUnwrapped(runtime.SlabAllocator.generationOf(track));
            // 2. (Kept, then listed: lane traceerr1.)
            var buffer: [40]u8 = undefined;
            try engine.traceChildChecked(list, track, trackSlot(&buffer, track));
            errdefer engine.forgetTracedChild(list, trackSlot(&buffer, track));
            // Whoever has a track hears of it in its list.
            try engine.traceChildChecked(track, list, list_slot);
            // 3-6. The first one is the one that plays.
            const number: u32 = @intCast(own.tracks.items.len + 1);
            (TrackOwn.get(track) orelse return error.InvalidStateError).* = .{ .number = number, .is_on = number == 1, .list = .to(list) };
            own.tracks.appendAssumeCapacity(.to(track));
            return track;
        }

        /// 4.8.11.5, "forget the media element's media-resource-specific tracks": the list is empty, and "no events are fired".
        pub fn empty(list: *Instance) void {
            const own = ListOwn.get(list) orelse return;
            for (own.tracks.items) |link| {
                var buffer: [40]u8 = undefined;
                engine.forgetTracedChild(list, trackSlot(&buffer, link.instance));
                if (!link.isLive()) continue;
                engine.forgetTracedChild(link.instance, list_slot);
                if (TrackOwn.get(link.instance)) |track| track.list = null;
            }
            own.tracks.clearRetainingCapacity();
        }

        pub fn lengthOf(list: *Instance) u32 {
            return @intCast((ListOwn.get(list) orelse return 0).tracks.items.len);
        }

        pub fn itemOf(list: *Instance, index: u32) error{IndexSizeError}!*Instance {
            return (ListOwn.get(list) orelse return error.IndexSizeError).at(index) orelse error.IndexSizeError;
        }

        pub fn byId(list: *Instance, id: []const u8) ?*Instance {
            const own = ListOwn.get(list) orelse return null;
            for (0..own.tracks.items.len) |index| {
                const track = own.at(index) orelse continue;
                var buffer: [10]u8 = undefined;
                if (std.mem.eql(u8, id, numberOf(track, &buffer))) return track;
            }
            return null;
        }

        /// `selectedIndex`: -1 for none.
        pub fn selectedIndexOf(list: *Instance) i32 {
            const own = ListOwn.get(list) orelse return -1;
            for (0..own.tracks.items.len) |index| if (isOn(own.at(index) orelse continue)) return @intCast(index);
            return -1;
        }

        fn numberOf(track: *Instance, buffer: *[10]u8) []const u8 {
            return std.fmt.bufPrint(buffer, "{d}", .{(TrackOwn.get(track) orelse return "").number}) catch |err| invariant.unexpected(err, @src());
        }

        pub fn idOf(track: *Instance) !runtime.DOMString {
            var buffer: [10]u8 = undefined;
            return .initDupe(track.ctx.allocator, numberOf(track, &buffer));
        }

        pub fn kindOf(track: *Instance) runtime.DOMString {
            const own = TrackOwn.get(track) orelse return .initEmpty();
            return .initInterned(if (own.number == 1) "main" else "");
        }

        pub fn isOn(track: *Instance) bool {
            return (TrackOwn.get(track) orelse return false).is_on;
        }

        /// The setter of `enabled`, or of `selected`: the track is on or off, and where it is in a list "the user agent must queue a media element task given
        /// the media element to fire an event named change" at that. Of the video tracks in a list one is on at most.
        pub fn set(track: *Instance, is_on: bool) !void {
            const own = TrackOwn.get(track) orelse return error.InvalidStateError;
            if (own.is_on == is_on) return;
            own.is_on = is_on;
            const link = own.list orelse return;
            if (!link.isLive()) return;
            if (kind == .video and is_on) for ((ListOwn.get(link.instance) orelse return).tracks.items) |other| {
                if (other.instance != track and other.isLive()) if (TrackOwn.get(other.instance)) |its| {
                    its.is_on = false;
                };
            };
            try queueEvent(link.instance, try .init(link.instance, "change"));
        }

        /// "Queue a media element task given the media element" that dispatches `event`.
        fn queueEvent(list: *Instance, event: common.Event) !void {
            errdefer event.deinit();
            const media = (ListOwn.get(list) orelse return error.InvalidStateError).media orelse return error.InvalidStateError;
            // An element that is gone fires nothing.
            if (!media.isLive()) return event.deinit();
            const task = try list.ctx.allocator.create(EventTask);
            task.* = .{ .allocator = list.ctx.allocator, .event = event };
            dom.element_tasks.queueElementTask(media.instance, .media_element_event, EventTask.run, task, EventTask.drop) catch |err| {
                list.ctx.allocator.destroy(task);
                return err;
            };
        }
    };
}

const EventTask = struct {
    allocator: Allocator,
    event: common.Event,

    fn run(data: ?*anyopaque) void {
        const self: *EventTask = @ptrCast(@alignCast(data.?));
        self.event.dispatch();
        drop(data);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *EventTask = @ptrCast(@alignCast(data.?));
        const allocator = self.allocator;
        self.event.deinit();
        allocator.destroy(self);
    }
};
