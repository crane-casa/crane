# Workflow: Hiding an interface object needs the user's approval for that interface

**Date**: 2026-12-09
**Status** (2026-12-26, lane parse2; GitHub #145, #1605, #1617): still right, for members as for interfaces, and the user has said what a name goes for: nothing is behind it, or a real page goes wrong because of it. That another browser lacks it is no reason ("if we already have oscpu working why would we remove it?"). So before a name goes to the user, press it: call it, set it, fire its event, and say in one word what came. Of 51 names that no browser has on a computer, which had been put together by who has them, four did their work (`capture` of a file input, three values of a Touch) and stayed. Three interface objects are in the table since: GroupEffect, SequenceEffect and XSLTProcessor, each with the issue that brings it back when the feature is whole.
**Lesson**: Leaving an interface object off a global that its [Exposed] names, by any table, needs the user's explicit approval for that interface. Approving a group of interfaces at once is not enough.

**Why**: An interface object the IDL exposes is part of the platform's surface: idlharness and every test that names the interface read it, and taking it off a global costs passing subtests in each. The decision weighs "no browser exposes it" against what Crane implements, and the user makes it interface by interface, not by group.

**What Happened**: Lane exposure1 (#30, 285fdd40f, 2026-12-03) put 150 interfaces in src/webidl/codegen/interface_object_removals.zig. Its evidence was a probe of the shipping builds of Chrome, Firefox and Safari, and the trade (1,051 subtests) was approved as one group. Generation 243 (2026-12-09) counted 127 idlharness subtests lost to it. The same morning the user ruled "restore". Lane restore1 emptied the table and kept the mechanism and [LegacyNoInterfaceObject] (WebIDL 3.4.5). The table's doc comment now says an entry is added only with the user's explicit approval for that interface.

**Fix**:
1. Do not add an entry to interface_object_removals.zig, or to any table that takes an interface object off a global, on golden-rule-2 evidence alone.
2. Take the interface's name, the browsers' evidence and the subtests it costs to the integrator, who asks the user about that one interface.
3. [LegacyNoInterfaceObject] in the IDL is the spec, and it needs no entry and no approval.

**Takeaway**: **An interface object comes off a global only with the user's approval for that one interface. Browser evidence is what you bring to the user, and it is not the approval itself.**
