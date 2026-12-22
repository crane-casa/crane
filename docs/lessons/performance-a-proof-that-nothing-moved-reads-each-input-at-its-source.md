# Performance: A proof that nothing moved reads each input at its source, and is asked only where it is likely to hold

**Date**: 2026-12-22
**Lesson**: To answer a repeated read without its full preparation, keep where each input lives and what it was, and compare them all at the next read. That costs little more than reading one "dirty" flag, and no writer can forget to report. Ask only in the caller that repeats itself.

**Why**: A style read first makes sure of the active sheets, the media values, the animations, the focused element and more: about 2,500 instructions, nearly always to learn that nothing moved. The browsers keep a flag that every writer sets. Several of Crane's inputs have writers outside the DOM (the platform's preferences, the host's overrides, the scripting flag, the quirks mode), so each would be one more writer to remember.

**What Happened**: Lane bst598 (GitHub #598) made `dom.style.engine.provenRead`: the last full read's stamp, the addresses of the inputs outside the document with their values (`read_environment.zig`), and a table of the elements it proved. A read of a kept computed style went from 5,254 to 3,551 instructions on Linux; Chrome 160 takes 5,617.
- The first version asked the question for every style read. Layout and innerText read many elements once each, so the answer was nearly always no, and the walks paid 1 to 3 percent for asking.
- An address outside the document needs a reason to be alive. The head of `read_environment.zig` names, for each one, what keeps it, and `holds` compares the tab before it reads through it. A test reads a style after the tab's state is freed.
- The environment has to be taken before the read prepares, not after: what changes in between would be in the record and not in the styles.

**Fix**:
1. List every input the full path reads, from its code, and where each one lives. An input you cannot place is a reason not to answer.
2. In Debug builds answer in full as well and compare, at every hit, and fail with the name of the input that moved.
3. Ask in the entry point of the caller that repeats (`scriptStyle`), never in the shared one.
4. Make the record at the first read that found everything cached, so that a page that reads each style once pays nothing and holds nothing.

**Takeaway**: **A proof that compares inputs at their source cannot go stale through a forgotten writer; asked where answers do not repeat, it is pure cost.**
