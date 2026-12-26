//! navigator.credentials.get() with several credential types in one request
//! (Credential Management 2.5.1 step 8; GitHub #451), and credBlob in the JSON
//! form of a creation request (WebAuthn 5.1.8, CTAP 2.1 12.2; GitHub #480).
const std = @import("std");
const testing = std.testing;
const Browser = @import("browser").Browser;

const page_url = "https://credentials.test/page.html";

/// Runs `body`, the body of an async function, in a page of a secure context,
/// and compares what it returns with `expected`.
fn expectPage(comptime body: []const u8, expected: []const u8) !void {
    const browser = try Browser.init(testing.allocator, .{ .snapshot_path = "" });
    defer browser.deinit();
    try browser.navigateWithOptions(page_url, .window, .{ .skip_load = true });
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body></body>", .{ .base_url = page_url });
    try page.runScript("globalThis.answer = null; (async () => {" ++ body ++ "})().then(v => { answer = String(v); }, e => { answer = 'threw ' + e; });");
    while (true) {
        const answer = try page.evaluateScriptToString("answer === null ? '' : 'got ' + answer", testing.allocator);
        defer testing.allocator.free(answer);
        if (answer.len == 0) {
            _ = try browser.runEventLoopBlocking(100);
            continue;
        }
        return testing.expectEqualStrings(expected, answer["got ".len..]);
    }
}

test "credentials.get() with two types that go together in no request says which, and goes on with two that do (GitHub #451)" {
    try expectPage(
        \\const all = {
        \\  digital: { requests: [] },
        \\  federated: { providers: ['https://idp.example'] },
        \\  identity: { providers: [] },
        \\  otp: { transport: ['sms'] },
        \\  password: true,
        \\  publicKey: { challenge: new Uint8Array(1) },
        \\};
        \\const names = Object.keys(all), lines = [];
        \\for (let i = 0; i < names.length; i++) for (let j = i + 1; j < names.length; j++) {
        \\  const error = await navigator.credentials.get({ [names[i]]: all[names[i]], [names[j]]: all[names[j]] }).then(() => 'resolved', e => e);
        \\  if (error === 'resolved') { lines.push(names[i] + ' and ' + names[j]); continue; }
        \\  if (error.name !== 'NotSupportedError') lines.push(names[i] + ' ' + names[j] + ': ' + error);
        \\  const named = error.message.match(/'[a-z-]+'/g) || [];
        \\  lines.push(named.join(' '));
        \\}
        \\// `false` asks for no password.
        \\const alone = await navigator.credentials.get({ password: false, otp: all.otp }).then(() => 'resolved', e => e);
        \\lines.push(alone.name, (alone.message.match(/'[a-z-]+'/g) || ['one type']).join(' '));
        \\return lines.join('\n');
    ,
        // Of the registry's pairs, password with federated alone is allowed; there is no such credential to choose from.
        \\'digital-credential' 'federated'
        \\'digital-credential' 'identity'
        \\'digital-credential' 'otp'
        \\'digital-credential' 'password'
        \\'digital-credential' 'public-key'
        \\'federated' 'identity'
        \\'federated' 'otp'
        \\federated and password
        \\'federated' 'public-key'
        \\'identity' 'otp'
        \\'identity' 'password'
        \\'identity' 'public-key'
        \\'otp' 'password'
        \\'otp' 'public-key'
        \\'password' 'public-key'
        \\NotSupportedError
        \\one type
    );
}

test "parseCreationOptionsFromJSON() decodes credBlob, whose bytes the client stores, and refuses one that is not base64url (GitHub #480)" {
    try expectPage(
        \\const json = credBlob => ({
        \\  rp: { name: 'r' }, user: { id: 'dGVzdA', name: 'u', displayName: 'U' }, challenge: 'dGVzdA',
        \\  pubKeyCredParams: [{ type: 'public-key', alg: -7 }], extensions: { minPinLength: true, ...credBlob },
        \\});
        \\const { credBlob, minPinLength } = PublicKeyCredential.parseCreationOptionsFromJSON(json({ credBlob: 'AAEC_w' })).extensions;
        \\const lines = [credBlob instanceof ArrayBuffer && new Uint8Array(credBlob).join(), minPinLength];
        \\lines.push('credBlob' in PublicKeyCredential.parseCreationOptionsFromJSON(json({})).extensions);
        \\try { PublicKeyCredential.parseCreationOptionsFromJSON(json({ credBlob: 'not base64url' })); lines.push('no error'); }
        \\catch (e) { lines.push(e.name, e.message); }
        \\const request = PublicKeyCredential.parseRequestOptionsFromJSON({ challenge: 'dGVzdA', extensions: { credBlob: '' } });
        \\lines.push(request.extensions.credBlob.byteLength);
        \\return lines.join('\n');
    ,
        \\0,1,2,255
        \\true
        \\false
        \\EncodingError
        \\Failed to execute 'parseCreationOptionsFromJSON' on 'PublicKeyCredential': Invalid base64url string for credBlob.
        \\0
    );
}
