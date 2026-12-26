//! What an SVG animation keeps of the times that it began at (dom.smil.TimedElement; GitHub #1195): the last hundred, whether they came from
//! itself, from another animation or from events. A page that is open for a day has an animation that begins itself again a million times, and one
//! that begins with every move of the pointer.
const std = @import("std");
const testing = std.testing;
const smil = @import("dom").smil;
const Time = smil.Time;
const TimedElement = smil.TimedElement;
const TimeContainer = smil.TimeContainer;

/// Animations on one timeline.
const Drawing = struct {
    container: TimeContainer,
    elements: [2]TimedElement,

    /// Each of `begins` is an element's begin attribute, whose bases are all the element at `base`.
    fn init(self: *Drawing, begins: [2][]const u8, base: usize) !void {
        self.container = .init(testing.allocator);
        for (&self.elements, begins) |*element, begin| {
            element.* = .init(testing.allocator);
            var list = try element.setBeginOrEnd(.begin, begin);
            list.deinit(testing.allocator);
            element.setDur("10ms");
        }
        for (&self.elements) |*element| {
            for (0..element.sync_conditions.items.len) |index| try element.connectSyncBase(index, &self.elements[base]);
            try self.container.schedule(element, .zero);
            _ = element.addedToTimeContainer();
        }
        self.container.start(.zero);
    }

    fn deinit(self: *Drawing) void {
        for (&self.elements) |*element| {
            element.detach();
            element.deinit();
        }
        self.container.detachAll();
        self.container.deinit();
    }

    /// The timeline runs to `ms`; how often the element at `index` began.
    fn run(self: *Drawing, ms: f64, index: usize) !usize {
        self.container.update(self.container.elapsed(.fromMilliseconds(ms)), .normal);
        const dispatches = try self.container.takeDispatches();
        defer testing.allocator.free(dispatches);
        var began: usize = 0;
        for (dispatches) |dispatch| began += @intFromBool(dispatch.element == &self.elements[index] and dispatch.events.begin);
        return began;
    }
};

test "parse2_smil_lists: an animation that begins itself again and again keeps its last hundred times, and so does one that it begins" {
    var drawing: Drawing = undefined;
    try drawing.init(.{ "0s; a.end", "a.begin" }, 0);
    defer drawing.deinit();
    // (At 0, and every ten milliseconds from there.)
    try testing.expectEqual(1001, try drawing.run(10_000, 0));
    for (&drawing.elements) |*element| try testing.expect(element.begin_times.items.items.len <= 102);
    // It goes on.
    try testing.expectEqual(10, try drawing.run(10_100, 1));
}

test "parse2_smil_lists: an animation that a thousand events begin keeps the last hundred" {
    var drawing: Drawing = undefined;
    try drawing.init(.{ "click", "indefinite" }, 0);
    defer drawing.deinit();
    const animation = &drawing.elements[0];
    var began: usize = 0;
    for (1..1001) |n| {
        const at: f64 = @floatFromInt(20 * n);
        try animation.addInstanceTimeAndUpdate(.begin, .fromMilliseconds(at), .event);
        began += try drawing.run(at, 0);
    }
    try testing.expectEqual(1000, began);
    try testing.expect(animation.begin_times.items.items.len <= 102);
    // Those that it keeps are the last ones: a seek back finds them.
    drawing.container.setElapsed(.fromMilliseconds(20_000), .fromMilliseconds(19_900));
    try testing.expectEqual(.active, animation.active_state);
}
