# Architecture: Look up what elements share, and compute what each has over it

**Date**: 2026-12-24
**Lesson**: A cache that nobody hits may have the right key for the wrong thing: take out of the key what each user has for itself, keep what the rest comes to, and do the last small step for each.

**Why**: A key made of everything that goes into a result is correct, and one small part that is each user's own makes every key another one. The cache then costs an entry for each and serves none, and the counters say "miss", not which part missed.

**What Happened**: The style engine keeps styles by the declarations that matched. Two hundred and fifty cards with `style="order: 17"`, one number each, had a cascade of some forty declarations each, for one that was their own: a theme switch took 88 million instructions, Chrome 27 (GitHub #1084). And each declaration with a `var()` was substituted, tokenized and parsed for every element that it matched, where the outcome hangs on the texts of the variables that it names and on nothing else of the element (GitHub #1066).

**Fix**: The style that the rules make by themselves is looked up under the key of the rules, and what the style attribute declares is computed over a copy of it (`engine.styleOver`, `css.cascade.declareOver`): the cascade's order says that nothing comes after a style attribute but what is important, so it is the last step for everything it may stand for, and the rest is refused by name (`standsOver`). A value with `var()` keeps what came out for the texts that it was given last (`Pending.kept`). WebKit has both halves in places: it looks up a style without an element's SVG presentation attributes, and keeps the last substitution of a value. Debug builds compute everything the long way beside each and compare.

**Takeaway**: **When a cache misses, ask which part of the key is the same for all who miss. What is one user's own belongs after the lookup, not in the key.**
