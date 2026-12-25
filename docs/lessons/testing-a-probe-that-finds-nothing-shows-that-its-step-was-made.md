# Testing: A probe that finds nothing shows that its step was made

**Date**: 2026-12-24
**Lesson**: When a probe of a browser answers "nothing happened", print something that only the step itself could have changed; without it the answer may be that the key never did anything.

**Why**: A key that a client sends over CDP or BiDi goes through less than one from a keyboard. Chrome has no editing command for `Control+Z` and for the arrows unless the client sends `commands` or a key code with them, and Firefox does nothing for a plain arrow or a plain PageDown in a contenteditable under BiDi. The page hears `keydown` all the same, so the probe looks right.

**What Happened**: GitHub #1137 asked what an undo scrolls. The first probe pressed `Control+Z` with the edit out of view and printed `scrollY`: 0 in both browsers, "an undo scrolls nothing". The same probe said that ArrowLeft scrolls nothing, which is false: neither key had done anything. The second probe printed the text of the field before and after (`abcX -> abc`), sent the command with the key, and then the answer was evidence. It happened to be the same one.

**Fix**: Print the state that the step must change beside the one that the question is about:

```python
had = value(b, "field.value"); undo(b)
print(had, '->', value(b, "field.value"), '| page', value(b, "scrollY"))
```

Where the step did nothing, send it another way (CDP: `commands: ["undo"]`, `windowsVirtualKeyCode`) or call the row unknown.

**Takeaway**: **"Nothing happened" is an answer only beside a proof that the step took effect. A row without that proof is not evidence, and no ruling and no comment may rest on it.**
