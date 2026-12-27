//! One program's bitcode in parts that LLVM compiles apart from each other (GitHub #1818).

test {
    _ = @import("parts_test.zig");
    _ = @import("bitstream.zig");
    _ = @import("split.zig");
    _ = @import("check.zig");
}
