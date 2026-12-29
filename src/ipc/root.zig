//! What the processes of one Crane say to each other (GitHub #691): the browser's,
//! and one for each page.
//!
//! - `wire`: a Zig type as bytes and back, checked;
//! - `Channel`: the stream between two processes, its services, its calls;
//! - `asking`: a service whose questions are answered later, however long the two are.
//!
//! The process itself is started and ended through the platform (platform protocol 6.13);
//! what the browser keeps of one is browser.PageProcess. Engine-neutral, and below
//! everything that has something to say: it imports the platform and nothing else.

const platform = @import("platform");

/// Whether a page can have a process of its own in this build. It cannot on iOS, nor where Crane is built to have
/// every page in its one process, inside another program as a rule (`-Dplatform-without=page_processes`; GitHub
/// #2149): nobody is at the other end of a channel then, and none is ever made.
pub const built_in = platform.capabilities.page_processes != .unsupported;

/// `T`, which leads to another process. In a build that has none (`built_in`) it is the type without a value: an
/// optional of it can only be null, and the compiler leaves out what stands behind `if (it) |x|`, behind
/// `it orelse return`, and a union's prong for it. So nothing of what only processes need is reached in such a
/// build, and none of it is in the program. (`it.?` is not left out: ask with `if`.)
pub fn Only(comptime T: type) type {
    return if (built_in) T else noreturn;
}

pub const wire = @import("wire.zig");
pub const asking = @import("asking.zig");
const channel = @import("channel.zig");
pub const Channel = channel.Channel;
pub const Service = channel.Service;
pub const Side = channel.Side;
pub const Listener = channel.Listener;
pub const Message = channel.Message;
pub const CallId = channel.CallId;
pub const End = channel.End;
pub const max_frame = channel.max_frame;
pub const most_said = channel.most_said;

const testing = @import("std").testing;

/// What a holder of a channel looks like. Without `built_in` the call is not even looked at.
fn saysTo(far: ?Only(*Channel)) bool {
    if (far) |other| return other.tell(.process, u32, 1);
    return false;
}

test "who leads to another process can only be null in a build that has none" {
    try testing.expect(!saysTo(null));
    if (built_in) try testing.expect(Only(*Channel) == *Channel) else try testing.expectEqual(0, @sizeOf(?Only(*Channel)));
}

test {
    _ = wire;
    _ = asking;
    _ = channel;
}
