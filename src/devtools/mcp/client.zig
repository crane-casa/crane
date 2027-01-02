//! The MCP server's CDP client (design tmp/plans/mcp1-design.md 2.1): CDP
//! commands sent over an in-process session link (`Server.openLocal`) to
//! Crane's own devtools server, answered by the same handlers every client
//! reaches (../client.zig).

const client = @import("../client.zig");
const LocalLink = @import("../server.zig").LocalLink;

pub const Client = client.ClientOf(LocalLink);
pub const Response = client.Response;
pub const TextResponse = client.TextResponse;
pub const EventSink = client.EventSink;
pub const Fate = client.Fate;
pub const Deadline = client.Deadline;
pub const jsonText = client.jsonText;
