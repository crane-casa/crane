//! Which of the build's steps are lints and generated-file checks: the ones
//! `zig build lints` must run, and `zig build test` runs only through it
//! (build.zig checkLints; GitHub #744). std only.

const std = @import("std");

/// The checks that do not carry the lints' prefix: the committed generated
/// trees against a regeneration, a src/ test block no suite runs, and an
/// import of the impls from outside the generated layer.
pub const checks = [_][]const u8{ "codegen-check", "check-src-tests", "check-impls-boundary" };

/// Whether the step named `name` is one of them. A lint is known by its
/// name, `lint-<what>`, so one added later needs no list.
pub fn isLintStep(name: []const u8) bool {
    for (checks) |check| if (std.mem.eql(u8, name, check)) return true;
    return std.mem.startsWith(u8, name, "lint-") and name.len > "lint-".len;
}

const testing = std.testing;

test "a lint is a step named lint-<what>, and two checks are lints by name (#744)" {
    for ([_][]const u8{ "lint-impls", "lint-build", "lint-added-tomorrow" }) |name| try testing.expect(isLintStep(name));
    for (checks) |name| try testing.expect(isLintStep(name));
    // The step that runs them all, a suite, a tool's tests and other checks
    // are not.
    // (`check-src-tests` asks the test programs: who has made them asks it, GitHub #2035.)
    for ([_][]const u8{ "check-src-tests", "lints", "lint-", "test", "test-merge-gate", "codegen", "crane-check", "check-configure-cache" }) |name| {
        try testing.expect(!isLintStep(name));
    }
}
