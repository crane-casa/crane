//! Whom a proxy's password goes to (Fetch, HTTP-network-or-cache fetch steps 8.22 and 16.4): the proxy that took it, and no other one.

const std = @import("std");
const testing = std.testing;
const NetworkContext = @import("fetch").network.NetworkContext;
const by_hand = @import("asked_by_hand.zig");
const Asked = by_hand.Asked;

const allocator = testing.allocator;

test "a proxy is sent the password that it took, and no other proxy's" {
    var rules = try NetworkContext.ProxyRules.parse(allocator, "http=first.test:1,second.test:2,direct://", "");
    defer rules.deinit();
    var context: NetworkContext = .init(allocator);
    defer context.deinit();
    try context.configure(.{ .proxy = .{ .rules = &rules } });

    // The first proxy asks, is told, and cannot be reached any more: the request goes on to the second.
    var one: Asked = undefined;
    try one.begin(&context);
    defer one.end();
    try one.sends("Proxy-Authorization", null);
    try one.answer(by_hand.proxys_challenge, .auth);
    try one.give("a", "1");
    try one.sends("Proxy-Authorization", "Basic YTox");
    try one.loseProxy();
    try one.sends("Proxy-Authorization", null);
    // The second one asks for its own, which the next request goes out with at once.
    try one.answer(by_hand.proxys_challenge, .auth);
    try one.give("b", "2");
    try one.sends("Proxy-Authorization", "Basic Yjoy");
    try one.answer(.{ .status = 200 }, .done);
    var two: Asked = undefined;
    try two.begin(&context);
    defer two.end();
    try two.sends("Proxy-Authorization", "Basic Yjoy");
    // And where there is no proxy in between, the site is sent none.
    try two.loseProxy();
    try two.sends("Proxy-Authorization", null);
    try two.answer(.{ .status = 200 }, .done);
}

test "a password that its proxy refuses is forgotten, and the other proxy's is not" {
    var rules = try NetworkContext.ProxyRules.parse(allocator, "http=first.test:1,second.test:2", "");
    defer rules.deinit();
    var context: NetworkContext = .init(allocator);
    defer context.deinit();
    try context.configure(.{ .proxy = .{ .rules = &rules } });
    // The one that is on its way by the first proxy.
    var one: Asked = undefined;
    try one.begin(&context);
    defer one.end();
    try one.answer(by_hand.proxys_challenge, .auth);
    try one.give("a", "1");
    // Another one hears that the first cannot be reached, and gives the second its password.
    var two: Asked = undefined;
    try two.begin(&context);
    defer two.end();
    try two.loseProxy();
    try two.answer(by_hand.proxys_challenge, .auth);
    try two.give("a", "1");
    try two.answer(.{ .status = 200 }, .done);
    // The first proxy refuses its own: that of the second, which is the same by chance, stays.
    try one.answer(by_hand.proxys_challenge, .auth);
    try testing.expect(try one.job.resumeAuth(.default) == .done);
    var three: Asked = undefined;
    try three.begin(&context);
    defer three.end();
    try three.sends("Proxy-Authorization", "Basic YTox");
    try three.answer(.{ .status = 200 }, .done);
}
