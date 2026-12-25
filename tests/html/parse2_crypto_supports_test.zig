//! SubtleCrypto.supports(), getPublicKey() and the key formats "raw-secret" and "raw-public" (Modern Algorithms in the Web Cryptography API
//! 3.1.1, 3.2.5, 3.2.6; GitHub #223, #728). supports() said false whatever it was asked, getPublicKey() and the two formats rejected.
//!
//! Chrome 159 and Firefox 162 have the formats, Chrome the two methods (wpt.fyi, 2026-12-18, WebCryptoAPI/modern-algos).
const std = @import("std");
const testing = std.testing;
const helpers = @import("edges_node_holders_helpers.zig");
const Browser = @import("browser").Browser;

/// A secure context: crypto.subtle is there.
const page_url = "https://web-platform.test:8443/supports.html";

/// Runs `source`, which leaves its `answer`, and compares that.
fn expectAnswer(source: []const u8, want: []const u8) !void {
    const browser = try Browser.init(testing.allocator, .{});
    defer browser.deinit();
    const page = browser.current_context orelse return error.NoPage;
    try page.loadHTML("<!doctype html><body>", .{ .base_url = page_url });
    try page.runScript(source);
    try @import("loop_settle.zig").settle(browser);
    const answer = try page.evaluateScriptToString("String(globalThis.answer)", testing.allocator);
    defer testing.allocator.free(answer);
    try testing.expectEqualStrings(want, answer);
}

