# Workflow: A red that stands on a commit that does not compile shows nothing

**Date**: 2026-12-22
**Lesson**: A branch is judged by its reds one commit at a time, and a red can only fail by name on a tree that compiles. A compile error in a product commit, corrected some commits later, takes every red between the two with it, and nobody notices while only the tip is built.

**Why**: The tip compiles, its tests pass, and the commits below it are never built until somebody runs a red. The correction usually comes as "make it compile" at the end of a batch, far from the line that broke it.

**What Happened**: Lane str652's fifth step (GitHub #652) compared an optional with an integer in a comptime check. The commit after it corrected nothing, the red commits that followed stood on it, and the fix was folded into a commit about something else four commits up. Three of the branch's reds, run hours later, ended in "expected type '?usize', found '?u8'" in place of a failing assertion, after forty minutes in the pool's line each.

**Fix**: before a red is committed, compile the commit it stands on (`zig build crane-check`, and the red's own test program). Put a correction into the commit it corrects while the branch is still the lane's own. When the branch is already frozen, run the red on a scratch commit that is the red commit and the one corrected line, and say so beside the log, with both ids.

**Takeaway**: **A red is evidence only if it fails for the reason its message names: build every commit a red stands on, not only the tip.**
