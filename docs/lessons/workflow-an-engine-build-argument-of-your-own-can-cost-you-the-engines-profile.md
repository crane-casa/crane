# Workflow: An engine build argument of your own can cost you the engine's own profile

**Date**: 2026-12-25
**Lesson**: V8 publishes a profile of its builtins with each version, and the profile fits only a build whose builtins do exactly what those of V8's own do, down to the offsets that they read. An argument that adds a field to an object which builtins read moves everything behind it, and the profile is refused.

**Why**: `mksnapshot` hashes the graph of each builtin and compares the hash with the profile's. A load's offset is part of the hash for every builtin that is written in Turboshaft's assembler. V8's build passes `--abort-on-bad-builtin-profile-data`, so it stops at the first that differs. Since 16.0 the slots that an embedder has in a context stand in the context itself, in front of what the builtins read there, and `v8_embedder_data_array_size` says how many there are.

**What Happened**: Until 15.7 those slots were an array that grew with the highest index that was set, and Crane had 12 of its own and any number for its prepared objects. For 16.0.141.32 the build first got `v8_embedder_data_array_size = 13`, with a comment that the profile fits all the same because it goes by a builtin's shape. That was a guess. After nine minutes of compiling, the build ended with "Rejected profile data for KeyedStoreIC_Megamorphic due to function change". Run again with `--warn-about-builtin-profile-data`, `mksnapshot` named 23 of 1,019 builtins, `LoadGlobalIC`, `KeyedLoadIC_Megamorphic`, `RunMicrotasks`, `SetProperty` and `ResolvePromise` among them: the ones a page runs most.

**Fix**: Crane keeps to V8's own number, 5, and needs 3. Two are pointers that every call reads. The third is an object with 40 internal fields in which the realm keeps everything else, and in its last field the next such object (`RealmField`, `keptByRealm` and `keepInRealm` in `src/runtime/engines/v8/v8_wrapper.cpp`). A new thing that a realm keeps is a new line in an enum, not a new build of V8.

To see what an argument costs before you keep it, run the `mksnapshot` command of the build's log by hand with `--warn-about-builtin-profile-data` in place of `--abort-on-bad-builtin-profile-data`, and count the lines.

**Takeaway**: **Before you set an engine's build argument to a value that its reference embedder does not use, ask what the engine publishes for its own configuration - a profile, a snapshot, a list of roots - and let the engine's tool tell you whether that still fits. If it does not, change your own side.**
