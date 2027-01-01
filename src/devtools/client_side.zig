//! What a program has of this directory that only drives a browser (crane-webdriver, GitHub #2610): the protocol's client and its ids, without a
//! browser behind them. Its module there is `devtools_client`. A program that has the browser too has the whole `devtools` under that name, for a file is
//! in one module of a program alone.

pub const client = @import("client.zig");
pub const ids = @import("ids.zig");