fn asked() !void {
    try expectAnswer(
        \\const iv = n => new Uint8Array(n), hkdf = { name: 'HKDF', hash: 'SHA-256', salt: iv(4), info: iv(0) }, pbkdf2 = { name: 'PBKDF2', hash: 'SHA-256', salt: iv(4), iterations: 9 };
        \\const rsa = { modulusLength: 2048, publicExponent: Uint8Array.of(1, 0, 1), hash: 'SHA-256' };
        \\const yes = [
        \\  ['digest', 'SHA-256'], ['digest', 'sha-1'], ['digest', { name: 'SHA-512' }],
        \\  ['generateKey', { name: 'AES-GCM', length: 256 }], ['generateKey', { name: 'HMAC', hash: 'SHA-256' }], ['generateKey', { name: 'ECDSA', namedCurve: 'P-384' }], ['generateKey', 'Ed25519'],
        \\  ['generateKey', { name: 'RSA-PSS', ...rsa }], ['importKey', 'AES-CBC'], ['importKey', { name: 'HMAC', hash: 'SHA-1' }], ['importKey', { name: 'ECDH', namedCurve: 'P-256' }], ['importKey', 'PBKDF2'],
        \\  ['exportKey', 'AES-KW'], ['exportKey', 'RSA-OAEP'], ['sign', 'HMAC'], ['sign', { name: 'ECDSA', hash: 'SHA-256' }], ['verify', { name: 'RSA-PSS', saltLength: 32 }], ['sign', { name: 'ECDSA', hash: { name: 'SHA-256' } }],
        \\  ['encrypt', { name: 'AES-GCM', iv: iv(12) }], ['decrypt', { name: 'AES-GCM', iv: iv(12), tagLength: 96, additionalData: iv(1) }], ['encrypt', { name: 'AES-CTR', counter: iv(16), length: 64 }], ['decrypt', { name: 'AES-CBC', iv: iv(16) }], ['encrypt', 'RSA-OAEP'],
        \\  ['deriveBits', hkdf, 256], ['deriveBits', hkdf, 255 * 256], ['deriveBits', pbkdf2, 8], ['deriveKey', hkdf, { name: 'AES-GCM', length: 128 }], ['deriveKey', pbkdf2, { name: 'HMAC', hash: 'SHA-256' }], ['deriveKey', hkdf, { name: 'HMAC', hash: 'SHA-256', length: 255 * 256 }],
        \\  ['wrapKey', 'AES-KW'], ['wrapKey', { name: 'AES-GCM', iv: iv(12) }], ['wrapKey', 'AES-KW', 'AES-GCM'], ['unwrapKey', 'AES-KW', { name: 'HMAC', hash: 'SHA-256' }], ['unwrapKey', 'RSA-OAEP', 'HKDF'],
        \\  ['getPublicKey', 'ECDSA'], ['getPublicKey', 'RSA-PSS'], ['getPublicKey', 'X25519'],
        \\  ['digest', 'SHA-256', null], ['digest', 'SHA-256', undefined], ['digest', 'SHA-256', 7], ['digest', 'SHA-256', 'nothing'],
        \\];
        \\const no = [
        \\  ['invalid', 'AES-GCM'], ['', 'AES-GCM'], ['GENERATEKEY', { name: 'AES-GCM', length: 256 }], ['digest', 'MD5'], ['digest', ''], ['digest', {}], ['digest', { get name() { throw 1; } }], ['digest', 'AES-GCM'],
        \\  ['generateKey', 'AES-GCM'], ['generateKey', { name: 'AES-GCM', length: 100 }], ['generateKey', { name: 'HMAC', hash: 'SHA-256', length: 0 }], ['generateKey', { name: 'HMAC', hash: 'nothing' }], ['generateKey', { name: 'ECDH', namedCurve: 'P-51' }], ['generateKey', 'HKDF'],
        \\  ['generateKey', { name: 'RSA-PSS', ...rsa, modulusLength: 3 }], ['generateKey', { name: 'RSA-PSS', ...rsa, publicExponent: Uint8Array.of(4) }], ['generateKey', { name: 'RSA-PSS', ...rsa, publicExponent: Uint8Array.of(1) }],
        \\  ['importKey', { name: 'HMAC', hash: 'SHA-256', length: 0 }], ['importKey', { name: 'ECDSA', namedCurve: 'nothing' }], ['importKey', 'HMAC'], ['exportKey', 'HKDF'], ['exportKey', 'SHA-256'],
        \\  // What a later specification adds is not known here.
        \\  ['digest', { name: 'SHA-256', length: 5 }], ['importKey', { name: 'AES-GCM', length: 128 }], ['sign', { name: 'ECDSA', hash: { name: 'SHA-256', more: 1 } }], ['getPublicKey', { name: 'ECDSA', namedCurve: 'P-256' }],
        \\  ['encrypt', { name: 'AES-GCM', iv: iv(12), tagLength: 100 }], ['encrypt', { name: 'AES-CBC', iv: iv(10) }], ['encrypt', { name: 'AES-CTR', counter: iv(16), length: 0 }], ['encrypt', { name: 'AES-CTR', counter: iv(16), length: 129 }], ['encrypt', { name: 'AES-CTR', counter: iv(10), length: 8 }], ['encrypt', 'AES-KW'],
        \\  ['deriveBits', hkdf], ['deriveBits', hkdf, null], ['deriveBits', hkdf, 11], ['deriveBits', hkdf, 255 * 256 + 8], ['deriveBits', pbkdf2], ['deriveBits', pbkdf2, 11], ['deriveBits', { ...pbkdf2, iterations: 0 }, 8],
        \\  ['deriveKey', hkdf], ['deriveKey', hkdf, 'AES-GCM'], ['deriveKey', hkdf, { name: 'HMAC', hash: 'SHA-256', length: 255 * 256 + 8 }], ['deriveKey', hkdf, { name: 'AES-GCM', length: 128, more: 1 }], ['deriveKey', hkdf, 'nothing'], ['deriveKey', hkdf, 'HKDF'],
        \\  ['wrapKey', 'HMAC'], ['wrapKey', 'AES-KW', 'HKDF'], ['wrapKey', 'AES-GCM', 'AES-GCM'], ['unwrapKey', 'AES-KW', 'HMAC'], ['unwrapKey', { name: 'AES-CBC', iv: iv(3) }, 'HKDF'],
        \\  ['getPublicKey', 'AES-GCM'], ['getPublicKey', 'HKDF'], ['encapsulateKey', 'ML-KEM-768', { name: 'AES-GCM', length: 256 }], ['encapsulateBits', 'ML-KEM-768'], ['decapsulateBits', 'ECDH'],
        \\];
        \\const told = v => JSON.stringify(v, (k, x) => ArrayBuffer.isView(x) ? x.length + ' bytes' : x), tried = a => { try { return SubtleCrypto.supports(...a); } catch (e) { return e.name; } };
        \\const wrong = [...yes.filter(a => tried(a) !== true).map(a => 'not true: ' + told(a) + ' ' + tried(a)), ...no.filter(a => tried(a) !== false).map(a => 'not false: ' + told(a) + ' ' + tried(a))];
        \\for (const a of [[], ['digest'], ['deriveBits', hkdf, -1], ['deriveBits', hkdf, 2 ** 32], ['digest', Symbol()]]) if (tried(a) !== 'TypeError') wrong.push('no TypeError: ' + a.length + ' ' + tried(a));
        \\globalThis.answer = wrong.join('\n');
    , "");
}

