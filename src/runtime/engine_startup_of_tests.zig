//! Where the engine's startup data of a test build is: the module the test
//! graph's browser module imports as "startup_data" (browser process.zig;
//! build.zig ModuleConfig.startup_data), made by the build protocol's
//! `Engine.startupOfTests` (src/runtime/engine_build_protocol.zig). A
//! products' graph imports engine_startup_data.zig under that name, which has
//! the bytes in the program.
//!
//! The path has a hash of the file's bytes in it, so it is another one after
//! every change of what the generator is made of. A test program that had it in
//! its own code was compiled only after the generator had run, and machine code
//! was made again that no change had touched (GitHub #1936). So the link says
//! it: the build makes an object with this name and the path, and nothing else.

const std = @import("std");

/// The file that this build's generator wrote, by its absolute path: never one
/// found from the working directory (GitHub #105).
pub fn path() []const u8 {
    return std.mem.span(crane_startup_data_of_tests);
}

extern const crane_startup_data_of_tests: [*:0]const u8;
