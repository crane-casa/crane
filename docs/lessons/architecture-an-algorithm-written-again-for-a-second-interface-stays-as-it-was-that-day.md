# Architecture: An algorithm written again for a second interface stays as it was that day

**Date**: 2026-12-24
**Lesson**: Where a specification sends a second interface through the algorithm of a first one, the second one gets the state and the steps of the first, not a version of its own.

**Why**: The first version goes on being repaired - by every web platform test that somebody fixes, by every issue - and nobody who repairs it knows of the second. A test of the second fails for a reason that was found and fixed long ago, in another file.

**What Happened**: SVG 2 15.9 has one sentence about a drawing's scripts: they are processed as HTML's are, with `href` for `src`. Crane had a "prepare the script element" for them of 500 lines, written when the SVG script element was. HTML's own learned modules, `defer`, `async`, the style sheets that a script waits for, Trusted Types and the moves between documents after that. In the drawings a module never ran, a deferred script ran at once, `language="..."` kept a script from running that every browser runs, and the parser had a second way of blocking, which the first one's repairs did not reach. 14 files of web platform tests failed for it, 173 subtests in one of them (GitHub #1196).

**Fix**: The state and the callbacks of a script element are one generic type over the generated interface (`html.script_element_owner.Owner`), which each of the two impls makes for itself; script_execution.zig asks which kind it has in the two places where the text differs, the name of the source and HTML's obsolete attributes. Blink's ScriptLoader, Gecko's and WebKit's ScriptElement are the same: one class beside the elements, held by both. A generic of that kind takes the interface, not its `State`: the state has a field that is the generic's, and a type that asks for the other's size while that is being worked out is a dependency loop.

**Takeaway**: **When the specification says "as X does", look for X's steps and make them serve both; if the second one needs steps of its own, they are the two places that differ, asked by name.**
