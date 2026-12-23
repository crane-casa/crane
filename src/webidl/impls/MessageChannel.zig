//! Implementation for MessageChannel interface
//!
//! Spec: HTML Standard § 9.3.1 Message channels
//! https://html.spec.whatwg.org/#message-channels
//!
//! A MessageChannel object has an associated port 1 and an associated port 2,
//! both MessagePort objects. On creation, the channel's two ports are entangled.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const MessageChannel = interfaces.MessageChannel;

// The channel the two ports share (its ends may later live on two
// threads), and the hook that makes a MessagePort on an end of it.
const dom = @import("dom");
const port_channels = dom.port_channels;
const message_ports = dom.message_ports;

// A channel keeps the ports it has handed out alive for as long as it lives.
const same_object = @import("dom").same_object;

pub const State = MessageChannel.State;

pub const ImplError = error{
    NotImplemented,
    OutOfMemory,
};

/// A channel's own state, kept by value in its State (runtime.OwnState), whose
/// `port1` and `port2` are the ports.
pub const InternalState = struct {
    pub const embedded_in_state = true;

    /// The two ports' edges have a place each in the channel's wrapper
    /// (engine.TracedSlot.field).
    pub const traced_fields: u8 = 2;

    /// Whether the constructor made the two ports.
    made: bool = false,

    /// Which of the two script was handed. The collector owns such a port,
    /// and the channel's wrapper keeps it: `port1` and `port2` are
    /// [SameObject], and the channel's state points at them where V8 cannot
    /// see - so a port script reached only through its channel
    /// (`channel.port2.postMessage(...)` with nothing else holding port2) was
    /// collected while the channel lived, and the next `channel.port2` handed
    /// out a freed slot. Blink traces both from MessageChannel::Trace; so does
    /// this (same_object.Traced: an edge, not a root).
    exposed: [2]bool = .{ false, false },
};

const Own = runtime.OwnState(State, InternalState);

/// The edge that keeps an exposed port.
fn edgeTo(side: u1, drawn: bool) same_object.Traced {
    return .{ .slot = switch (side) {
        0 => .{ .name = "port1", .field = 0 },
        1 => .{ .name = "port2", .field = 1 },
    }, .drawn = drawn };
}

/// A channel's own construction steps: its constructor makes the ports.
pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime StateType: type, _: anytype) !void {
    Own.createFor(StateType, instance).* = .{};
}

/// A channel's own teardown.
///
/// A port script was handed is wrapped, and is the collector's: only the edge
/// goes, if the collector did not take it with the channel. One never handed
/// out is this channel's alone, and goes WHOLE with it (runtime.gc.
/// releaseOwned): its destructor and its storage. Only the destructor ran here
/// before - the interface's deinit, which leaves the slab slot and state block
/// - so every port script never read stayed until its Browser ended (lane
/// pageretention1). WebKit's MessageChannel holds a Ref<MessagePort> per port
/// and Blink traces Member<MessagePort>: a full owning reference.
///
/// Nothing else reaches the port's slot once its destructor ran. Its peer never
/// points at it: the two ports share a dom.port_channels Channel, and what
/// reaches THIS port is its own end's owner record (receiver + slab
/// generation), which the destructor's End.discard clears under the channel's
/// mutex, moving the end's epoch on - so a task already in flight, on any
/// thread, finds no owner (Notify.run reads the owner under the lock, by
/// epoch) - and every hook checks the generation besides (MessagePort.
/// liveReceiver). Its pending-activity keep, its entry in its realm's list of
/// ports and its event handlers go with the destructor too (MessagePort's
/// teardown).
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = Own.get(instance) orelse return;
    if (internal.made) {
        const state = instance.getState(State);
        for ([_]*runtime.Instance{ state.own.port1, state.own.port2 }, internal.exposed, 0..) |port, exposed, side| {
            if (exposed) {
                var edge = edgeTo(@intCast(side), true);
                edge.release(instance);
            } else runtime.gc.releaseOwned(port);
        }
    }
    Own.remove(instance);
}

/// Constructor implementation
/// Spec: § 9.3.1 MessageChannel()
///
/// Creates a new MessageChannel with two entangled MessagePort objects.
pub fn call_constructor(instance: *runtime.Instance) !void {
    const ctx = instance.ctx;
    var state = instance.getState(State);

    // "Set this's port 1 to a new MessagePort in this's relevant realm. Set
    // this's port 2 to a new MessagePort in this's relevant realm. Entangle
    // this's port 1 and this's port 2." - two ports on the two ends of a new
    // channel, entangled from the start.
    const channel = try port_channels.Channel.create(port_channels.allocatorFor(ctx));
    const port1_instance = message_ports.adopt(ctx, channel.end(0)) catch |err| {
        channel.end(1).discard();
        return err;
    };
    // A port made here is the construction's until the channel holds it:
    // freed whole (its destructor alone left its slot and State).
    errdefer runtime.gc.releaseOwned(port1_instance);
    // `adopt` takes the end whatever happens.
    const port2_instance = try message_ports.adopt(ctx, channel.end(1));
    errdefer runtime.gc.releaseOwned(port2_instance);

    // Store ports in state
    state.own.port1 = port1_instance;
    state.own.port2 = port2_instance;

    Own.get(instance).?.made = true;
}

/// Getter for port1
/// Spec: The port1 getter steps are to return this's port 1.
pub fn get_port1(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return expose(instance, 0);
}

/// Getter for port2
/// Spec: The port2 getter steps are to return this's port 2.
pub fn get_port2(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return expose(instance, 1);
}

/// The port of `side`, for script: the collector's from now on.
fn expose(instance: *runtime.Instance, comptime side: u1) anyerror!*runtime.Instance {
    const state = instance.getState(State);
    const port = if (side == 0) state.own.port1 else state.own.port2;
    const internal = Own.get(instance).?;
    if (!internal.exposed[side]) {
        // Exposed only once the edge is drawn (lane traceerr1).
        var edge = edgeTo(side, false);
        try edge.hold(instance, port);
        internal.exposed[side] = true;
    }
    return port;
}
