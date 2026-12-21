# Architecture: An owner-installed offset reads a field, only for a node reached through the tree

**Date**: 2026-12-20
**Lesson**: A hot reader in src/dom can reach a field another impl keeps without a hook call: each owner installs, once at process start, the comptime offset of what it keeps in its OWN generated State, and src/dom composes the offsets. The read skips the checks the hook made - the slab stamp, the ancestry lookup, the live bit - so it is only for a node the reader reached through the tree, or just read through the checked hook, never for a pointer held from elsewhere.

**Why**: The impls boundary keeps an impl's types to itself, so src/dom reached an element's data through Element's `element_data.of` hook: an indirect call into runtime.OwnState.get, which reads the slot's stamp, finds the level through the vtable's ancestry and tests the live bit. Those are the net for an Instance pointer that may be freed or of another type. A node linked into a tree is neither: it is registered and live (a teardown releases a tree only once nothing holds a node of it). The selector matcher paid the net on every element it visited, about 35 instructions an element: 700 of a 4,000-instruction closest() and 10 M of a documentation page's restyle (GitHub #672).

**What Happened**: Lane sel667 ([ruling sel667-1] B1a) gave `dom.element_data.ofNode(node)`. Every element's one State block nests Element.State, which nests Node.State as `base` (runtime.field_merger: only Node omits its base). So the ElementData sits at a fixed distance from the NodeBase in every element type. Node installs its NodeBase's offset in Node.State (instance_bridge), and Element installs its ElementData's and its `base`'s offsets in Element.State (element_data). Neither impl names the other's types, and src/dom never casts a State. Debug builds check every read against the checked hook: the same data, name record and scope. The node must also be registered, which is the precondition's test.

**Fix**:
1. Each owner computes `@offsetOf` over its own State and InternalState and installs the result through its existing installHooks call.
2. The reader composes the offsets. It reads nothing else of the impls.
3. The reader's doc comment names its precondition: a node reached through the tree, or just read through the checked hook. Never a pointer held across script or kept in a table.
4. Debug builds compare every read with the checked hook's answer. `zig build check-impls-boundary` and lint-impls pass with no baseline change.

**Takeaway**: **Read another owner's field by the offsets each owner installs for its own State, and only for a node reached through the tree: the checks you skip are the net for pointers held from elsewhere.**
