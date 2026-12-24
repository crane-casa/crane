# Architecture: A number that moves less often tells its readers less

**Date**: 2026-12-23
**Lesson**: Before a version, a serial or an epoch is kept where it used to move, list everybody who compares it and ask what else its move told them.

**Why**: A number that moves for any change stands for all of them. Its readers come later, each for one of the things that it happens to say, and none of them writes down which.

**What Happened**: An element's style keeps its serial when only custom properties of it changed, so that what is below it is not resolved again (GitHub #1043). Two readers had taken the move for more. The rules kept from an element's last match (`KeptMatch`) were good while the parent's serial stood: with `outer.style.setProperty('--k', '1')` it stood, and an `@container style(--k: 1)` around a rule had changed what matches. And below an element that has the property itself, a rule that asks a container by its name was not asked again at all. The first was found by an older test in a Debug build, which matches in full beside the kept rules; the second by asking what the first one was an instance of.

**Fix**: The names that style queries ask for are known when a sheet is compiled (`css.container_queries.Compiled.asked`), and a change of one of them moves the serial as before (`engine.containersAskFor`). WebKit has the same exception (`customPropertyNamesInStyleContainerQueries`).

**Takeaway**: **When you keep a number still, go through its readers, not through its writers. A Debug build that does the work beside the short way finds the reader you missed.**
