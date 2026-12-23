//! Host Serializer
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#host-serializing
//! Spec Reference: Lines 656-662
//!
//! The host serializer converts a host to its string representation.
//!
//! ## Usage
//!
//! ```zig
//! const host_serializer = @import("host_serializer");
//!
//! // Domain
//! const h1 = Host{ .domain = "example.com" };
//! const s1 = try host_serializer.serializeHost(allocator, h1);
//! defer allocator.free(s1);
//! // Result: "example.com"
//!
//! // IPv4
//! const h2 = Host{ .ipv4 = 0xC0A80101 };
//! const s2 = try host_serializer.serializeHost(allocator, h2);
//! defer allocator.free(s2);
//! // Result: "192.168.1.1"
//!
//! // IPv6
//! const h3 = Host{ .ipv6 = .{ 0, 0, 0, 0, 0, 0, 0, 1 } };
//! const s3 = try host_serializer.serializeHost(allocator, h3);
//! defer allocator.free(s3);
//! // Result: "[::1]"
//! ```

const std = @import("std");
const host = @import("host");

/// Serialize host to string (spec lines 656-662)
///
/// Dispatches to the appropriate serializer based on host type.
pub fn serializeHost(allocator: std.mem.Allocator, h: host.Host) ![]u8 {
    var address: [host.longest_address]u8 = undefined;
    return allocator.dupe(u8, h.text(&address));
}
