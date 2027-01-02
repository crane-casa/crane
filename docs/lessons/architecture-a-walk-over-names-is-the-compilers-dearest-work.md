# Architecture: A walk over names is the compiler's dearest work

**Date**: 2027-01-01
**Lesson**: What runs while compiling runs in an interpreter that checks each step: a comparison of two names there takes half a million instructions, and a table of names that each of many members asks is a walk for each. Ask the compiler's own hash, by `@hasField`.

**Why**: Zig 0.17.1 analyzes the body of a loop anew for each turn of it. Counted in small files, in instructions of the compiler:

| While compiling | Instructions |
|---|---:|
| one turn of a `for` with next to nothing in it | 29,000 |
| `std.mem.eql` of two names of one length that begin alike (`call_member...`) | 560,000 |
| a generic function of a name that says "no such table" | 70,000 |
| `@hasField` of an enum with the names | 66,000 |
| `std.fmt.comptimePrint` of a file, a line and a column (over 940 of them) | 26,000,000 |
| one element put into an array of arrays, `[4096][2]u8` | 1,400,000 |

**What Happened**: The bindings ask each of 15,000 members a dozen questions of the tables that codegen writes beside its interface, and each was `inline for (table) |name| if (comptime std.mem.eql(u8, name, member)) ...`. Each such loop is short and was there for a good reason, and no program was slower by it: it was seen only in the compiler's own report of its analysis by declaration (`zig test --time-report`). The analysis of the whole browser, which every test program with it in it and every check of a change repeats, was 363 billion instructions.

**Fix**: src/runtime/rows_by_name.zig makes a table an enum's names once, and `has` and `placeOf` are one look each. Where an interface has no such table nothing is asked (`has` in `V8Interface`). Words that the compiler puts together are joined with `++` and not formatted (src/base/invariant.zig).

What the compiler makes ships: a constant with the same bytes and another type is another constant, and a release had 7,190 functions of another size by it. Build the release with the change and without it and compare every byte that is loaded, before you say that nothing of it changes.

**Takeaway**: **Before you write a loop over names that runs while compiling, count how many will ask it. An enum's names are a hash that the compiler has already.**
