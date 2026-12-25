//! The ids of a timeline's entries (Performance Timeline 5.7 "generate a performance entry id").
//!
//! Here and not beside the timeline, whose tests link no engine: a timeline's end lets go of the entries that the engine holds for it
//! (GitHub #1460).
const std = @import("std");
const runtime = @import("runtime");
const Timeline = @import("dom").performance_timeline.Timeline;

test "the last performance entry id starts between 100 and 10000 and only grows" {
    var owner: runtime.Instance = undefined;
    var timeline = Timeline.init(std.testing.allocator, &owner);
    defer timeline.deinit();
    try std.testing.expect(timeline.last_entry_id >= 100 and timeline.last_entry_id <= 10000);
    const first = timeline.generateId();
    const second = timeline.generateId();
    try std.testing.expect(second > first);
}
