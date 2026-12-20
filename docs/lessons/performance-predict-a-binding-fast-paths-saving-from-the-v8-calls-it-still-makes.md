# Performance: Predict a binding fast path's saving from the V8 calls it still makes

**Date**: 2026-12-18
**Lesson**: A prediction counted from what a change removes is too high: price each V8 API call the new path still makes, because calls that look like a field read are generic lookups.

**Why**: The V8 embedder API is not inlined, and several calls that read like a load are full runtime paths. `Object::GetPrivate` goes through `Object::Get` and a `LookupIterator`. `Context::GetAlignedPointerFromEmbedderData(index, tag)` is the checked, out-of-line read. Every `Global` the binding makes on a read is a `GlobalizeReference`, and later a `DisposeGlobal`. A prediction that subtracts the removed work from today's total assumes whatever replaces it costs nearly nothing.

**What Happened**: Lane gebn1, GitHub #620. Every read of a [SameObject] attribute (`controller.signal`, `el.classList`, `el.dataset`, `el.style`) drew its two edges again. Each read formatted both private keys, made their strings, looked them up in the isolate's private-symbol registry and set both properties. A branch-stack profile put that at about 5,000 of the ~5,600 instructions of a `signal` read on linux-2. The fix kept each realm's keys made once and wrote an edge only when it was not already in place. From the profile I predicted a read of about 700. The two-point count measured about 3,000 (5,491 / 5,656 down to 3,084 / 2,965). The saving was real (about 2,600, -46%), but it was half the prediction. A branch-stack profile of the fixed read showed what was left:
- The "already in place" check is two `GetPrivate` calls, one per direction, at about 385 instructions each through the `LookupIterator`.
- `CraneContextIdOf`'s checked embedder-data read of the realm id costs about 135.
- The new path's own handles, hash and map lookup cost about 340.
- The [SameObject] getter path globalizes and disposes the `this` handle and the child value on every read. That cost was there before and is still there.

Both directions must be checked because one child can have many owners: `MutationRecord.target`, `IDBIndex.objectStore`. So the check cannot be halved without changing which owner a child keeps.

**Fix**: Before predicting a fast path's figure:
1. Write down every V8 API call the NEW path makes on its common case, including the check that replaces the removed work.
2. Price each from a branch-stack profile of an existing row that already makes it (`tmp/gebn1/lbr.sh` style: `perf record -j any,u`, ranges resolved with `nm`). Do not price it from the call's name.
3. Add the binding path's own per-read handles (a `Global` made and disposed is about 60-70 instructions with its tracking).
4. Report the prediction as "removed X, adds Y" and measure both with a two-point count.

The memcpy and memset lines in a branch-stack attribution of a micro row can be page setup (the parser) spread per op. Check their callers with `-j call,u` before counting them against the read.

**Takeaway**: **Price the calls a fast path still makes, not only the ones it removes. `GetPrivate`, the checked embedder-data read and every per-read `Global` are lookups and allocations, each costing hundreds of instructions, not field reads.** For #621's lean binding path, start from the ~1,400 of the edge check and the per-read Globals that a [SameObject] read still pays.
