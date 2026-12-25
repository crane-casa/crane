//! A violation in words, for the console of the page whose policy it is (GitHub #1344): what the policy kept out, by which directive, and
//! what would let it in.
//!
//! The words are Chrome's, which people and agents know and search for: Chromium 160.0.8195.19's third_party/blink/renderer/core/frame/csp/
//! csp_directive_list.cc and content_security_policy.cc, and services/network/public/cpp/content_security_policy/
//! content_security_policy.cc (BSD-3-Clause; THIRD_PARTY_NOTICES.md). Each was asked of Chrome too: wpt-results/lanes/cmds1/evidence/
//! policies/csp-chrome160.txt. Where Crane says more, Chrome leaves out what the page's author needs: the hash of an event handler, which
//! 'unsafe-hashes' takes ("sha256-..."); 'strict-dynamic' as what 'unsafe-inline' is ignored for; 'wasm-unsafe-eval'; the sink that a
//! string was for; and the whole address of a frame, whose origin alone it names to a page that may not learn where a redirect went - a
//! client of DevTools is told every address of every request.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Writer = std.Io.Writer;
const types = @import("types.zig");
const fallback = @import("fallback.zig");
const violation_events = @import("violation_events.zig");
const Violation = violation_events.Violation;

/// `violation` in words. OWNED by `allocator`.
pub fn of(allocator: Allocator, violation: *const Violation) error{OutOfMemory}![]u8 {
    var out: Writer.Allocating = .init(allocator);
    defer out.deinit();
    write(&out.writer, violation) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

const enforced = " The action has been blocked.";
const enforced_request = " The request has been blocked.";
const reported = " The policy is report-only, so the violation has been logged but no further action has been taken.";

fn write(w: *Writer, violation: *const Violation) Writer.Error!void {
    // The directive that was asked: the effective one, or the one that is there in its place (6.8.3).
    const directive = fallback.getEffectiveDirective(violation.policy, violation.effective_directive);
    const name = if (directive) |d| d.name else violation.effective_directive;
    const follows = " violates the following Content Security Policy directive";
    var end: []const u8 = enforced;
    switch (violation.resource) {
        .@"inline" => {
            const inline_type = violation.inline_type orelse .script;
            const sources = if (directive) |d| &d.value else return;
            try w.writeAll(switch (inline_type) {
                .script => "Executing inline script",
                .script_attribute => "Executing inline event handler",
                .style, .style_attribute => "Applying inline style",
                .navigation => "Running the JavaScript URL",
            });
            try w.print(follows ++ " '{f}'.", .{Text{ .directive = directive, .name = name }});
            const is_script = inline_type != .style and inline_type != .style_attribute;
            if (sources.contains(.keyword_unsafe_inline) and (sources.contains(.nonce) or sources.contains(.hash))) {
                try w.writeAll(" Note that 'unsafe-inline' is ignored if either a hash or nonce value is present in the source list.");
            } else if (sources.contains(.keyword_unsafe_inline) and is_script and sources.contains(.keyword_strict_dynamic)) {
                try w.writeAll(" Note that 'unsafe-inline' is ignored if 'strict-dynamic' is present in the source list.");
            } else {
                try w.writeAll(" Either the 'unsafe-inline' keyword, a hash ('sha256-");
                if (inline_type == .navigation) try w.writeAll("...") else {
                    var digest: [std.crypto.hash.sha2.Sha256.digest_length]u8 = undefined;
                    std.crypto.hash.sha2.Sha256.hash(violation.source, &digest, .{});
                    try std.base64.standard.Encoder.encodeWriter(w, &digest);
                }
                try w.writeAll("'), or a nonce ('nonce-...') is required to enable inline execution.");
                if (inline_type != .script and inline_type != .style and !sources.contains(.keyword_unsafe_hashes))
                    try w.writeAll(" Note that hashes do not apply to event handlers, style attributes and javascript: navigations unless the 'unsafe-hashes' keyword is present.");
                if (std.mem.eql(u8, name, "default-src"))
                    try w.print(" Note also that '{s}-src' was not explicitly set, so 'default-src' is used as a fallback.", .{if (is_script) "script" else "style"});
            }
        },
        .url => |url| {
            const beginning = beginningOf(violation.effective_directive);
            try w.writeAll(beginning.what);
            if (url.len > 0) try w.print("{s} '{f}'", .{ beginning.to, Address{ .url = url } });
            try w.print(follows ++ ": \"{f}\".", .{Text{ .directive = directive, .name = name }});
            if (directive) |d| {
                if (std.mem.startsWith(u8, violation.effective_directive, "script-src") and d.value.contains(.keyword_strict_dynamic))
                    try w.writeAll(" Note that 'strict-dynamic' is present, so host-based allowlisting is disabled.");
            }
            try writeFallback(w, violation.effective_directive, name);
            if (directive) |d| for (d.value.expressions.items) |expression| if (std.mem.eql(u8, expression.raw_value, "*")) {
                try w.print(" Note that '*' matches only URLs with network schemes ('http', 'https', 'ws', 'wss'), or URLs whose scheme matches `self`'s scheme. The scheme '{s}:' must be added explicitly.", .{url[0 .. std.mem.indexOfScalar(u8, url, ':') orelse 0]});
                break;
            };
            if (beginning.is_navigation) end = enforced_request;
        },
        .eval, .wasm_eval => {
            try w.writeAll(if (violation.resource == .eval)
                "Evaluating a string as JavaScript" ++ follows ++ " because 'unsafe-eval' is not an allowed source of script: "
            else
                "Compiling or instantiating a WebAssembly module" ++ follows ++ " because neither 'wasm-unsafe-eval' nor 'unsafe-eval' is an allowed source of script: ");
            try w.print("\"{f}\".", .{Text{ .directive = directive, .name = name }});
            try writeFallback(w, violation.effective_directive, name);
        },
        .trusted_types_policy => {
            try w.print("Creating a TrustedTypePolicy named '{s}'" ++ follows, .{violation.sample});
            // The directive takes the name: what it does not take is a second policy of that name.
            if (directive) |d| for (d.value.expressions.items) |expression| {
                if (expression.type != .wildcard and !std.mem.eql(u8, expression.raw_value, violation.sample)) continue;
                try w.writeAll(" because a TrustedTypePolicy with that name already exists and the directive does not contain 'allow-duplicates'");
                break;
            };
            try w.print(": \"{f}\".", .{Text{ .directive = directive, .name = name }});
        },
        .trusted_types_sink => {
            try w.print("This document requires '{s}' assignment.", .{if (violation.expected_type.len > 0) violation.expected_type else "a trusted type"});
            // The violation's sample begins with the sink that the string was for (Trusted Types 4.2.4).
            if (std.mem.indexOfScalar(u8, violation.sample, '|')) |sink| try w.print(" The string was for '{s}'.", .{violation.sample[0..sink]});
        },
    }
    try w.writeAll(if (violation.policy.disposition == .report) reported else end);
}

/// " Note that 'connect-src' was not explicitly set, ...", for a directive that another one stands in for.
fn writeFallback(w: *Writer, effective: []const u8, name: []const u8) Writer.Error!void {
    if (std.mem.eql(u8, effective, name)) return;
    try w.print(" Note that '{s}' was not explicitly set, so '{s}' is used as a fallback.", .{ effective, name });
}

/// What a violation of a directive by an address begins with: what was done, and the word before the address.
const Beginning = struct { directive: []const u8, what: []const u8, to: []const u8 = "", is_navigation: bool = false };
const beginnings = [_]Beginning{
    .{ .directive = "base-uri", .what = "Setting the document's base URI", .to = " to" },
    .{ .directive = "connect-src", .what = "Connecting", .to = " to" },
    .{ .directive = "font-src", .what = "Loading the font" },
    .{ .directive = "form-action", .what = "Sending form data", .to = " to", .is_navigation = true },
    .{ .directive = "frame-ancestors", .what = "Framing", .is_navigation = true },
    .{ .directive = "frame-src", .what = "Framing", .is_navigation = true },
    .{ .directive = "img-src", .what = "Loading the image" },
    .{ .directive = "manifest-src", .what = "Loading a manifest", .to = " from" },
    .{ .directive = "media-src", .what = "Loading media", .to = " from" },
    .{ .directive = "object-src", .what = "Loading plugin data", .to = " from" },
    .{ .directive = "script-src", .what = "Loading the script" },
    .{ .directive = "script-src-elem", .what = "Loading the script" },
    .{ .directive = "style-src", .what = "Loading the stylesheet" },
    .{ .directive = "style-src-elem", .what = "Loading the stylesheet" },
    .{ .directive = "worker-src", .what = "Creating a worker", .to = " from" },
};

/// `directive`'s, or a resource hint's, whose destination is nobody's yet.
fn beginningOf(directive: []const u8) Beginning {
    for (beginnings) |beginning| if (std.mem.eql(u8, beginning.directive, directive)) return beginning;
    return .{ .directive = directive, .what = "Fetching content", .to = " from" };
}

/// A directive as its policy has it: "script-src 'self' https:".
const Text = struct {
    directive: ?*const types.Directive,
    name: []const u8,

    pub fn format(self: Text, w: *Writer) Writer.Error!void {
        try w.writeAll(self.name);
        const directive = self.directive orelse return;
        for (directive.value.expressions.items) |expression| try w.print(" {s}", .{expression.raw_value});
    }
};

/// A serialized URL as people are told it: with no fragment and no password (5.4 "strip URL for use in reports"), but a data: URL's own
/// text; and the middle of a long one left out (KURL::ElidedString).
const Address = struct {
    url: []const u8,

    pub fn format(self: Address, w: *Writer) Writer.Error!void {
        const url = self.url;
        const whole = url[0 .. std.mem.indexOfScalar(u8, url, '#') orelse url.len];
        var start: usize = 0;
        var rest: usize = 0;
        if (std.mem.indexOf(u8, whole, "://")) |colon| {
            const host = colon + 3;
            const host_end = std.mem.indexOfAnyPos(u8, whole, host, "/?") orelse whole.len;
            if (std.mem.lastIndexOfScalar(u8, whole[host..host_end], '@')) |name_end| {
                start = host;
                rest = host + name_end + 1;
            }
        }
        try w.writeAll(whole[0..start]);
        const shown = whole[rest..];
        if (shown.len <= 1024) return w.writeAll(shown);
        try w.print("{s}...{s}", .{ shown[0..511], shown[shown.len - 510 ..] });
    }
};

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;
const parsing = @import("parsing.zig");

fn expect(expected: []const u8, policy_text: []const u8, disposition: types.PolicyDisposition, given: Violation) !void {
    var policy = try parsing.parseSerializedCSP(testing.allocator, policy_text, .header, disposition);
    defer policy.deinit();
    var violation = given;
    violation.policy = &policy;
    const text = try of(testing.allocator, &violation);
    defer testing.allocator.free(text);
    try testing.expectEqualStrings(expected, text);
}

test "inline content: the directive, the hash that would let it in, and why 'unsafe-inline' does not" {
    // The hash is the one that Chrome 160 says for the same text.
    const one: Violation = .{ .policy = undefined, .effective_directive = "script-src-elem", .resource = .@"inline", .inline_type = .script, .source = "window.i = 1" };
    try expect("Executing inline script violates the following Content Security Policy directive 'script-src 'self''. Either the 'unsafe-inline' keyword, a hash ('sha256-rvqgfGhFVWWVbJ5WL/AZL0mRVFB3sFRKNli1Ishb1XY='), or a nonce ('nonce-...') is required to enable inline execution. The action has been blocked.", "script-src 'self'", .enforce, one);
    try expect("Executing inline script violates the following Content Security Policy directive 'default-src 'self''. Either the 'unsafe-inline' keyword, a hash ('sha256-rvqgfGhFVWWVbJ5WL/AZL0mRVFB3sFRKNli1Ishb1XY='), or a nonce ('nonce-...') is required to enable inline execution. Note also that 'script-src' was not explicitly set, so 'default-src' is used as a fallback. The policy is report-only, so the violation has been logged but no further action has been taken.", "default-src 'self'", .report, one);
    try expect("Executing inline script violates the following Content Security Policy directive 'script-src-elem 'nonce-a' 'unsafe-inline''. Note that 'unsafe-inline' is ignored if either a hash or nonce value is present in the source list. The action has been blocked.", "script-src-elem 'nonce-a' 'unsafe-inline'", .enforce, one);
    try expect("Executing inline script violates the following Content Security Policy directive 'script-src 'strict-dynamic' 'unsafe-inline''. Note that 'unsafe-inline' is ignored if 'strict-dynamic' is present in the source list. The action has been blocked.", "script-src 'strict-dynamic' 'unsafe-inline'", .enforce, one);
    const unless = " Note that hashes do not apply to event handlers, style attributes and javascript: navigations unless the 'unsafe-hashes' keyword is present.";
    try expect("Applying inline style violates the following Content Security Policy directive 'style-src 'self''. Either the 'unsafe-inline' keyword, a hash ('sha256-NerDAUWfwD31YdZHveMrq0GLjsNFMwxLpZl0dPUeCcw='), or a nonce ('nonce-...') is required to enable inline execution." ++ unless ++ " The action has been blocked.", "style-src 'self'", .enforce, .{ .policy = undefined, .effective_directive = "style-src-attr", .resource = .@"inline", .inline_type = .style_attribute, .source = "color: red" });
    try expect("Executing inline event handler violates the following Content Security Policy directive 'script-src 'unsafe-hashes' 'self''. Either the 'unsafe-inline' keyword, a hash ('sha256-rvqgfGhFVWWVbJ5WL/AZL0mRVFB3sFRKNli1Ishb1XY='), or a nonce ('nonce-...') is required to enable inline execution. The action has been blocked.", "script-src 'unsafe-hashes' 'self'", .enforce, .{ .policy = undefined, .effective_directive = "script-src-attr", .resource = .@"inline", .inline_type = .script_attribute, .source = "window.i = 1" });
    try expect("Running the JavaScript URL violates the following Content Security Policy directive 'script-src 'self''. Either the 'unsafe-inline' keyword, a hash ('sha256-...'), or a nonce ('nonce-...') is required to enable inline execution." ++ unless ++ " The action has been blocked.", "script-src 'self'", .enforce, .{ .policy = undefined, .effective_directive = "script-src-elem", .resource = .@"inline", .inline_type = .navigation, .source = "javascript:1" });
}

test "an address: what it was for, the directive that stands in, and its text without a fragment or a password" {
    const directive = " violates the following Content Security Policy directive: ";
    try expect("Loading the script 'https://b.test/x.js?a=1'" ++ directive ++ "\"script-src 'self'\". Note that 'script-src-elem' was not explicitly set, so 'script-src' is used as a fallback. The action has been blocked.", "script-src 'self'", .enforce, .{ .policy = undefined, .effective_directive = "script-src-elem", .resource = .{ .url = "https://name:word@b.test/x.js?a=1#here" } });
    try expect("Connecting to 'wss://b.test/s'" ++ directive ++ "\"connect-src 'none'\". The action has been blocked.", "connect-src 'none'", .enforce, .{ .policy = undefined, .effective_directive = "connect-src", .resource = .{ .url = "wss://b.test/s" } });
    try expect("Loading the image 'data:image/png;base64,AAAA'" ++ directive ++ "\"default-src *\". Note that 'img-src' was not explicitly set, so 'default-src' is used as a fallback. Note that '*' matches only URLs with network schemes ('http', 'https', 'ws', 'wss'), or URLs whose scheme matches `self`'s scheme. The scheme 'data:' must be added explicitly. The action has been blocked.", "default-src *", .enforce, .{ .policy = undefined, .effective_directive = "img-src", .resource = .{ .url = "data:image/png;base64,AAAA" } });
    try expect("Framing 'https://b.test/'" ++ directive ++ "\"child-src 'none'\". Note that 'frame-src' was not explicitly set, so 'child-src' is used as a fallback. The request has been blocked.", "child-src 'none'", .enforce, .{ .policy = undefined, .effective_directive = "frame-src", .resource = .{ .url = "https://b.test/" } });
    try expect("Loading plugin data" ++ directive ++ "\"object-src 'none'\". The action has been blocked.", "object-src 'none'", .enforce, .{ .policy = undefined, .effective_directive = "object-src", .resource = .{ .url = "" } });
    try expect("Fetching content from 'https://b.test/'" ++ directive ++ "\"default-src 'none'\". The action has been blocked.", "default-src 'none'", .enforce, .{ .policy = undefined, .effective_directive = "default-src", .resource = .{ .url = "https://b.test/" } });
    const long = "https://b.test/" ++ &@as([2000:0]u8, @splat('x'));
    try expect("Loading the font 'https://b.test/" ++ &@as([511 - 15:0]u8, @splat('x')) ++ "..." ++ &@as([510:0]u8, @splat('x')) ++ "'" ++ directive ++ "\"font-src 'none'\". The action has been blocked.", "font-src 'none'", .enforce, .{ .policy = undefined, .effective_directive = "font-src", .resource = .{ .url = long } });
}

test "strings as code, WebAssembly and trusted types" {
    const directive = " violates the following Content Security Policy directive";
    try expect("Evaluating a string as JavaScript" ++ directive ++ " because 'unsafe-eval' is not an allowed source of script: \"default-src 'self'\". Note that 'script-src' was not explicitly set, so 'default-src' is used as a fallback. The action has been blocked.", "default-src 'self'", .enforce, .{ .policy = undefined, .effective_directive = "script-src", .resource = .eval });
    try expect("Compiling or instantiating a WebAssembly module" ++ directive ++ " because neither 'wasm-unsafe-eval' nor 'unsafe-eval' is an allowed source of script: \"script-src 'self'\". The action has been blocked.", "script-src 'self'", .enforce, .{ .policy = undefined, .effective_directive = "script-src", .resource = .wasm_eval });
    const types_policy = "trusted-types mine; require-trusted-types-for 'script'";
    try expect("Creating a TrustedTypePolicy named 'yours'" ++ directive ++ ": \"trusted-types mine\". The action has been blocked.", types_policy, .enforce, .{ .policy = undefined, .effective_directive = "trusted-types", .resource = .trusted_types_policy, .sample = "yours" });
    try expect("Creating a TrustedTypePolicy named 'mine'" ++ directive ++ " because a TrustedTypePolicy with that name already exists and the directive does not contain 'allow-duplicates': \"trusted-types mine\". The action has been blocked.", types_policy, .enforce, .{ .policy = undefined, .effective_directive = "trusted-types", .resource = .trusted_types_policy, .sample = "mine" });
    try expect("This document requires 'TrustedHTML' assignment. The string was for 'Element innerHTML'. The action has been blocked.", types_policy, .enforce, .{ .policy = undefined, .effective_directive = "require-trusted-types-for", .resource = .trusted_types_sink, .sample = "Element innerHTML|<b>1</b>", .expected_type = "TrustedHTML" });
}
