# Architecture: A protocol accessor a V8-free test binary links must not reach the engine

**Date**: 2026-12-21
**Lesson**: Some of the V8 adapter's Zig is linked by test executables that link no V8. The src/dom module's tests are one: they reach the adapter through engine.hostStateOf. A function those binaries reach must stay pure Zig. If it calls into V8, even one `ffi` call deep, the link fails with undefined symbols. So put a lock-free or V8-backed fast path only in code that V8 alone reaches, and treat the src-dom link as the check.

**Why**: Zig compiles only what is referenced. The adapter's `protocol_agents.recordOf` says so in its comment: "Pure Zig - no V8 call - so code an executable without V8 reaches ... still links". The accessors beside it (realmsOf, preparedScriptsOf, deferredTeardownOf and the rest) carry no such comment, but they sit on the same path. `fastRecordOf` reads the isolate's storage through `v8_Isolate_GetCurrent` and `v8_Isolate_GetData`. Routed through it, the accessors pulled those symbols into src-dom's link.

**What Happened**: Lane evt657 (GitHub #665) made those accessors lock-free on the agent's thread through `fastRecordOf`, to take the registry's lock off every listener call. The tests-v8 runs passed, and the release counts dropped. The lane's first native gate then failed at `zig build test` on src-dom: `undefined symbol: v8_Isolate_GetCurrent` and `v8_Isolate_GetData`, referenced by `protocol_agents.fastRecordOf` and `isolate_templates.getTemplateStorage`. Every targeted run had been `-Dspec=v8`, so nothing had linked src-dom before the full gate.

**Fix**:
1. Keep the shared accessors pure Zig and locked.
2. Read the record on the isolate only where V8 alone reaches: a callback's refusal (`protocol_realms.frameRunState` through `windowRealmsOf`), its clean up's prepared-script check, and functionRealm (the record's context entries). Where the one call into V8 already holds the record, use that record.
3. Before a full gate, run `zig build test-launch -Dspec=dom` beside the targeted suite whenever a change touches an adapter file that src-dom links.

**Takeaway**: **A fast path that calls into V8 belongs only in code V8 alone reaches; an accessor the V8-free src-dom tests link stays pure Zig, and their link is the check - run it before the gate.**
