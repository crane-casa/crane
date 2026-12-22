# Performance: The browser you compare with runs with its field trials - read the flags it prints

**Date**: 2026-12-22
**Lesson**: A pinned Chrome starts V8 with flags its source has off, because its field trial configuration turns them on; `--js-flags=--print-flag-values` shows what it really runs with.

**Why**: Chrome for Testing applies the field trial testing configuration built into it. Features that say `FEATURE_DISABLED_BY_DEFAULT` in the source are then on, and the figures of every comparison are those of that configuration, not of the source one reads to explain them.

**What Happened**: `node.nodeType` in a loop over five kinds of elements took 254 instructions in Crane and 120 in Chrome 160, where a loop over one kind took 123 and 108. The callbacks, V8's builtins and the inline cache states were compared before the flags were. Chrome's renderer prints `--max-valid-polymorphic-map-count=10`, where V8's default is 4, and nine other values that differ from V8's own (`--turbolev` among them); with `--disable-field-trial-config` it prints the defaults. One flag was the whole difference.

**Fix**: `chrome --headless=new --js-flags=--print-flag-values --dump-dom data:text/html,x` prints every flag once per process: the first print is V8's defaults and the renderer's the ones in force. Compare the two before looking for a difference in code, and write down which flags the reference browser had.

**Takeaway**: **When the same V8 code costs more in Crane, compare the flags of the two running processes first. What the other browser's source says is its default is not what its binary runs with.**
