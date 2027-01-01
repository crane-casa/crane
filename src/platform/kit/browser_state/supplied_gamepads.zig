//! The gamepads of one Browser that its embedder supplies (docs/platform-protocol.md 6.10.9): Crane reads no USB or Bluetooth
//! device itself, and a program in a console, a set-top box or a car has its own way to them. It gives the whole list at the pace
//! at which it reads its devices; here that list is kept, and a list that says something new becomes one `gamepads_changed`.
//!
//! An adapter that reads the system's own (GameController, evdev) answers the same operations.

const std = @import("std");
const platform = @import("platform");

pub const SuppliedGamepads = struct {
    allocator: std.mem.Allocator,
    /// Guards the list, which the embedder's thread writes and the Browser's reads.
    mutex: std.Io.Mutex = .init,
    pads: std.ArrayListUnmanaged(platform.GamepadState) = .empty,
    /// Who moves the motors. The Browser's thread alone.
    listener: ?platform.GamepadEffectListener = null,

    pub fn init(allocator: std.mem.Allocator) SuppliedGamepads {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *SuppliedGamepads) void {
        self.pads.deinit(self.allocator);
    }

    pub fn read(self: *SuppliedGamepads, out: []platform.GamepadState) usize {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        const room = @min(out.len, self.pads.items.len);
        @memcpy(out[0..room], self.pads.items[0..room]);
        return self.pads.items.len;
    }

    /// True where `pads` is not what there was.
    pub fn supply(self: *SuppliedGamepads, pads: []const platform.GamepadState) error{OutOfMemory}!bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        if (self.pads.items.len == pads.len) {
            for (self.pads.items, pads) |*had, *now| {
                if (!same(had, now)) break;
            } else return false;
        }
        try self.pads.ensureTotalCapacity(self.allocator, pads.len);
        self.pads.clearRetainingCapacity();
        self.pads.appendSliceAssumeCapacity(pads);
        return true;
    }

    fn has(self: *SuppliedGamepads, device: u64) bool {
        std.Io.Threaded.mutexLockUncancelable(&self.mutex);
        defer std.Io.Threaded.mutexUnlock(&self.mutex);
        for (self.pads.items) |*pad| if (pad.device == device) return true;
        return false;
    }

    /// `effect`, or stillness, for the embedder's `device`.
    pub fn tell(self: *SuppliedGamepads, device: u64, effect: ?*const platform.GamepadEffect) bool {
        const listener = self.listener orelse return false;
        if (!self.has(device)) return false;
        listener.call(listener.context, device, effect);
        return true;
    }

    /// Whether two states say the same: what is behind their counts is nobody's.
    fn same(a: *const platform.GamepadState, b: *const platform.GamepadState) bool {
        if (a.device != b.device or a.mapping != b.mapping or !std.meta.eql(a.effects, b.effects)) return false;
        if (a.id_length != b.id_length or a.axis_count != b.axis_count or a.button_count != b.button_count) return false;
        if (a.touch_count != b.touch_count or a.touch_surface_count != b.touch_surface_count) return false;
        if (!std.mem.eql(u8, a.id[0..a.id_length], b.id[0..b.id_length])) return false;
        if (!std.mem.eql(f64, a.axes[0..a.axis_count], b.axes[0..b.axis_count])) return false;
        for (a.buttons[0..a.button_count], b.buttons[0..b.button_count]) |x, y| if (!std.meta.eql(x, y)) return false;
        for (a.touches[0..a.touch_count], b.touches[0..b.touch_count]) |x, y| if (!std.meta.eql(x, y)) return false;
        for (a.touch_surfaces[0..a.touch_surface_count], b.touch_surfaces[0..b.touch_surface_count]) |x, y| if (!std.meta.eql(x, y)) return false;
        return true;
    }
};
