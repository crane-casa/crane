# Workflow: A function that ends at its first line brings nothing into a program

**Date**: 2026-12-26
**Lesson**: A Zig program has in it what its functions refer to, and all that those refer to. A function whose first statement ends it under a condition known at compile time refers to nothing after that line. So a program that needs functions for their addresses can have them without their steps, from the same source as the program that runs them.

**Why**: Sema analyses the body of every function that is referred to with `&f`, in a comptime constant too, whether or not the constant is used at run time. It stops at a statement that does not return when it knows the condition: `if (comptime names_only) called(@src());`, with `called` a `noreturn` function. An address is all that V8 needs of a callback while a snapshot is made.

**What Happened**: Crane's snapshot generator gives V8 the addresses of 40 callbacks and calls none. Every one of them reached the whole browser. With the line at the head of each the first trial was no faster: 494 of 550 billion instructions. Two other ways led in. One was a constant of the binding, with a function pointer in it beside the flags that a template is made by. The other was a compile-time check over every interface, in a file that the template code imports.

**Fix**:
1. Put a compile error where everything must pass that is not to come in: here where an interface's vtable is made, `if (@hasDecl(@import("root"), "has_no_interfaces")) @compileError(...)` (src/runtime/vtable_builder.zig). Compile with `-fno-emit-bin -freference-trace=40`, and group the errors by the end of their traces: 1,161 errors were two ways.
2. Take what is asked of a constant apart from the functions beside it (`interface.zig` `stepless`), and ask a type what a vtable would say (`young_objects.zig` `fieldsFor`).
3. Leave the compile error in. The next way in is an error that names itself, in the seconds that the program now takes.

After it: 30 billion instructions, 0.8 GB and 5 seconds on x86-64 Linux, from 550 billion, 2.3 GB and 53 seconds; 46 billion, 1.0 GB and 3 seconds on macOS, from 982 billion, 6.4 GB and 64 seconds. The snapshot is the same, byte for byte.

**Takeaway**: **To make a program small, do not write a second one beside it: cut the first at the head of the functions whose steps it never runs, and let the compiler refuse whatever comes in another way.**
