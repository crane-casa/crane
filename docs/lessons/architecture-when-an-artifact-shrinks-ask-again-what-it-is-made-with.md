# Architecture: When an artifact shrinks, ask again what it is made with

**Date**: 2026-12-26
**Lesson**: Crane's V8 snapshot held every interface object once, and so the program that writes it had every interface in it, and every program that restores it wrote down the address of each of 9,234 callbacks when it started. Then the snapshot came to hold three templates. The table and the program stayed as they were for five weeks, because nobody asked them again.

**Why**: V8 asks an embedder's table of external references about one thing: a callback that is in the snapshot (src/codegen/external-reference-encoder.cc and src/snapshot/; a search of its source for `api_external_references` shows every reader). A table with 9,194 entries too many works. No test fails over it, and its cost is spread over every build and every start.

**What Happened**: GitHub #1453 looked for the memory of Crane's builds. The program that writes the snapshot runs for a fifth of a second and was a second compile of the whole browser beside every test program: 53 seconds and 2.3 GB on x86-64 Linux, 66 seconds and 6.4 GB on macOS. The first plans kept its table and made the program small around it: a file with the names of all 9,234 callbacks, written by one more step of the build. Asking who reads the table made the file unnecessary. The snapshot names 40 callbacks.

**Fix** (GitHub #1816):
1. `external_references.zig` has the callbacks of what the snapshot holds (`interface_bindings.snapshot_templates`) and of its global. One that is missing ends the generator: V8 says "Unknown external reference".
2. With so few, each is registered by its name, and the names are in the snapshot's stamp.
3. The generator has those callbacks without their steps ([a function that ends at its first line](workflow-a-function-that-ends-at-its-first-line-brings-nothing-into-a-program.md)).

**Takeaway**: **A change that makes an artifact smaller is half done until you have asked every table, tool and check that was made for the larger one who still reads it. Look for the reader in the source of what reads, not in the comment that says why it is there.**
