# Workflow: Code that is optimized apart from its link must see every archive of that link

**Date**: 2026-12-23
**Lesson**: When link-time optimization runs in a step of its own, give that step every archive the real link gets, not only the ones that call back into the code. A function that an archive merely has a copy of must stay a symbol too.

**Why**: The optimizer makes private whatever no archive it can see names. In one link that is safe, because the linker knows its own optimized objects and ignores their groups of duplicates. Taken out and linked as ordinary objects, they are judged like any other: of two copies of one C++ header function the linker keeps the group it reads first and throws the other away. When the kept one is the archive's and the program's own copy is private by then, the program's calls point into nothing.

**What Happened**: GitHub #805 made the release's machine code in eight parts by a step before the link, and gave the step the engine's archives alone. It linked while the program's objects stood before the C libraries on the link line. GitHub #970 then put the libraries first, and the link failed: "relocation refers to a symbol in a discarded section", for five functions of `std::vector`, of which BoringSSL's certificate library has copies. Before, all eight objects were read before the first of the libraries. Now the first object asked for BoringSSL, and its copies were read before the fifth object came.

**Fix**: build.zig `addProgram` takes the archives from the finished list of what the program links; src/platform/kit/kit_build.zig `LinkedCode.archives` says why none may be left out.

**Takeaway**: **A step split off from a link inherits all of the link's inputs. Take them from the link's own list, never from the part of it you think matters.**
