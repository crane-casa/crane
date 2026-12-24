# Architecture: A shortcut placed before the step that applies an extended attribute has to know every type that step meets

**Date**: 2026-12-23
**Lesson**: A faster conversion that runs before the general one takes over the general one's special cases, for every shape of argument the IDL has:
required, optional, nullable, an arm of a union.

**Why**: The general path applied `[LegacyNullToEmptyString]` to the value itself, before it asked for a type, so it could forget no type. A fast
path is written by type, and a type that it does not name falls through to the next shortcut, which knows nothing of the attribute.

**What Happened**: The text that ToString makes of an argument is read in place (GitHub #829). The step before it answered a null for a text and
for a nullable text, and not for an optional one, whose Zig type is `webidl.Opt(DOMString)`. `style.setProperty('color', 'red', null)` gave the
priority "null" and set nothing, and `window.open(url, '', null)` opened a popup. The whole IDL has these two; the tests had a null for a required
argument and for a setter. The joined WPT comparison found it.

**Fix**: The answer to a null is asked of the same predicate that the shortcut is (`isText`, which knows all three wrappers), so a type that gets the
one gets the other. The test has a row for each kind of place, listed from the generated masks (`grep legacy_null_to_empty src/webidl/interfaces`),
not from memory.

**Takeaway**: **When you put a shortcut in front of a conversion, list from the generated tables which extended attributes reach it and in which
kinds of place, and test one of each. Let one predicate decide both what the shortcut takes and what it must have answered first.**
