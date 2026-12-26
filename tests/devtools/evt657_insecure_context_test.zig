//! Security.setIgnoreCertificateErrors on the browser's session (GitHub
//! #1296). Puppeteer sends it once, as it connects with acceptInsecureCerts,
//! and it reached the contexts that were there: one that the client made later
//! refused the certificate. Chrome asks the browser session's handler at each
//! certificate error, whatever context the page is of (content/browser/
//! devtools/devtools_instrumentation.cc, HandleCertificateError).

const std = @import("std");
const testing = std.testing;
const proxy = @import("evt657_proxy.zig");

test "a context that is made after the browser was told to accept insecure certificates accepts them, and one made after it was told not to refuses them" {
    var gpa: @import("f3_worker_fixture.zig").LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    var tab: proxy.Tab = undefined;
    try tab.open(gpa.allocator());
    defer tab.close();

    try tab.fx.ok("Security.setIgnoreCertificateErrors", "{\"ignore\":true}", "");
    try tab.openContext();
    try tab.expectNavigate("https://site.test/", "");
    try tab.expectEvaluate("document.title", "of the site");
    try tab.fx.ok("Security.setIgnoreCertificateErrors", "{\"ignore\":false}", "");
    try tab.openContext();
    try tab.expectNavigate("https://site.test/", "net::ERR_CERT_AUTHORITY_INVALID");
}
