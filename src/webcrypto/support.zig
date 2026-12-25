//! SubtleCrypto.supports() (Modern Algorithms in the Web Cryptography API 3.2.6 and 3.3, specs/w3c/webcrypto-modern-algos.md; GitHub #223):
//! whether an operation takes an algorithm, as far as that can be said with no key and no data.

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const aes = @import("aes.zig");
const asymmetric = @import("asymmetric_keys.zig");
const kdf = @import("kdf.zig");
const keys = @import("key.zig");
const normalize = @import("normalize.zig");
const operations = @import("operations.zig");
const registry = @import("registry.zig");
const rsa = @import("rsa.zig");
const secret_keys = @import("secret_keys.zig");

const Input = normalize.Input;

/// The names of 3.2.6 step 1.
const Named = enum { encrypt, decrypt, sign, verify, digest, generateKey, deriveKey, deriveBits, importKey, exportKey, wrapKey, unwrapKey, encapsulateKey, encapsulateBits, decapsulateKey, decapsulateBits, getPublicKey };

/// The third argument: the number of bits that "deriveBits" derives, or the algorithm of the key that "deriveKey" derives, "wrapKey" exports and
/// "unwrapKey" imports.
pub const With = union(enum) { length: ?u32, algorithm: Input };

pub fn supports(realm: runtime.Context, operation: []const u8, algorithm: Input, with: With) engine.Error!bool {
    // 1. "If operation is not one of (...), return false."
    const named = std.meta.stringToEnum(Named, operation) orelse return false;
    const additional = switch (with) {
        .length => |length| return check(realm, named, algorithm, length),
        .algorithm => |additional| additional,
    };
    switch (named) {
        // 2 and 7. "If operation is "deriveKey"".
        .deriveKey => {
            // "If normalizing additionalAlgorithm with op set to "importKey" results in an error, or determining support from operation steps
            // (...) returns false, return false." Its unknown parameters are looked for among those of "get key length", which has all of them.
            var import = (try normalize.attempt(realm, additional, .import_key)) orelse return false;
            defer import.deinit();
            if (!stepsHold(.import_key, &import, null)) return false;
            // "If the result of checking support for an algorithm with op set to "get key length" and alg set to additionalAlgorithm is false,
            // return false."
            if (!try checkOperation(realm, .get_key_length, additional, null)) return false;
            // "Let length be the result of performing the get key length algorithm specified by additionalAlgorithm using
            // normalizedAdditionalAlgorithm. Set operation to "deriveBits"."
            var derived = (try normalize.attempt(realm, additional, .get_key_length)) orelse return false;
            defer derived.deinit();
            const length = secret_keys.getKeyLength(operations.metadata(&derived) catch return false) catch return false;
            return check(realm, .deriveBits, algorithm, length);
        },
        // 3. "If the result of checking support for an algorithm with op set to "importKey" and alg set to additionalAlgorithm is false, return
        // false."
        .unwrapKey => if (!try check(realm, .importKey, additional, null)) return false,
        // 4. The same with "exportKey".
        .wrapKey => if (!try check(realm, .exportKey, additional, null)) return false,
        // 5. An algorithm that shares a key: there is none here, and `check` says so.
        .encapsulateKey, .decapsulateKey => {},
        else => {},
    }
    // 8. "Return the result of checking support for an algorithm, with op set to operation, alg set to algorithm, and length set to length."
    return check(realm, named, algorithm, null);
}

/// 3.3 "check support for an algorithm".
fn check(realm: runtime.Context, operation: Named, algorithm: Input, length: ?u32) engine.Error!bool {
    return switch (operation) {
        // 1-2. TODO(webcrypto encapsulation): ML-KEM and the hybrids of it; no algorithm is registered for these.
        .encapsulateKey, .encapsulateBits, .decapsulateKey, .decapsulateBits => false,
        // No algorithm has an operation of this name: with no algorithm for the new key nothing is said of it.
        .deriveKey => false,
        // 3. "getPublicKey": normalized for "exportKey"; whether the algorithm has public keys that a private one gives.
        .getPublicKey => {
            var normalized = (try normalize.attempt(realm, algorithm, .export_key)) orelse return false;
            defer normalized.deinit();
            return try knowsParameters(realm, algorithm, .algorithm) and asymmetric.isAsymmetric(normalized.id);
        },
        .encrypt => checkOperation(realm, .encrypt, algorithm, length),
        .decrypt => checkOperation(realm, .decrypt, algorithm, length),
        .sign => checkOperation(realm, .sign, algorithm, length),
        .verify => checkOperation(realm, .verify, algorithm, length),
        .digest => checkOperation(realm, .digest, algorithm, length),
        .generateKey => checkOperation(realm, .generate_key, algorithm, length),
        .deriveBits => checkOperation(realm, .derive_bits, algorithm, length),
        .importKey => checkOperation(realm, .import_key, algorithm, length),
        .exportKey => checkOperation(realm, .export_key, algorithm, length),
        .wrapKey => checkOperation(realm, .wrap_key, algorithm, length),
        .unwrapKey => checkOperation(realm, .unwrap_key, algorithm, length),
    };
}

