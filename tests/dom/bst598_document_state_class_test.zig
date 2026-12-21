//! Document's state, with its kept media values (`kept_media`, GitHub #598
//! round 2: about 96 bytes), is pinned to the arena class it is held in: a
//! field added later that moves it to the next class - every Document then
//! holds the class's whole step more - fails here by name, beside
//! nav2b7_document_state_size_test.zig's rule that the block stays within 16
//! bytes of an exact class.
const std = @import("std");
const runtime = @import("runtime");
const document_state = @import("dom").document_state;

/// The arena class Document's state is held in (runtime.ArenaAllocator.
/// heldBytes), with `kept_media` in place, on the Debug build the tests run.
const pinned_class_bytes: usize = 1712;

test "bst598: Document's state, with its kept media values, stays in its pinned arena class" {
    const State = document_state.InternalState;
    const held = runtime.ArenaAllocator.heldBytes(@sizeOf(State), @alignOf(State));
    if (held != pinned_class_bytes) {
        std.debug.print("Document's InternalState: {d} bytes, held in the {d}-byte class; pinned {d}\n", .{ @sizeOf(State), held, pinned_class_bytes });
        return error.ClassPinMoved;
    }
    try std.testing.expect(@hasField(State, "kept_media"));
}
