# Debugging: Time a passing run before chasing a loaded flake as a race

**Date**: 2026-12-19
**Lesson**: When a subtest fails only under load, first measure the margin it passes by. If that margin sits between two clocks Crane does not own, such as two server sleeps, the order is not Crane's to fix: the feature the subtest checks is missing.

**Why**: A flake that needs load looks like an ordering race in the engine, and a brief written from the symptom asks for the race to be placed and the order fixed. But a subtest can pass for a reason the test author never meant. Then loading the host can only move the margin, and no engine order will hold the pass.

**What Happened**: html/semantics/embedded-content/the-iframe-element/cross-site/iframe-loading-lazy-nested-cross-site.sub.html "Below-viewport iframes load lazily" failed once in 14 runs on a loaded host (GitHub #635). The file passed 100/100 under the Linux floor (2 CPUs and 8 spinners).

A probe copy of the file put a timeline into an always-failing extra subtest's message, so every run's numbers landed in the result stream. Each of 60 runs showed the same thing. The below-viewport iframe's navigation started 0.2-0.7 ms after the first animation frame: the lazy-load observer's step-19 task. That was 1,990 ms before the window's load event, because Crane's observer treated every rendered box as intersecting (lane ifr1's "rendered means load").

The subtest still passed, because the frame's onload came 11-18 ms after the window load. The outer page's async /common/slow.py (a 2 s sleep, started at parse) ended about 14 ms before the nested document's own slow.py (another 2 s sleep, started after the lazy navigation). Host load can swap the two sleeps' finish order. The spinner floor only slowed Crane, which widened the margin.

A sibling subtest that failed every run ("... nested in a cross-site frame loads lazily") was the same rule one level down, with no slow.py margin to hide it.

**Fix**: The fix was the missing feature, not a reorder. The lazy-load observer now asks the emulated layout whether the target's box is within Chrome's lazy-loading distance of the viewport. Window scrolling and scrollIntoView move the viewport, so the frame starts only after the load listener scrolls it near. Both subtests became deterministic, and the red test is deterministic too: a held route keeps the load event from firing while the test counts the far frame's requests.

To time a passing run:
1. Copy the file outside upstream WPT, keeping its markup, resources and entry tasks.
2. Record `performance.now()` at each event the assertion orders, the first animation frames, and the resource timing entries of the resources involved.
3. Put the timeline into an always-failing subtest's message, so every run, passing or failing, prints it.
4. Run it 50+ times and read the margin's distribution.

**Takeaway**: **Before placing a race, read the margin a passing run wins by: if two clocks outside the engine decide it, the subtest is testing a feature the engine lacks, and the flake is that gap showing.**
