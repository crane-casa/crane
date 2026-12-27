//! What `zig build crane-check` compiles: the code of the two programs that run
//! Crane, `crane` (tools/crane.zig) and `crane-webdriver` (src/webdriver/main.zig),
//! as one program that nobody links or runs.
//!
//! Each has the whole browser in it, and nearly all of the work is the browser's.
//! Compiled apart they were the same analysis twice, side by side (GitHub #1827).

const crane = @import("crane_main");
const crane_webdriver = @import("crane_webdriver_main");

// What the root of `crane` gives the standard library. The other's is looked at
// below: a program has one.
pub const std_options = crane.std_options;
pub const panic = crane.panic;
pub const debug = crane.debug;

comptime {
    // The compiler reads what is referred to, and from there all that a program
    // reaches.
    _ = &crane.main;
    _ = &crane_webdriver.main;
    _ = crane_webdriver.std_options;
}

pub fn main() void {}
