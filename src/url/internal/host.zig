//! Host Types
//!
//! WHATWG URL Standard: https://url.spec.whatwg.org/#host-representation
//! Spec Reference: Lines 280-302
//!
//! A host is one of:
//! - Domain (non-empty ASCII string identifying a realm)
//! - IPv4 address (32-bit unsigned integer)
//! - IPv6 address (128-bit integer, 8 pieces of 16-bit integers)
//! - Opaque host (non-empty ASCII string for further processing)
//! - Empty host (empty string)
//!
//! ## Usage
//!
//! ```zig
//! const host = @import("host");
//!
//! // Create domain
//! const domain = try host.Host.domain(allocator, "example.com");
//! defer domain.deinit(allocator);
//!
//! // Create IPv4
//! const ipv4 = host.Host{ .ipv4 = 0x7F000001 }; // 127.0.0.1
//!
//! // Create IPv6
//! const ipv6 = host.Host{ .ipv6 = [_]u16{0} ** 8 }; // ::
//! ```

const std = @import("std");

/// The longest text of an address: "[" and "]" around eight pieces of four hexadecimal digits with a ":" between two.
pub const longest_address = 41;

/// Host type (spec lines 280-302)
pub const Host = union(enum) {
    domain: []const u8,
    ipv4: u32,
    ipv6: [8]u16,
    opaque_host: []const u8,
    empty,

    pub fn deinit(self: Host, allocator: std.mem.Allocator) void {
        switch (self) {
            .domain => |d| allocator.free(d),
            .opaque_host => |o| allocator.free(o),
            .ipv4, .ipv6, .empty => {},
        }
    }

    pub fn clone(self: Host, allocator: std.mem.Allocator) !Host {
        return switch (self) {
            .domain => |d| Host{ .domain = try allocator.dupe(u8, d) },
            .opaque_host => |o| Host{ .opaque_host = try allocator.dupe(u8, o) },
            .ipv4 => |ip| Host{ .ipv4 = ip },
            .ipv6 => |ip| Host{ .ipv6 = ip },
            .empty => Host.empty,
        };
    }

    pub fn createDomain(allocator: std.mem.Allocator, name: []const u8) !Host {
        const owned = try allocator.dupe(u8, name);
        return Host{ .domain = owned };
    }

    pub fn createOpaqueHost(allocator: std.mem.Allocator, name: []const u8) !Host {
        const owned = try allocator.dupe(u8, name);
        return Host{ .opaque_host = owned };
    }

    /// The host serializer (3.5 "Host serializing"): an address's text is written to `buffer`, any other host is its own.
    pub fn text(self: Host, buffer: *[longest_address]u8) []const u8 {
        return switch (self) {
            // 1. "If host is an IPv4 address, return the result of running the IPv4 serializer on host."
            .ipv4 => |address| ipv4Text(buffer, address),
            // 2. "Otherwise, if host is an IPv6 address, return U+005B ([), followed by the result of running the IPv6 serializer on
            // host, followed by U+005D (])."
            .ipv6 => |address| ipv6Text(buffer, address),
            // 3. "Otherwise, host is a domain, opaque host, or empty host, return host."
            .domain, .opaque_host => |name| name,
            .empty => "",
        };
    }

    /// The IPv4 serializer: the address's four bytes in decimal, the highest first, with a "." between two.
    fn ipv4Text(buffer: *[longest_address]u8, address: u32) []const u8 {
        var at: usize = buffer.len;
        for (0..4) |i| {
            if (i != 0) {
                at -= 1;
                buffer[at] = '.';
            }
            var byte: u8 = @truncate(address >> @intCast(8 * i));
            while (true) {
                at -= 1;
                buffer[at] = '0' + byte % 10;
                byte /= 10;
                if (byte == 0) break;
            }
        }
        return buffer[at..];
    }

    /// The IPv6 serializer, between its brackets.
    fn ipv6Text(buffer: *[longest_address]u8, address: [8]u16) []const u8 {
        // 2. "Let compress be the result of finding the IPv6 address compressed piece index given address": the first of the longest
        // runs of two pieces or more that are 0.
        var compress: usize = address.len;
        var longest: usize = 1;
        var i: usize = 0;
        while (i < address.len) {
            var end = i;
            while (end < address.len and address[end] == 0) end += 1;
            if (end - i > longest) {
                longest = end - i;
                compress = i;
            }
            i = @max(end, i + 1);
        }
        buffer[0] = '[';
        var at: usize = 1;
        // 4. "For each pieceIndex of address's pieces's indices:"
        i = 0;
        while (i < address.len) {
            if (i == compress) {
                // 4.3. "Let separator be "::" if pieceIndex is 0; otherwise U+003A (:)." The rest of the run is passed.
                if (i == 0) {
                    buffer[at] = ':';
                    at += 1;
                }
                buffer[at] = ':';
                at += 1;
                i += longest;
                continue;
            }
            // 4.4. "Append address[pieceIndex], represented as the shortest possible lowercase hexadecimal number, to output."
            const piece = address[i];
            var digits: u5 = if (piece > 0xfff) 4 else if (piece > 0xff) 3 else if (piece > 0xf) 2 else 1;
            while (digits != 0) : (at += 1) {
                digits -= 1;
                buffer[at] = "0123456789abcdef"[@as(u4, @truncate(piece >> @intCast(4 * digits)))];
            }
            // 4.5. "If pieceIndex is not 7, then append U+003A (:) to output."
            i += 1;
            if (i != address.len) {
                buffer[at] = ':';
                at += 1;
            }
        }
        buffer[at] = ']';
        return buffer[0 .. at + 1];
    }

    pub fn isEmpty(self: Host) bool {
        return std.meta.activeTag(self) == .empty;
    }

    pub fn isDomain(self: Host) bool {
        return std.meta.activeTag(self) == .domain;
    }

    pub fn isIpAddress(self: Host) bool {
        const tag = std.meta.activeTag(self);
        return tag == .ipv4 or tag == .ipv6;
    }
};

/// Forbidden host code point (spec line 307)
pub fn isForbiddenHostCodePoint(cp: u21) bool {
    return switch (cp) {
        0x0000, 0x0009, 0x000A, 0x000D, 0x0020, '#', '/', ':', '<', '>', '?', '@', '[', '\\', ']', '^', '|' => true,
        else => false,
    };
}

/// Forbidden domain code point (spec line 310)
/// Includes forbidden host code points plus C0 controls, DELETE, and percent
pub fn isForbiddenDomainCodePoint(byte: u8) bool {
    // C0 controls (0x00-0x1F), DELETE (0x7F), percent (%), and forbidden host code points
    if (byte <= 0x1F or byte == 0x7F or byte == '%') return true;
    return isForbiddenHostCodePoint(byte);
}
