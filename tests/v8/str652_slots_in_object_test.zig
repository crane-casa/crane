//! A stream object's internal slots are part of the object (lane str652,
//! GitHub #652): one allocation for a stream, a controller, a reader or a
//! writer, not one for the object's State and one more for its record. Blink's
//! are members of the object (core/streams/readable_stream.h and the classes
//! beside it), and so are WebKit's and Gecko's.

const std = @import("std");
const interfaces = @import("interfaces");

test "a stream object's slots are kept in its own State" {
    const types = .{
        interfaces.ReadableStream,                  interfaces.ReadableStreamDefaultReader,      interfaces.ReadableStreamBYOBReader,
        interfaces.ReadableStreamDefaultController, interfaces.ReadableByteStreamController,     interfaces.ReadableStreamBYOBRequest,
        interfaces.WritableStream,                  interfaces.WritableStreamDefaultWriter,      interfaces.WritableStreamDefaultController,
        interfaces.TransformStream,                 interfaces.TransformStreamDefaultController,
    };
    var apart: usize = 0;
    inline for (types) |T| {
        if (T.State.internal_kind == .embedded) continue;
        apart += 1;
        std.debug.print("{s}: its slots are an allocation of their own\n", .{T.Meta.name});
    }
    try std.testing.expectEqual(@as(usize, 0), apart);
}
