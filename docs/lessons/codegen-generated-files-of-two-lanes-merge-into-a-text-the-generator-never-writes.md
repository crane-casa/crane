# Codegen: Generated files of two lanes merge into a text the generator never writes

**Date**: 2026-12-23
**Lesson**: Git merges generated files line by line like any other. When two branches changed the generator, the merged output can be clean, compile and still be neither branch's nor the generator's. Make the generated files again on the joined tree, first, before anything is tested there.

**What Happened**: One lane moved the cached children of a document into the node's rare data; another made the list of children an object that is kept with its node, and its generated table says in which field. Each generator was right for its own branch. In the joined tree the generated files had no conflict, and the table's two rows still said "in the interface's State": that was true on the second branch alone. The compiler stopped in the engine's code, in a line that neither lane had touched, and the first repair went there. The generator, run on the joined tree, wrote the field's name into the two rows, and the error was gone without that repair.

**Fix**:
1. On a joined tree: `zig build codegen -- --dest-root src/webidl/` first, commit what it changes, and only then the compile, the lints and the tests.
2. When a joined tree does not compile, `codegen-check` is asked before the code is read.

**Takeaway**: **The generator is the source. A merge joins sources; the output is made, not merged.**
