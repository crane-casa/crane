# Architecture: Re-derive each dimension of a key from today's invariants

**Date**: 2026-12-20
**Lesson**: A key built from several parts keeps every part long after the reason for it is gone, and a part nothing needs any more can still cost memory without bound. Before you cache, optimize or fix a key, check each of its dimensions against the invariants the code has TODAY.

**Why**: The private keys of a [SameObject] attribute's edges were named per attribute AND per realm (`crane:SameObject:<attribute>@<realm id>`) and made with `v8::Private::ForApi`. ForApi registers each name in the isolate's API private-symbol table, which V8 never prunes: V8's own header says such symbols "are never collected, so they should only be used for statically fixed properties". The realm came from 75631e95f (2026-09-26), when a non-node child got a wrapper in each realm that read it, so one key per attribute let one realm's read cut the edge to another realm's child. The next day 0ee63b7a2 made every platform object's wrapper come from its relevant realm, whatever realm reads it. From then on an owner's wrapper was linked to the same child wrapper from every realm, and the realm in the key protected nothing, except the rare child whose relevant realm has ended.

**What Happened**: For three months each realm that read a [SameObject] attribute left two registry entries per attribute, about 80 bytes each. A test that made and ended 1,000 realms, each reading classList, style and signal, grew V8's used heap by 489 KB after full collections (488-489 B a realm); 1,000 realms that read none grew it by 108-216 B (GitHub #673). In between, lane gebn1 (#620) optimized the read and cached the per-realm keys. It also added a 4,096-pair cap, a realm-end hook that dropped the cache, and tests for both. All of that machinery served a dimension no invariant needed. Crane's own handles went at the realm's end; V8's registry entries never did.

**Fix**:
1. Lane sop673 made one key pair per attribute per isolate: ForApi with fixed names, bounded by the IDL. The rare case that does need two children (an element whose realm ended, read from two live realms) keeps them in the VALUE, as an array with one child per creation context. Gecko does the same: it stores the per-caller value in the Xray expando's slot of the same index, never under a different key.
2. With the realm gone from the key, the realm-end hook, the cap and the cap's test API went too.
3. The test that pins it reads V8's used heap after full collections over 1,000 realms, against a control that does the same work with plain reads.

**Takeaway**: **Name each part of a key and the invariant that needs it today; a part no invariant needs is a leak or a cost, not a safety margin - and a name passed to Private::ForApi must come from a fixed set.**
