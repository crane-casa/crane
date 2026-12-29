//! The MCP server through include/crane.h, from C: the cases of
//! c_api_mcp.c (GitHub #521), each run as a test of its own.

const run = @import("c_case.zig").run;

extern fn crane_c_case_mcp_start_request_stop(why: [*]u8, len: usize) c_int;
extern fn crane_c_case_mcp_options(why: [*]u8, len: usize) c_int;
extern fn crane_c_case_mcp_and_tabs_start_no_process(why: [*]u8, len: usize) c_int;

test "crane_browser_start_mcp serves a request with its bearer token; crane_browser_stop_mcp stops it" {
    try run(&crane_c_case_mcp_start_request_stop);
}

test "crane_browser_start_mcp refuses bad options and takes every option: TLS, heap analysis, roots, origins" {
    try run(&crane_c_case_mcp_options);
}

test "the library starts no process, whatever its pages and its MCP server's client do, and says so to a host that asks" {
    try run(&crane_c_case_mcp_and_tabs_start_no_process);
}