test "supports() says what an operation takes, by its own steps (GitHub #223)" {
    try helpers.onFreshThread(asked);
}

fn formats() !void {
    try expectAnswer(
        \\const s = crypto.subtle, bytes = Uint8Array.from({ length: 32 }, (_, i) => i), said = [], hex = b => new Uint8Array(b).join(), tried = p => p.then(v => v, e => e.name);
        \\const secret = [['AES-CTR', ['encrypt']], ['AES-CBC', ['encrypt']], ['AES-GCM', ['encrypt']], ['AES-KW', ['wrapKey']], [{ name: 'HMAC', hash: 'SHA-256' }, ['sign']]], base = ['HKDF', 'PBKDF2'];
        \\const pairs = [[{ name: 'ECDSA', namedCurve: 'P-256' }, ['sign', 'verify']], [{ name: 'ECDH', namedCurve: 'P-384' }, ['deriveBits']], ['Ed25519', ['sign', 'verify']], ['X25519', ['deriveBits']]];
        \\(async () => {
        \\  for (const [a, uses] of secret) {
        \\    const key = await s.importKey('raw-secret', bytes, a, true, uses);
        \\    const raw = await s.exportKey('raw-secret', key), same = hex(raw) === hex(await s.exportKey('raw', key));
        \\    const kw = await s.importKey('raw-secret', bytes, 'AES-KW', false, ['wrapKey', 'unwrapKey']);
        \\    const back = await s.unwrapKey('raw-secret', await s.wrapKey('raw-secret', key, kw, 'AES-KW'), kw, 'AES-KW', a, true, uses);
        \\    said.push([key.algorithm.name, key.type, same, raw.byteLength, hex(await s.exportKey('raw', back)) === hex(raw), await tried(s.exportKey('raw-public', key)), await tried(s.importKey('raw-public', bytes, a, true, uses))].join(' '));
        \\  }
        \\  for (const a of base) said.push([a, (await s.importKey('raw-secret', bytes, a, false, ['deriveBits'])).type, await tried(s.importKey('raw-public', bytes, a, false, ['deriveBits']))].join(' '));
        \\  for (const [a, uses] of pairs) {
        \\    const { publicKey: key, privateKey } = await s.generateKey(a, true, uses), raw = await s.exportKey('raw-public', key), use = uses.filter(u => u === 'verify');
        \\    const back = await s.importKey('raw-public', raw, a, true, use);
        \\    said.push([back.algorithm.name, back.type, hex(raw) === hex(await s.exportKey('raw', back)), await tried(s.exportKey('raw-public', privateKey)), await tried(s.exportKey('raw-secret', key)), await tried(s.importKey('raw-secret', raw, a, true, use))].join(' '));
        \\  }
        \\  const k = await s.importKey('raw', bytes, 'AES-GCM', true, ['encrypt']);
        \\  said.push(await tried(s.exportKey('raw-seed', k)), await tried(s.exportKey('raw-private', k)), await tried(s.exportKey('nothing', k)));
        \\})().then(() => { answer = said.join('\n'); }, e => { answer = said.join('\n') + '\nfailed: ' + e; });
        \\globalThis.answer = 'pending';
    ,
        \\AES-CTR secret true 32 true NotSupportedError NotSupportedError
        \\AES-CBC secret true 32 true NotSupportedError NotSupportedError
        \\AES-GCM secret true 32 true NotSupportedError NotSupportedError
        \\AES-KW secret true 32 true NotSupportedError NotSupportedError
        \\HMAC secret true 32 true NotSupportedError NotSupportedError
        \\HKDF secret NotSupportedError
        \\PBKDF2 secret NotSupportedError
        \\ECDSA public true InvalidAccessError NotSupportedError NotSupportedError
        \\ECDH public true InvalidAccessError NotSupportedError NotSupportedError
        \\Ed25519 public true InvalidAccessError NotSupportedError NotSupportedError
        \\X25519 public true InvalidAccessError NotSupportedError NotSupportedError
        \\NotSupportedError
        \\NotSupportedError
        \\TypeError
    );
}

