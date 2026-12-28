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
//!
//! What a program does have in its code is how long the path is. So that is the
//! same for every file: a shorter one has as many "/" more in front, which are
//! one to every system that has them. To the browser it is a constant, as the
//! path itself was, and nothing that ships has a word of this in it.

/// How long the path is. The build says so when a file's is longer.
pub const path_bytes = 512;

/// The file that this build's generator wrote, by its absolute path: never one
/// found from the working directory (GitHub #105).
pub const path: []const u8 = &crane_startup_data_of_tests;

extern const crane_startup_data_of_tests: [path_bytes]u8;
