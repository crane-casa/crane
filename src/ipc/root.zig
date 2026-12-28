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

test {
    _ = wire;
    _ = asking;
    _ = channel;
}
