//! What `zig build crane-check` compiles: the code of the program that runs
//! Crane, `crane` (tools/crane.zig), as one that nobody links or runs.
//! (`crane-webdriver` has no browser in it, and is compiled beside this.)

const crane = @import("crane_main");

// What the root of `crane` gives the standard library.
pub const std_options = crane.std_options;
pub const panic = crane.panic;
pub const debug = crane.debug;

comptime {
    // The compiler reads what is referred to, and from there all that a program
    // reaches.
    _ = &crane.main;
}

pub fn main() void {}
