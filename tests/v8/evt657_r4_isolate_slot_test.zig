//! Lane evt657 round 4 (GitHub #657, cut 5): an isolate's embedder data slots
//! are read in place, at the offset V8's own header names, compiled into the
//! adapter (v8_wrapper.cpp crane_v8_isolate_data_offset; [ruling evt657-21]
//! D). What the in-place read must be: the answer of Isolate::GetData, for
//! every slot; and the check an agent's start makes must tell a wrong offset
//! from the right one.

const std = @import("std");
const testing = std.testing;
const v8 = @import("v8");
const ffi = v8.ffi;
const fixture = @import("evt657_page.zig");

test "evt657 r4: an isolate's data slots read in place are what V8's GetData answers, and a wrong offset fails the start-up check" {
    var page = try fixture.Page.make();
    defer page.end();
    const isolate: *ffi.Isolate = @ptrCast(@alignCast(page.agent));
    inline for (0..ffi.isolate_slot_count) |slot| {
        try testing.expectEqual(ffi.v8_Isolate_GetData(isolate, slot), ffi.isolateSlot(isolate, slot));
    }
    // The storage's slot is set on every agent's isolate: the comparison
    // above is not of nothing with nothing.
    try testing.expect(ffi.isolateSlot(isolate, v8.isolate_templates.TEMPLATE_SLOT) != null);
    try testing.expect(ffi.isolateSlotsAgree(isolate, null));
    // One slot off, either way, is told.
    const right = ffi.isolateDataOffset();
    try testing.expect(!ffi.isolateSlotsAgree(isolate, right + @sizeOf(usize)));
    try testing.expect(!ffi.isolateSlotsAgree(isolate, right - @sizeOf(usize)));
}
