# Debugging: Ask the compiler who reaches a function

**Date**: 2026-12-27
**Lesson**: A program that does not link because something in it reaches code it has not got is asked with a `@compileError` in that code and `-freference-trace`.

**Why**: The inline tests of `src/dom` are a program without V8. One new call from a file that they reach into the style engine, five modules away, brings in every wrapper, and the linker answers with 696 undefined `v8_` symbols, each "referenced by test": the last step of the way, or none in a stripped build, never the way itself.

**What Happened**: A page's fonts asked the style engine for its `@font-feature-values` rules. A sheet that a test let go told the fonts, those looked at their features, and the test of a sheet's own code had an engine. Three guesses at the cause, each with a build and a link of a quarter of an hour, were wrong.

**Fix**: In a mirror or a tree of its own, not to be committed:

1. Put `if (true) @compileError("reached");` first in a function that all of the unwanted code goes through (`wrapInstanceAsV8Object` for the engine).
2. `zig build test-launch -j2 -Dspec=dom -freference-trace=60 '-Dtest-filter=canvas_*'`. The compiler stops at the analysis, in two minutes and without a link, and prints who refers to the function, from there up to the test that begins it.
3. Cut the way where the two parts meet, with a hook that its owner installs (`src/dom/style/hooks.zig` has several for this reason).

A program that links the engine prints the same error for a good reason: only the program that must not reach it counts.

**Takeaway**: **The linker knows that something is reached, the compiler knows how: make the function an error and read the reference trace.**
