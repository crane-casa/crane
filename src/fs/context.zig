//! The File System Standard's valid file name (https://fs.spec.whatwg.org/#valid-file-name),
//! and the platform's path separator.

const std = @import("std");
const builtin = @import("builtin");

/// Valid file name check.
/// https://fs.spec.whatwg.org/#valid-file-name
///
/// A valid file name is a string that:
/// - is not an empty string
/// - is not equal to "." or ".."
/// - does not contain '/' or any other character used as path separator
pub fn isValidFileName(file_name: []const u8) bool {
    // Not empty
    if (file_name.len == 0) return false;

    // Not "." or ".."
    if (std.mem.eql(u8, file_name, ".") or std.mem.eql(u8, file_name, "..")) {
        return false;
    }

    // Does not contain path separators
    for (file_name) |c| {
        if (c == '/') return false;
        // Windows path separator (if on Windows platform)
        if (builtin.os.tag == .windows) {
            if (c == '\\') return false;
        }
    }

    return true;
}

/// Platform-specific path separator
pub const path_separator: u8 = if (builtin.os.tag == .windows) '\\' else '/';

// ============================================================================
// Tests
// ============================================================================

test "isValidFileName - valid names" {
    try std.testing.expect(isValidFileName("file.txt"));
    try std.testing.expect(isValidFileName("document"));
    try std.testing.expect(isValidFileName("my file.txt"));
    try std.testing.expect(isValidFileName("..."));
    try std.testing.expect(isValidFileName(".hidden"));
    try std.testing.expect(isValidFileName("file.tar.gz"));
}

test "isValidFileName - invalid names" {
    // Empty string
    try std.testing.expect(!isValidFileName(""));

    // "." and ".."
    try std.testing.expect(!isValidFileName("."));
    try std.testing.expect(!isValidFileName(".."));

    // Contains path separator
    try std.testing.expect(!isValidFileName("path/to/file"));
    try std.testing.expect(!isValidFileName("/file"));
    try std.testing.expect(!isValidFileName("file/"));
}
