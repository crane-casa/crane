//! Fetch compares a request's URL with its origin three times on its way out (the referrer, the response tainting, the Sec-Fetch-Site header). Both were
//! serialized by a URL parser: they are compared as they stand, and none is parsed again, which was a quarter of what a small request cost.

const std = @import("std");
const testing = std.testing;
const origins = @import("fetch").internal.origins;

test "two URLs as they were serialized are compared without a parse" {
    // (A parse has memory of its own.)
    const none = testing.failing_allocator;
    try testing.expect(try origins.sameOrigin(none, "https://www.a.test/x?y#z", "https://www.a.test"));
    try testing.expect(try origins.sameOrigin(none, "http://127.0.0.1:8000/x", "http://127.0.0.1:8000"));
    try testing.expect(!try origins.sameOrigin(none, "https://www.a.test/", "https://a.test"));
    try testing.expect(!try origins.sameOrigin(none, "https://a.test/", "http://a.test"));
    try testing.expect(!try origins.sameOrigin(none, "https://a.test:8443/", "https://a.test"));
}

test "others are, and compare as before" {
    const a = testing.allocator;
    try testing.expect(try origins.sameOrigin(a, "https://A.test:443/", "https://a.test"));
    try testing.expect(try origins.sameOrigin(a, "https://user@a.test/", "https://a.test"));
    try testing.expect(try origins.sameOrigin(a, "https://[::1]/", "https://[0:0::1]"));
    try testing.expect(!try origins.sameOrigin(a, "https://a.test", "null"));
    try testing.expect(!try origins.sameOrigin(a, "data:,https://a.test", "https://a.test"));
}