/// Steps 4 to 7 of it.
fn checkOperation(realm: runtime.Context, operation: registry.Operation, algorithm: Input, length: ?u32) engine.Error!bool {
    // 4. "Let normalizedAlgorithm be the result of normalizing an algorithm, with alg set to alg and op set to op."
    var normalized = (try normalize.attempt(realm, algorithm, operation)) orelse return switch (operation) {
        // 5. "If op is "wrapKey", return the result of checking support for an algorithm with op set to "encrypt"": one that does not wrap by
        // itself. So with "unwrapKey" and "decrypt".
        .wrap_key => checkOperation(realm, .encrypt, algorithm, length),
        .unwrap_key => checkOperation(realm, .decrypt, algorithm, length),
        else => false,
    };
    defer normalized.deinit();
    // 6-7.
    const registration = registry.lookup(normalized.id.name(), operation) catch return false;
    return try knowsParameters(realm, algorithm, registration.dictionary) and stepsHold(operation, &normalized, length);
}

/// "Check for unknown algorithm parameters": whether each own property of `algorithm` is a member of `dictionary`, which it was converted to, such
/// as none is that a later specification adds. The properties that a page can list, as in Chrome.
fn knowsParameters(realm: runtime.Context, algorithm: Input, dictionary: registry.Dictionary) engine.Error!bool {
    // 1. "If alg is not an object, return true."
    if (algorithm != .object) return true;
    // 2. "For each own property key key of alg that is a string".
    const listed = try engine.enumerableOwnPropertyKeys(realm, algorithm.object, realm.allocator);
    defer {
        for (listed) |key| realm.allocator.free(key);
        realm.allocator.free(listed);
    }
    for (listed) |key| {
        // 2.1. "If key is not the identifier of a member of the IDL dictionary type (...), return false."
        if (std.mem.eql(u8, key, "name")) continue;
        for (dictionary.members()) |member| {
            if (std.mem.eql(u8, key, member)) break;
        } else return false;
        // 2.2. "If that member is of the type HashAlgorithmIdentifier": the same of the hash.
        if (!std.mem.eql(u8, key, "hash")) continue;
        const hash = try engine.getProperty(realm, algorithm.object, "hash");
        defer hash.release();
        if (engine.typeOf(realm, hash.borrow()) == .object and !try knowsParameters(realm, .{ .object = hash.borrow() }, .algorithm)) return false;
    }
    // 3.
    return true;
}

/// "Determine support from operation steps": whether the steps of `operation` come to a key, to data or to a result, or throw before that. No key
/// has a usage here.
fn stepsHold(operation: registry.Operation, algorithm: *const normalize.Algorithm, length: ?u32) bool {
    steps(operation, algorithm, length) catch return false;
    return true;
}

fn steps(operation: registry.Operation, algorithm: *const normalize.Algorithm, length: ?u32) !void {
    const metadata = try operations.metadata(algorithm);
    switch (operation) {
        .encrypt, .decrypt => switch (algorithm.id) {
            .aes_ctr => try aes.checkCounter(algorithm.counter.?, algorithm.length.?),
            .aes_cbc => try aes.checkInitialBlock(algorithm.iv.?),
            .aes_gcm => _ = try aes.tagBits(algorithm.tag_length),
            else => {},
        },
        .derive_bits => switch (algorithm.id) {
            .hkdf => _ = try kdf.hkdfLength(algorithm.hash.?, length),
            .pbkdf2 => _ = try kdf.pbkdf2Length(algorithm.iterations.?, length),
            else => _ = try operations.checkedPeer(algorithm, length),
        },
        .generate_key => if (asymmetric.isAsymmetric(algorithm.id)) {
            try asymmetric.checkGenerate(metadata);
            // "Expected to fail (...) for an implementation-specific reason".
            if (algorithm.modulus_length) |bits| if (!rsa.generates(bits, algorithm.public_exponent.?)) return error.NotSupportedError;
        } else {
            _ = try secret_keys.checkGenerate(metadata, keys.Usages.empty);
        },
        .import_key => if (asymmetric.isAsymmetric(algorithm.id)) {
            // Of the steps of these, only the elliptic curves' ask for anything before the key data: that the curve is one that is known.
            if (algorithm.named_curve != null) try asymmetric.checkGenerate(metadata);
        } else try secret_keys.validateImport(metadata, keys.Usages.empty),
        .get_key_length => _ = try secret_keys.getKeyLength(metadata),
        // The first thing that the steps of the others name is the key, the data or what they return.
        .sign, .verify, .digest, .wrap_key, .unwrap_key, .export_key => {},
    }
}
