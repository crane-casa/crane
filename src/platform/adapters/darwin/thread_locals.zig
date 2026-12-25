//! Where a program's thread-local variables lie on darwin, and what puts them there.
//!
//! dyld gives each thread one block for the thread-local variables of an image: a copy of what lies from the start of the image's first
//! thread-local section, `__thread_data` (the initialized ones), to the end of its last, `__thread_bss` (the zeroed ones). A variable lies in
//! the block where it lies in the image, counted from that start: the count is written in its descriptor. So the start has to be a multiple of
//! the greatest alignment that any thread-local of the program asks for, and that is the linker's to see to.
//!
//! Zig's own Mach-O linker (0.17.1-dev+77c319a0f0) does not. It aligns `__thread_data` for what is in it and no more. Where that is one `int`,
//! as in a program with V8's archives of December 24, 2026, the start may be a multiple of four alone, and then every pointer, map and handle
//! in `__thread_bss` is four bytes off its place, on every thread. An arm64 processor reads most of them all the same. What stopped the
//! program were the checks that its C++ is compiled with, at a map that was used at such an address: SIGTRAP, in the collection that ended the
//! first object with a finalizer. Before those archives a library's initialized thread-local of eight bytes had happened to be there.
//!
//! So there is one here, of sixteen: the alignment of malloc(), from which the blocks come. The linker puts it into `__thread_data`, whose start
//! is right for all of them then. It costs a thread that touches a thread-local sixteen bytes at most.
//!
//! IT CAN GO when the pinned Zig's linker gives the block's start the greatest alignment of all. Each program is held to that in its own build
//! (tools/thread_local_size.zig `Misplaced`): take this file out, and it says whether it is so.

const std = @import("std");

// per-thread: never read and never written: what it is there for is its place, which it gives to all the others.
threadlocal var place: u8 align(16) = 1;

/// Has `place` in the program: a linker leaves out what nothing names, and a compiler what nobody asks for.
pub inline fn keep() void {
    std.mem.doNotOptimizeAway(&place);
}
