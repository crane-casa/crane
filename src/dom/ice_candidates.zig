//! The `candidate-attribute` of ICE, which an RTCIceCandidate is made of (WebRTC 4.8.1.1, "create an RTCIceCandidate", step 4): the
//! grammar of RFC 5245 15.1 with the one that RFC 6544 4.5 has for TCP (specs/rfc/).
//!
//!   candidate-attribute = "candidate" ":" foundation SP component-id SP transport SP priority SP
//!                         connection-address SP port SP cand-type [SP rel-addr] [SP rel-port]
//!                         *(SP extension-att-name SP extension-att-value)
//!
//! A string in quotes is of any case, as ABNF has it (RFC 5234 2.3). What is read here beside the grammar is what Chrome 159 and
//! Firefox 162 both read: the "a=" of a line of SDP before it, white space and an extension's name with no value after it. Where one of
//! the two alone takes a string, the grammar decides: a TCP candidate says its `tcptype` (Chrome: "passive" where there is none), a
//! foundation has 32 characters at most, and one space stands between two fields.

const std = @import("std");
const enums = @import("enums");

/// What a well-formed candidate says, in `text`: BORROWED.
pub const Fields = struct {
    foundation: []const u8,
    component: enums.RTCIceComponent,
    priority: u32,
    address: []const u8,
    protocol: enums.RTCIceProtocol,
    port: u16,
    type: enums.RTCIceCandidateType,
    tcp_type: ?enums.RTCIceTcpCandidateType = null,
    related_address: ?[]const u8 = null,
    related_port: ?u16 = null,
};

/// The fields of `text`; null where parsing fails (step 4.2) and where a field "represents an invalid value for the corresponding
/// attribute" (step 4.3), as a component beside "rtp" and "rtcp" does.
pub fn parse(text: []const u8) ?Fields {
    var rest = std.mem.trimEnd(u8, text, " \r\n");
    if (std.mem.startsWith(u8, rest, "a=")) rest = rest[2..];
    const name = "candidate:";
    if (!std.ascii.startsWithIgnoreCase(rest, name)) return null;
    var words = std.mem.splitScalar(u8, rest[name.len..], ' ');

    const foundation = words.next() orelse return null;
    if (foundation.len < 1 or foundation.len > 32) return null;
    for (foundation) |c| if (!std.ascii.isAlphanumeric(c) and c != '+' and c != '/') return null;
    const component: enums.RTCIceComponent = switch (number(u16, words.next(), 5) orelse return null) {
        1 => ._rtp_,
        2 => ._rtcp_,
        else => return null,
    };
    const protocol = named(enums.RTCIceProtocol, words.next()) orelse return null;
    const priority = number(u32, words.next(), 10) orelse return null;
    const address = place(words.next()) orelse return null;
    const port = number(u16, words.next(), 5) orelse return null;
    if (!is(words.next(), "typ")) return null;
    var fields: Fields = .{
        .foundation = foundation,
        .component = component,
        .priority = priority,
        .address = address,
        .protocol = protocol,
        .port = port,
        .type = named(enums.RTCIceCandidateType, words.next()) orelse return null,
    };

    var ahead = words;
    if (is(ahead.next(), "raddr")) {
        fields.related_address = place(ahead.next()) orelse return null;
        words = ahead;
    }
    ahead = words;
    if (is(ahead.next(), "rport")) {
        fields.related_port = number(u16, ahead.next(), 5) orelse return null;
        words = ahead;
    }
    // The extensions: "An implementation MUST ignore any name/value pairs it doesn't understand." That of TCP is understood where the
    // candidate is TCP's; elsewhere tcpType is null, whatever it says.
    while (words.next()) |extension| {
        const value = words.next() orelse break;
        if (protocol != ._tcp_ or !is(extension, "tcptype")) continue;
        fields.tcp_type = named(enums.RTCIceTcpCandidateType, value) orelse return null;
        break;
    }
    if (protocol == ._tcp_ and fields.tcp_type == null) return null;
    return fields;
}

fn is(word: ?[]const u8, name: []const u8) bool {
    return std.ascii.eqlIgnoreCase(word orelse return false, name);
}

/// The value of `Enum` that `word` names.
fn named(comptime Enum: type, word: ?[]const u8) ?Enum {
    for (Enum.idl_values, 0..) |name, i| if (is(word, name)) return @fromBackingInt(@intCast(i));
    return null;
}

/// `1*<most>DIGIT` within what `Int` has.
fn number(comptime Int: type, word: ?[]const u8, most: usize) ?Int {
    const digits = word orelse return null;
    if (digits.len < 1 or digits.len > most) return null;
    for (digits) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(Int, digits, 10) catch null;
}

/// A connection-address, which RFC 4566 9 lets be any `non-ws-string`: an IP address, a host's name.
fn place(word: ?[]const u8) ?[]const u8 {
    const address = word orelse return null;
    if (address.len == 0) return null;
    for (address) |c| if (c <= ' ' or c == 0x7F) return null;
    return address;
}
