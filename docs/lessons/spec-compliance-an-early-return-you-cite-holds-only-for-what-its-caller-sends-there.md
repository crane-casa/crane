# Spec Compliance: An early return you cite holds only for what its caller sends there

**Date**: 2026-12-22
**Lesson**: A function of another engine that answers "nothing to do" says what it says of the cases its callers send it. Before citing it for a case of your own, read who calls it and how that case is named there.

**Why**: Browsers sort their changes into kinds before the code that acts on them sees one. The kind's name reads like the whole case and is often a part of it.

**What Happened**: Crane's `:empty` counted every Text child, also one with no characters, against the specification and all three browsers (GitHub #850). Its style invalidation said why a change of a text's data need not be asked about: "WebKit's ChildChangeInvalidation::emptyStateMayChange returns false for TextChanged". It does. But `CharacterData::makeChildChange` names a change TextChanged only where there was data before and there is data after; the first data of a text is TextInserted there, and the loss of all of it is TextRemoved, and both are asked about. The comment read as proof that the wrong answer of the matcher was WebKit's too, and it kept both.

**Fix**: Read one level up. For an early return: list the values its argument can have, find where each is made, and write the case down with the condition under which it is made. Then hold the claim against the simplest page that would show it, in this case `p.append('')` and `p.matches(':empty')`.

**Takeaway**: **Cite an engine's early return together with the condition its caller sends the case under, or it proves something the engine never said.**
