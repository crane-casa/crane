# Architecture: What you tell the optimizer is private must have no name at the last link

**Date**: 2026-12-25
**Lesson**: An optimizer that is told that nobody else calls a function may change how the function takes its arguments. If the function then still has its old name in an object, another object that has a function of that name calls yours, with the arguments in the wrong form, and no linker says a word.

**Why**: Every object that uses a function of a C++ header has a copy of it, and the link makes one of them stand for all. That is right as long as all copies take their arguments alike. A link-time optimizer keeps to that for every name that it knows others use. All other functions it makes private, and then it may pass a value where the source passes an address. A name comes back when the machine code is made in several parts: what one part has and another uses must have a name for the whole link, and LLVM gives it the old one, hidden from other programs but not from the other objects of this one.

**What Happened**: The release for macOS became one optimized program on December 24 (GitHub #790). Its optimizer is an ELF linker that cannot read Mach-O libraries, so a tool tells it which names they use. Kept for the libraries, some functions of libc++ that V8's archive has as well made the debug information of our C++ reach over to V8's code, so the tool left them out, with the thought that our copies are our own. Eight parts gave them back to the link, 39 names in one of those programs. V8 calls `std::vector<uint8_t>::emplace_back(const uint8_t&)` where it encodes an array or a null for the DevTools protocol. It got ours, which stored the lowest byte of the address. `Runtime.callFunctionOn` with a list of arguments failed in the nightly for arm64 Macs, and with it `page.evaluate()` of every client. An Intel Mac's program was made in one part already, for another reason, and was right.

Nothing in our gates ran it. The unit tests are Debug builds, web-platform-tests do not go through the protocol, and the program that a cost is measured with has no counted profile: there the function was inlined and the answer was right by chance.

**Fix**:
1. A Mach-O program's machine code is made in one part (`kit_build.zig`, `linkTimeParts`), so what is private stays without a name.
2. The step that runs the optimizer reads the objects that it wrote, on every system, and fails when one shows a name that a library uses or has and that it was not told to keep (`tools/release/taken_symbols.zig`, `exposedBy`).
3. The smoke of a release evaluates a function with arguments over the DevTools protocol, on every system (`tools/release/smoke.zig`).

**Takeaway**: **When a step may change what a name means, read what it wrote and hold that to what you told it. "It is private now" is a claim about the output, not about the input.** And a build that a user gets needs one test of its own for each way in which its users drive it.
