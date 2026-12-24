//! Implementation for WorkerLocation interface
//!
//! Spec: HTML Standard § 10.1.2 The WorkerLocation interface
//! https://html.spec.whatwg.org/#workerlocation
//!
//! The WorkerLocation interface provides URL information about the worker's
//! script location, similar to the Location object for windows but read-only.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const WorkerLocation = interfaces.WorkerLocation;

// The URL Standard: the worker's URL as a URL record, and its getters'
// serializations (the same ones URL's getters use).
const api_parser = @import("api_parser");
const url_serializer = @import("url_serializer");
const Part = url_serializer.Part;

// Import workers infrastructure
const html_core = @import("html_core");
const workers = html_core.workers;
const InternalWorkerLocation = workers.WorkerLocation;

pub const State = WorkerLocation.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for WorkerLocation implementation
///
/// Contains a reference to the backing WorkerLocation from src/html/workers/.
pub const InternalState = struct {
    /// Backing implementation from workers module
    internal_location: *InternalWorkerLocation,

    /// Allocator used for this state
    allocator: std.mem.Allocator,

    /// Whether this object owns `internal_location`. A WorkerGlobalScope lends its own:
    /// the global scope owns it and outlives every object in its realm.
    owned: bool = true,

    /// The worker's url, serialized, which every member but `origin` gives a part of: made by the first to be read, and good for the
    /// worker's life.
    text: ?url_serializer.Text = null,

    pub fn deinit(self: *InternalState) void {
        if (self.text) |*text| text.deinit(self.allocator);
        if (self.owned) self.internal_location.deinit();
    }
};

/// A WorkerGlobalScope lends its own worker location record at construction
/// (its location getter): HTML's WorkerLocation "has an associated
/// WorkerGlobalScope object", whose url it reads. The global scope owns the
/// record and outlives every object in its realm.
pub const construction_args = .{"location"};

/// WorkerLocation's own construction steps: its state over the lent record.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    if (!@hasField(@TypeOf(args), "location")) return;
    const internal = try allocator.create(InternalState);
    internal.* = .{ .internal_location = args.location, .allocator = allocator, .owned = false };
    instance.getState(State).own._internal = internal;
}

/// WorkerLocation's own teardown.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        internal.deinit();
        internal.allocator.destroy(internal);
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// The worker's url, as a URL record gives its parts: its global scope's url, parsed by the URL Standard. The internal location split the
/// string by hand and found a scheme only after "://", so a data: worker's protocol was "" and its pathname "/".
fn textOf(internal: *InternalState) !*const url_serializer.Text {
    if (internal.text == null) {
        var record = api_parser.parseURL(internal.allocator, internal.internal_location.getHref(), null) catch return error.InvalidStateError;
        defer record.deinit();
        internal.text = try .of(internal.allocator, &record);
    }
    return &internal.text.?;
}

/// `part`'s getter: "return" the part "of this's WorkerGlobalScope object's url", OWNED by the realm's allocator, which the binding frees
/// it with.
fn read(instance: *runtime.Instance, comptime part: Part) !runtime.USVString {
    const internal = (instance.stateAs(State) orelse return error.InvalidStateError).own._internal orelse return error.InvalidStateError;
    return instance.ctx.allocator.dupe(u8, (try textOf(internal)).get(part).?);
}

/// `part`'s direct member (codegen direct_members.zig): BORROWED, for the binding to hand over.
fn readDirect(state: *const State, comptime part: Part) error{AskGeneric}![]const u8 {
    const text = textOf(state.own._internal orelse return error.AskGeneric) catch return error.AskGeneric;
    return text.get(part) orelse error.AskGeneric;
}

pub fn get_href(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .href);
}

pub fn direct_href(location: *const State) error{AskGeneric}![]const u8 {
    return readDirect(location, .href);
}

/// Getter for origin
///
/// Spec: HTML Standard § 10.1.2
/// "The origin attribute must return the serialization of the WorkerLocation
/// object's url's origin."
pub fn get_origin(instance: *runtime.Instance) anyerror!runtime.USVString {
    const internal = (instance.stateAs(State) orelse return error.InvalidStateError).own._internal orelse return error.InvalidStateError;
    return instance.ctx.allocator.dupe(u8, internal.internal_location.getOrigin());
}

pub fn direct_origin(location: *const State) error{AskGeneric}![]const u8 {
    const internal = location.own._internal orelse return error.AskGeneric;
    return internal.internal_location.getOrigin();
}

pub fn get_protocol(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .protocol);
}

pub fn direct_protocol(location: *const State) error{AskGeneric}![]const u8 {
    return readDirect(location, .protocol);
}

pub fn get_host(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .host);
}

pub fn direct_host(location: *const State) error{AskGeneric}![]const u8 {
    return readDirect(location, .host);
}

pub fn get_hostname(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .hostname);
}

pub fn direct_hostname(location: *const State) error{AskGeneric}![]const u8 {
    return readDirect(location, .hostname);
}

pub fn get_port(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .port);
}

pub fn direct_port(location: *const State) error{AskGeneric}![]const u8 {
    return readDirect(location, .port);
}

pub fn get_pathname(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .pathname);
}

pub fn direct_pathname(location: *const State) error{AskGeneric}![]const u8 {
    return readDirect(location, .pathname);
}

pub fn get_search(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .search);
}

pub fn direct_search(location: *const State) error{AskGeneric}![]const u8 {
    return readDirect(location, .search);
}

pub fn get_hash(instance: *runtime.Instance) anyerror!runtime.USVString {
    return read(instance, .hash);
}

pub fn direct_hash(location: *const State) error{AskGeneric}![]const u8 {
    return readDirect(location, .hash);
}
