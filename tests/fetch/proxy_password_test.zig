//! A proxy's password (Fetch, HTTP-network-or-cache fetch steps 8.22 and 16.4) is that proxy's.

const std = @import("std");
const testing = std.testing;
const NetworkContext = @import("fetch").network.NetworkContext;
const by_hand = @import("asked_by_hand.zig");
const Asked = by_hand.Asked;

const allocator = testing.allocator;

test "a proxy hears its own password alone" {
    var rules = try NetworkContext.ProxyRules.parse(allocator, "http=first.test:1,second.test:2,direct://", "");
    defer rules.deinit();
    var context: NetworkContext = .init(allocator);
    defer context.deinit();
    try context.configure(.{ .proxy = .{ .rules = &rules } });

    var one: Asked = undefined;
    try one.begin(&context);
    defer one.end();
    try one.sends("Proxy-Authorization", null);
    try one.answer(by_hand.proxys_challenge, .auth);
    try one.give("a", "1");
    try one.sends("Proxy-Authorization", "Basic YTox");
    try one.nextProxy();
    try one.sends("Proxy-Authorization", null);
    // The next request has it at once.
    try one.answer(by_hand.proxys_challenge, .auth);
    try one.give("b", "2");
    try one.sends("Proxy-Authorization", "Basic Yjoy");
    try one.answer(.{ .status = 200 }, .done);
    var two: Asked = undefined;
    try two.begin(&context);
    defer two.end();
    try two.sends("Proxy-Authorization", "Basic Yjoy");
    // Where there is no proxy there is none.
    try two.nextProxy();
    try two.sends("Proxy-Authorization", null);
    try two.answer(.{ .status = 200 }, .done);
}

test "a proxy's password is remembered until that proxy refuses it" {
    var rules = try NetworkContext.ProxyRules.parse(allocator, "http=first.test:1,second.test:2", "");
    defer rules.deinit();
    var context: NetworkContext = .init(allocator);
    defer context.deinit();
    try context.configure(.{ .proxy = .{ .rules = &rules } });
    var one: Asked = undefined;
    try one.begin(&context);
    defer one.end();
    try one.answer(by_hand.proxys_challenge, .auth);
    try one.give("a", "1");
    var two: Asked = undefined;
    try two.begin(&context);
    defer two.end();
    try two.nextProxy();
    try two.answer(by_hand.proxys_challenge, .auth);
    try two.give("a", "1");
    try two.answer(.{ .status = 200 }, .done);
    // (The two passwords are the same by chance.)
    try one.answer(by_hand.proxys_challenge, .auth);
    try testing.expect(try one.job.resumeAuth(.default) == .done);
    var three: Asked = undefined;
    try three.begin(&context);
    defer three.end();
    try three.sends("Proxy-Authorization", "Basic YTox");
    try three.answer(.{ .status = 200 }, .done);
}
