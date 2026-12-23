# Architecture: A getter that begins to copy is a leak in every native caller

**Date**: 2026-12-22
**Lesson**: When a string getter's answer changes from borrowed to owned, the binding frees it and nobody else does: read every native caller of `get_<name>` in the same change.

**Why**: `runtime.DOMString` says at run time whether its bytes are the caller's to free (`.owned`) or not (`.interned`). So a caller that never frees compiles, and is right for as long as the getter happens to answer a constant.

**What Happened**: `Document.get_compatMode` answered one of two constants. GitHub #621 gave the attribute one reader for script and for native callers, and that one answers as every string getter does, with a copy. The binding frees what a getter returns; a style sheet's load (src/html/style_sheet_loading.zig) had read the mode with no `deinit`, and leaked eleven bytes for each `<link>`. The directory's leak check named it, in a test about something else.

**Fix**: `var mode = try ...get_compatMode(document); defer mode.deinit(allocator);`, whatever the getter answers today. `grep -rn "get_<name>(" src` before the change, not after the leak.

**Takeaway**: **Free what a string getter answers even when it is a constant; before a getter's ownership changes, read its native callers.**