test "raw-secret is raw for a secret key, and raw-public for a public one (GitHub #728)" {
    try helpers.onFreshThread(formats);
}

fn publicKeys() !void {
    try expectAnswer(
        \\const s = crypto.subtle, said = [], hex = b => new Uint8Array(b).join(), tried = p => p.then(v => 'fulfilled', e => e.name), data = new Uint8Array(5);
        \\const cases = [[{ name: 'ECDSA', namedCurve: 'P-256' }, ['sign', 'verify'], ['verify']], [{ name: 'ECDH', namedCurve: 'P-384' }, ['deriveBits', 'deriveKey'], []], ['Ed25519', ['sign', 'verify'], ['verify', 'verify']], ['X25519', ['deriveBits'], []],
        \\  [{ name: 'RSA-OAEP', modulusLength: 1024, publicExponent: Uint8Array.of(1, 0, 1), hash: 'SHA-256' }, ['encrypt', 'decrypt', 'wrapKey', 'unwrapKey'], ['wrapKey', 'encrypt']]];
        \\(async () => {
        \\  for (const [a, uses, wanted] of cases) {
        \\    const { publicKey, privateKey } = await s.generateKey(a, false, uses);
        \\    const got = await s.getPublicKey(privateKey, wanted), format = publicKey.algorithm.name === 'RSA-OAEP' ? 'spki' : 'raw-public';
        \\    said.push([got.algorithm.name, got.type, got.extractable, got.usages, hex(await s.exportKey(format, got)) === hex(await s.exportKey(format, publicKey)), got === publicKey,
        \\      await tried(s.getPublicKey(publicKey, wanted)), await tried(s.getPublicKey(privateKey, ['deriveBits']))].join(' '));
        \\    if (a.name === 'ECDSA') { const how = { name: 'ECDSA', hash: 'SHA-256' }; said.push(await s.verify(how, got, await s.sign(how, privateKey, data), data)); }
        \\  }
        \\  const secret = await s.generateKey({ name: 'AES-GCM', length: 128 }, true, ['encrypt']);
        \\  said.push(await tried(s.getPublicKey(secret, [])), await tried(s.getPublicKey({}, [])), await tried(s.getPublicKey(secret, ['nothing'])));
        \\})().then(() => { answer = said.join('\n'); }, e => { answer = said.join('\n') + '\nfailed: ' + e; });
        \\globalThis.answer = 'pending';
    ,
        \\ECDSA public true verify true false InvalidAccessError SyntaxError
        \\true
        \\ECDH public true  true false InvalidAccessError SyntaxError
        \\Ed25519 public true verify true false InvalidAccessError SyntaxError
        \\X25519 public true  true false InvalidAccessError SyntaxError
        \\RSA-OAEP public true encrypt,wrapKey true false InvalidAccessError SyntaxError
        \\NotSupportedError
        \\TypeError
        \\TypeError
    );
}

test "getPublicKey() makes the public key of a private one, whatever that lets out (GitHub #223)" {
    try helpers.onFreshThread(publicKeys);
}
