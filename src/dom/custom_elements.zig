//! Custom-element steps with no IDL member, installed by their owners.
//! lint-impls: hook for Element, HTMLElement, Document, ShadowRoot, CustomElementRegistry, ElementInternals, CustomStateSet, ValidityState
const runtime = @import("runtime");
const engine = @import("engine");
const ShadowRootInit = @import("dictionaries").ShadowRootInit;
pub const ValidityFlags = @import("dictionaries").ValidityStateFlags;
pub const ValidationState = enum { inapplicable, valid, invalid };
const core = @import("html_core");
const node_holds = @import("node_holds.zig");
const instance_bridge = @import("instance_bridge.zig");
const attribute_values = @import("attribute_values.zig");
const NodeBase = @import("node_base.zig").NodeBase;
const infra = @import("infra");
const invariant = @import("invariant");
const Hook = @import("hook.zig").Hook;

pub const State = core.custom_element_reaction.State;
pub const Definition = core.custom_element_definition.Definition(runtime, engine);
pub const Reaction = core.custom_element_reaction.Reaction(runtime, engine);
pub const CallbackType = core.custom_element_reaction.CallbackType;
pub const CallbackArgs = Reaction.CallbackArgs;
fn realmIsLive(realm: runtime.Context) bool {
    return realm.hasEngine();
}
const Returns = core.custom_element_returns.PendingReturns(runtime.Context, engine.Owned);
pub const AgentState = core.custom_element_agent.AgentState(*runtime.Instance, runtime.Context, Reaction, *Definition, QueuedElement, Waiting, Returns, realmIsLive);

/// What a custom element reaction record holds of its element: one counted
/// reference (node_holds.CountedRef), which keeps the node. Its wrapper - a
/// custom element's is the object its class made, and no other could take its
/// place - and those of its trees a collection keeps while the record is there,
/// by asking the agent what waits (`Waiting`). WebKit keeps a queued element
/// with `Vector<Ref<Element>, 4> m_elements` (CustomElementQueue, dom/
/// CustomElementReactionQueue.h) and its wrapper through
/// isInCustomElementReactionQueue, which JSNodeOwner::isReachableFromOpaqueRoots
/// reads for a disconnected node (bindings/js/JSNodeCustom.cpp); Blink's
/// collector traces the reaction stack (CustomElementReactionStack::Trace). A
/// handle of the wrapper's own, made and freed for each queued element, was 900
/// instructions of the reaction (lane ins653).
///
/// Chainless and copied by value: every record lets go before anything can
/// free its element - at its agent's quiescence, its cancellation
/// (Element.deinitOwn, before Node.deinit frees the NodeBase), its realm's
/// end (clearRealm runs before the realm's instances are destroyed) or the
/// agent's (releasePending, before its engine goes) - and CountedRef forgets a
/// node whose teardown began.
pub const QueuedElement = struct {
    counted: node_holds.CountedRef = .{},
    element: *runtime.Instance,

    /// Runs no script (AgentState.enqueue's `acquire` contract).
    pub fn take(element: *runtime.Instance) QueuedElement {
        var held: QueuedElement = .{ .element = element };
        held.counted.take(element, instance_bridge.getNodeBase(@ptrCast(element)));
        return held;
    }

    /// Let go, exactly once.
    pub fn release(self: QueuedElement) void {
        var counted = self.counted;
        counted.release(self.element);
    }
};

/// What a collection has to know of an agent's queued reactions, while there
/// are any: a stack root (runtime.gc.StackRoot), on the agent's queue from the
/// first record to the last one's end. It keeps the wrapper of each queued
/// element, with its trees', and the functions of each waiting reaction's
/// definition, whose registry may have no other keeper left. A node whose
/// wrapper script never changed is not kept in a scavenge, and needs none: the
/// next read makes it one.
pub const Waiting = struct {
    /// Set by `begin`: what only holds an agent's state - html_core's own tests, with no engine - names no tracer.
    root: runtime.gc.StackRoot = undefined,
    queue: ?*runtime.gc.DeferredTeardown = null,
    /// What a direct writer owes, from its change to its exit, between which nothing collects (`OwedChange`).
    owed: ?OwedChange = null,
    /// The changes whose reactions are being invoked, the innermost first, each a stack root of its own.
    invoking: ?*OwedChange.Kept = null,

    /// An agent with no queue (an engine-less test's) has no collector to ask.
    pub fn begin(self: *Waiting, element: *runtime.Instance) void {
        invariant.assert(self.queue == null, @src());
        const queue = @import("refcount_teardown.zig").queueOf(element) orelse return;
        self.root = .{ .trace = trace };
        queue.pushStackRoot(&self.root);
        self.queue = queue;
    }

    pub fn end(self: *Waiting) void {
        const queue = self.queue orelse return;
        queue.removeStackRoot(&self.root);
        self.queue = null;
    }

    /// `realm` ends, and what is of it goes, under a callback of its own that took its page away too (AgentState.clearRealm).
    pub fn clearRealm(self: *Waiting, realm: runtime.Context) void {
        var current = self.invoking;
        while (current) |kept| : (current = kept.outer) {
            const change = kept.change orelse continue;
            if (change.node.instance().ctx == realm) kept.change = null;
        }
    }

    /// In a collection's atomic pause: read-only, no allocation, no lock.
    fn trace(root: *runtime.gc.StackRoot, tracer: *engine.Tracer) void {
        const self: *Waiting = @fieldParentPtr("root", root);
        const state: *AgentState = @alignCast(@fieldParentPtr("waiting", self));
        var current = state.records;
        while (current) |record| : (current = record.next) {
            if (record.cancelled) continue;
            if (record.root) |held| if (held.counted.base) |node| @import("wrapper_tracing.zig").traceHeld(node, tracer);
            record.reactions.forEach(tracer, traceReaction);
        }
    }

    fn traceReaction(tracer: *engine.Tracer, reaction: *const Reaction) void {
        reaction.definition.trace(tracer);
    }
};

/// An attribute's change that a direct writer made of a custom element whose definition observes it, and so the reaction it
/// owes the element: the writer's exit invokes it (`oweReaction`), once nothing of the write is on the stack and before the
/// call returns to script. It takes no place in the element's reaction queue, which is empty (`owesAtOnce`), and no copy of
/// the texts. The queue, the copies and what kept both were 2,000 of the 5,600 instructions of a change of an observed
/// attribute (GitHub #880).
///
/// Blink has no copy to make either: the queue of its CustomElementReactionStack holds a CustomElementReaction with three
/// AtomicStrings (core/html/custom/custom_element_reaction.h), and WebKit's a CustomElementReactionQueueItem with an
/// AttributeChangedPayload (dom/CustomElementReactionQueue.cpp); both queue it, and invoke the queue when the scope ends.
pub const OwedChange = struct {
    node: *NodeBase,
    /// BORROWED from the element, which has it for as long as it lives.
    definition: *Definition,
    /// The definition's own text of the attribute's local name.
    local_name: []const u8,
    browser: *runtime.BrowserScope,
    /// The change's own reference to each, `no_value` for null.
    old_value: attribute_values.ValueId,
    new_value: attribute_values.ValueId,

    const no_value = attribute_values.ValueId.none;

    pub fn oldValue(self: *const OwedChange) ?[]const u8 {
        return self.textOf(self.old_value);
    }

    pub fn newValue(self: *const OwedChange) ?[]const u8 {
        return self.textOf(self.new_value);
    }

    fn textOf(self: *const OwedChange, value: attribute_values.ValueId) ?[]const u8 {
        return if (value == no_value) null else attribute_values.bytesIn(attribute_values.tableOf(self.browser), value);
    }

    pub fn release(self: *const OwedChange) void {
        inline for (.{ self.old_value, self.new_value }) |value| if (value != no_value) attribute_values.release(self.browser, value);
    }

    /// What a collection keeps while the reaction is invoked, as `Waiting` for one in a queue: the element's wrapper and the
    /// definition's functions, by a stack root in the frame of the writer's exit, which script may enter again.
    pub const Kept = struct {
        root: runtime.gc.StackRoot = .{ .trace = trace },
        /// Null once the element's realm ended (`Waiting.clearRealm`).
        change: ?*const OwedChange,
        outer: ?*Kept = null,

        pub fn begin(self: *Kept, waiting: *Waiting, queue: *runtime.gc.DeferredTeardown) void {
            self.outer = waiting.invoking;
            waiting.invoking = self;
            queue.pushStackRoot(&self.root);
        }

        pub fn end(self: *Kept, waiting: *Waiting, queue: *runtime.gc.DeferredTeardown) void {
            queue.removeStackRoot(&self.root);
            waiting.invoking = self.outer;
        }

        /// In a collection's atomic pause: read-only, no allocation, no lock.
        fn trace(root: *runtime.gc.StackRoot, tracer: *engine.Tracer) void {
            const self: *Kept = @fieldParentPtr("root", root);
            const change = self.change orelse return;
            @import("wrapper_tracing.zig").traceHeld(change.node, tracer);
            change.definition.trace(tracer);
        }
    };
};

/// The state whose stack has the scopes `scopes` (runtime.ContextData.reaction_scopes).
pub fn stateOfScopes(scopes: *infra.ReactionScopes) *AgentState {
    const queues: *@FieldType(AgentState, "queues") = @alignCast(@fieldParentPtr("scopes", scopes));
    return @alignCast(@fieldParentPtr("queues", queues));
}

/// An element an upgrade constructs, held for script across the construction:
/// refcount design 2.4's GCReachableRef in shadow mode (lane refcount5, step
/// 5e). One counted reference (node_holds.CountedRef), as WebKit's
/// JSCustomElementInterface keeps the element: `Vector<RefPtr<Element>, 1>
/// m_constructionStack`. And a stack root for its wrapper and its trees', as a
/// queued element's record has one (`Waiting`), which an upgrade nobody queued
/// has not. An element script never saw has no wrapper, and gets none for it:
/// the object that its class makes is its first (GitHub #951).
///
/// In the upgrade's frame, from `take` to `release`.
pub const ElementHold = struct {
    root: runtime.gc.StackRoot = .{ .trace = trace },
    queue: ?*runtime.gc.DeferredTeardown = null,
    counted: node_holds.CountedRef = .{},
    element: *runtime.Instance,

    /// Runs no script.
    pub fn take(self: *ElementHold, element: *runtime.Instance) void {
        self.* = .{ .element = element };
        self.counted.take(element, instance_bridge.getNodeBase(@ptrCast(element)));
        // An agent with no queue (an engine-less test's) has no collector to ask.
        const queue = @import("refcount_teardown.zig").queueOf(element) orelse return;
        queue.pushStackRoot(&self.root);
        self.queue = queue;
    }

    /// Let go, exactly once: the wrapper first, then the counted reference.
    pub fn release(self: *ElementHold) void {
        if (self.queue) |queue| queue.removeStackRoot(&self.root);
        self.counted.release(self.element);
    }

    /// In a collection's atomic pause: read-only, no allocation, no lock.
    fn trace(root: *runtime.gc.StackRoot, tracer: *engine.Tracer) void {
        const self: *ElementHold = @fieldParentPtr("root", root);
        const node = self.counted.base orelse return;
        // Its realm ended under the construction, and took it.
        if (runtime.SlabAllocator.generationOf(self.element) != self.counted.generation or runtime.instance_lifecycle.isCleanupStarted(self.element)) return;
        @import("wrapper_tracing.zig").traceHeld(node, tracer);
    }
};

pub const ElementData = struct {
    state: State,
    definition: ?*Definition,
    is_value: ?[]const u8,
};
pub const ElementSteps = struct {
    get: *const fn (*runtime.Instance) ?ElementData,
    initialize: *const fn (*runtime.Instance, ?[]const u8, ?[]const u8, State) anyerror!void,
    set_state: *const fn (*runtime.Instance, State) void,
    set_definition: *const fn (*runtime.Instance, ?*Definition) void,
    shadow_root_of: *const fn (*runtime.Instance) ?*runtime.Instance,
    mark_enqueued: *const fn (*runtime.Instance) void,
    set_registry: *const fn (*runtime.Instance, ?*runtime.Instance) anyerror!void,
    attach_shadow: *const fn (*runtime.Instance, ShadowRootInit, ?*runtime.Instance) anyerror!*runtime.Instance,
    /// A closed user-agent shadow root on any element (DOM "attach a shadow
    /// root" steps 4-14 without script's checks; dom.svg_use_shadow).
    attach_user_agent_shadow: *const fn (*runtime.Instance) anyerror!*runtime.Instance,
};
pub const RegistrySelection = union(enum) { default, explicit: ?*runtime.Instance };
/// A platform object kept by a native pointer that an engine edge keeps
/// alive: its slab generation and its realm beside it, so that a lost edge -
/// a replaced wrapper, a teardown order - reads as gone (`get` answers null)
/// rather than as a freed or reissued object. The shape of
/// CustomElementRegistry's ScopedDocument.isLive; the docs' Instance contract
/// ("keep that realm's Context beside it and check it before every
/// dereference").
pub const KeptInstance = struct {
    instance: *runtime.Instance,
    generation: u64,
    realm: runtime.Context,

    pub fn of(instance: *runtime.Instance) KeptInstance {
        return .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance), .realm = instance.ctx };
    }

    /// The instance while it is the one kept: not freed (its slot's
    /// generation moved on), not torn down, and its realm not ended. A
    /// context that never had an engine (native parsing, engine-free tests)
    /// has no realm to end; a retired realm keeps its agent (Node.zig's
    /// storage rule draws the same line).
    pub fn get(self: KeptInstance) ?*runtime.Instance {
        if (runtime.SlabAllocator.generationOf(self.instance) != self.generation) return null;
        if (runtime.instance_lifecycle.isCleanedUp(self.instance)) return null;
        if (!self.realm.hasEngine() and self.realm.agent != null) return null;
        return self.instance;
    }
};

/// A native association plus, where nothing else keeps the registry, an
/// engine-traced edge - never a persistent root. A document/element can
/// outlive its browsing context; defaultView is not its registry. Blink's
/// Document/ElementRareData/ShadowRoot trace the same edge. Read it with
/// `get`: a registry whose keeper went reads null (CE2-M2).
pub const RegistryAssociation = struct {
    kept: ?KeptInstance = null,
    traced: bool = false,

    /// A shadow root's association (CE2-S2); an element keeps a
    /// `RegistryPlace` instead, and this association, in its rare data, only
    /// for a registry the place cannot name. DOM gives a node
    /// a global registry only as its node document's own (flatten element
    /// creation options 3.2.3, importNode 3, clone a single node 2.3, adopt
    /// 3.3.2.4, attachShadow), and the document's association keeps that
    /// registry: such a node draws no edge of its own - one per created
    /// element was a Global waiting in the wrapper cache for every unwrapped
    /// one, or a private property on every wrapped one. Only a registry the
    /// document does not keep - a scoped one, or a global one that is not
    /// `document_registry` - is traced from the node.
    ///
    /// The global case keeps the pointer with its generation rather than
    /// re-reading the node document's registry on `get`. (Written when a
    /// detached node kept no edge to its document, 2026-10-08; since
    /// 79fa02b520e a node's wrapper keeps its parent or, as a root, its
    /// document - node_document.zig - which is what lets an element read its
    /// node document's registry instead: RegistryPlace.) Deviation, stated:
    /// when the document's registry is collected while the node lives, the
    /// node's association reads null where DOM would still answer the old
    /// registry.
    pub fn setForNode(self: *RegistryAssociation, owner: *runtime.Instance, value: ?*runtime.Instance, document_registry: ?*runtime.Instance) engine.Error!void {
        if (value) |registry| {
            if (registry == document_registry and !isScoped(registry)) {
                self.release(owner);
                self.kept = KeptInstance.of(registry);
                return;
            }
        }
        try self.set(owner, value);
    }

    /// A document's own association, and a node's whose registry its
    /// document does not keep: traced from `owner`. Fails when the edge
    /// could not be drawn (engine.traceChildChecked; lane traceerr1), and
    /// then the association is unchanged: the caller frees a registry it
    /// just made, and never hands out one its owner does not keep - its
    /// wrapper, made with no edge, would be collected under the association.
    pub fn set(self: *RegistryAssociation, owner: *runtime.Instance, value: ?*runtime.Instance) engine.Error!void {
        if (value) |registry| {
            if (owner.ctx.hasEngine()) {
                try engine.traceChildChecked(owner, registry, .{ .name = "customElementRegistry" });
                self.traced = true;
            }
        } else self.release(owner);
        self.kept = if (value) |registry| KeptInstance.of(registry) else null;
    }
    /// The registry, or null: none was set, or the one set is gone.
    pub fn get(self: *const RegistryAssociation) ?*runtime.Instance {
        const kept = self.kept orelse return null;
        return kept.get();
    }
    pub fn release(self: *RegistryAssociation, owner: *runtime.Instance) void {
        if (self.traced) engine.forgetTracedChild(owner, .{ .name = "customElementRegistry" });
        self.traced = false;
    }
};
/// Where an element's custom element registry (DOM 4.9, an element's
/// associated "custom element registry") is kept (lane perf3 E1): one byte
/// in the element instead of a 40-byte RegistryAssociation on every one.
///
/// DOM keeps a GLOBAL association equal to the node document's effective
/// global registry: "create an element" takes the document's registry
/// (flatten element creation options 3.2.3, create-for-token step 6 through
/// the intended parent), importNode and "clone a single node" 2.3 take the
/// document's effective global for a global one, and adopt 3.3.2.4 resets a
/// global one to the new document's - and a document's registry, once set,
/// is never replaced (HTML initialize step 2 sets only a null one;
/// Document.ensureGlobalRegistry only a missing one). So that association
/// is read from the node document, which a live node keeps (node_document
/// .zig: the node's edge to its parent or its document). Over the perf
/// pages' 3,039,618 elements it was 86.6% of them; the rest were null, and
/// none was scoped.
///
/// - `none`: null.
/// - `node_document`: the node document's registry, as its effective global
///   registry - so an element whose node document was just changed by adopt
///   (step 3.3.2.1 runs before 3.3.2.4 reads it) reads null in a document
///   with a scoped registry, which is what step 3.3.2.4 would set.
/// - `rare`: any other registry - a scoped one, or a global one that is not
///   the node document's - in the element's rare data, as a
///   RegistryAssociation (traced from the element: nothing else keeps it).
///
/// Blink infers the registry from the tree scope unless NodeRareData holds
/// one (kCustomElementRegistry = 36, core/dom/node_rare_data.h);
/// Element::SetCustomElementRegistry clears that field when the registry is
/// the tree scope's ("we typically can clear the registry field in rare
/// data and have the registry implicitly inferred to save memory",
/// core/dom/element.cc). WebKit keeps two node flags,
/// UsesNullCustomElementRegistry and UsesScopedCustomElementRegistryMap
/// (dom/Node.h), and CustomElementRegistry::registryForElement reads null,
/// a side map, or the tree scope's registry (dom/CustomElementRegistry.h).
/// Crane infers from the node document rather than the tree scope because
/// that is the association DOM defines: a shadow root's registry is the
/// shadow root's own, and an element inside it keeps its own.
pub const RegistryPlace = enum(u2) {
    none,
    node_document,
    rare,

    /// The place `registry` takes on an element whose node document's
    /// registry is `document_registry`: DOM's global association - the
    /// node document's own, unscoped registry - is not stored at all.
    pub fn of(registry: ?*runtime.Instance, document_registry: ?*runtime.Instance) RegistryPlace {
        const value = registry orelse return .none;
        if (value == document_registry and !isScoped(value)) return .node_document;
        return .rare;
    }
};

pub const DocumentSteps = struct {
    set_registry: *const fn (*runtime.Instance, ?*runtime.Instance) anyerror!void,
    ensure_global_registry: *const fn (*runtime.Instance) anyerror!*runtime.Instance,
};
pub const ShadowSteps = struct {
    set_registry: *const fn (*runtime.Instance, ?*runtime.Instance) anyerror!void,
    create: *const fn (*runtime.Instance, ShadowRootInit, ?*runtime.Instance) anyerror!*runtime.Instance,
    clone_flags: *const fn (*runtime.Instance, *runtime.Instance) void,
    available_to_internals: *const fn (*runtime.Instance) bool,
    keeps_registry_null: *const fn (*runtime.Instance) bool,
};
pub const HTMLElementSteps = struct {
    internals: *const fn (*runtime.Instance) ?*runtime.Instance,
    ensure_internals: *const fn (*runtime.Instance) anyerror!*runtime.Instance,
};
pub const InternalsSteps = struct {
    set_target: *const fn (*runtime.Instance, *runtime.Instance) anyerror!void,
    states: *const fn (*runtime.Instance) ?*runtime.Instance,
    validity_flags: *const fn (*runtime.Instance) ValidityFlags,
    refresh_form: *const fn (*runtime.Instance) void,
    append_form_entries: *const fn (*runtime.Instance, *runtime.Instance) anyerror!void,
    validation_state: *const fn (*runtime.Instance) ValidationState,
    disabled_state: *const fn (*runtime.Instance) ?bool,
    validation_anchor: *const fn (*runtime.Instance) ?*runtime.Instance,
    restorable_state: *const fn (*runtime.Instance) RestorableState,
};
/// The state of a form-associated custom element (HTML 4.13.7.3), as far as it can be kept in bytes and given back: a File is none.
pub const RestorableState = union(enum) {
    none,
    /// Both borrowed until the element's next setFormValue().
    text: []const u8,
    /// A FormData.
    entries: *runtime.Instance,
};
pub const ValiditySteps = struct {
    set_internals: *const fn (*runtime.Instance, *runtime.Instance) anyerror!void,
    set_control: *const fn (*runtime.Instance, *runtime.Instance) anyerror!void,
};
pub const CustomStateSteps = struct {
    set_target: *const fn (*runtime.Instance, *runtime.Instance) anyerror!void,
    has: *const fn (*runtime.Instance, []const u8) bool,
};
pub const Creation = struct {
    document: *runtime.Instance,
    local_name: []const u8,
    namespace: ?[]const u8,
    prefix: ?[]const u8 = null,
    is_value: ?[]const u8 = null,
    synchronous: bool = false,
    registry: RegistrySelection = .default,
};
pub const OwnerSteps = struct {
    has_definitions: *const fn (runtime.Context) bool,
    lookup: *const fn (?*runtime.Instance, ?[]const u8, []const u8, ?[]const u8) ?*Definition,
    definition_for_constructor: *const fn (*runtime.Instance, runtime.Context, runtime.JSValue) ?*Definition,
    create: *const fn (Creation) anyerror!*runtime.Instance,
    /// `create` for `document.createElement(name)` with a name the document has made a custom element of.
    construct: *const fn (*NodeBase, *Definition) anyerror!*runtime.Instance,
    try_upgrade: *const fn (*runtime.Instance) void,
    enqueue_callback: *const fn (*runtime.Instance, CallbackType, CallbackArgs) void,
    cancel_element: *const fn (*runtime.Instance) void,
    is_scoped: *const fn (*runtime.Instance) bool,
    associate_document: *const fn (*runtime.Instance, *runtime.Instance) anyerror!void,
    /// What makes a copy from its source, by its interface (dom.node_copy).
    copy_makers: ?*const @import("node_copy.zig").Interfaces = null,
};
/// HTML 4.10.18.3 "reset the form owner" and the disabled state of
/// form-associated custom elements, where a mutation can change them
/// (html/custom_elements/form_owner.zig; CE2-S1).
pub const FormSteps = struct {
    subtree_moved: *const fn (node: *runtime.Instance, old_parent: ?*runtime.Instance, new_parent: ?*runtime.Instance) void,
    /// Whether anything `subtree_moved` resets is in `node`'s document or subtree (Debug's check
    /// of NodeBase.DocumentBits.form_owners_seen).
    owners_kept: *const fn (node: *runtime.Instance) bool,
    attribute_changed: *const fn (element: *runtime.Instance, steps: OwnAttributeSteps, local_name: []const u8, old_value: ?[]const u8, new_value: ?[]const u8) void,
};
const Implementation = struct { form: ?FormSteps = null, element: ?ElementSteps = null, owner: ?OwnerSteps = null, document: ?DocumentSteps = null, shadow: ?ShadowSteps = null, html_element: ?HTMLElementSteps = null, internals: ?InternalsSteps = null, custom_states: ?CustomStateSteps = null, validity: ?ValiditySteps = null };
// process-wide: immutable function pointers installed at process start; all mutable data belongs to elements or agents, so many Browsers and threads share no reaction state
var implementation: Hook(Implementation) = .init(.{});

/// The installed implementation, for a test that wraps some of its steps (`overrideForTest`).
pub fn installedForTest() Implementation {
    if (!@import("builtin").is_test) @compileError("installedForTest is for tests");
    return implementation.get();
}
/// A test's own implementation - the installed one with steps that count, say - until `restore()`.
pub fn overrideForTest(value: Implementation) @TypeOf(implementation).Override {
    return implementation.overrideForTest(value);
}

pub fn installElement(steps: ElementSteps) void {
    implementation.installField("element", steps);
}
pub fn installOwner(steps: OwnerSteps) void {
    implementation.installField("owner", steps);
}
pub fn installForm(steps: FormSteps) void {
    implementation.installField("form", steps);
}
pub fn installDocument(steps: DocumentSteps) void {
    implementation.installField("document", steps);
}
pub fn installShadow(steps: ShadowSteps) void {
    implementation.installField("shadow", steps);
}
pub fn installHTMLElement(steps: HTMLElementSteps) void {
    implementation.installField("html_element", steps);
}
pub fn installInternals(steps: InternalsSteps) void {
    implementation.installField("internals", steps);
}
pub fn installCustomStates(steps: CustomStateSteps) void {
    implementation.installField("custom_states", steps);
}
pub fn installValidity(steps: ValiditySteps) void {
    implementation.installField("validity", steps);
}
pub fn setValidityInternals(validity: *runtime.Instance, internals: *runtime.Instance) !void {
    return (implementation.read().validity orelse return error.InvalidStateError).set_internals(validity, internals);
}
pub fn setValidityControl(validity: *runtime.Instance, control: *runtime.Instance) !void {
    return (implementation.read().validity orelse return error.InvalidStateError).set_control(validity, control);
}
pub fn validityFlags(internals: *runtime.Instance) ValidityFlags {
    return (implementation.read().internals orelse return .{}).validity_flags(internals);
}
/// A form-associated custom element's validation anchor (HTML 4.13.7.3), what
/// its problem is shown at; null for one whose setValidity() was never called.
pub fn validationAnchor(element: *runtime.Instance) ?*runtime.Instance {
    const internals = attachedInternals(element) orelse return null;
    return (implementation.read().internals orelse return null).validation_anchor(internals);
}
/// The state that `element`, a form-associated custom element, told of itself (`setFormValue()`).
pub fn restorableState(element: *runtime.Instance) RestorableState {
    const internals = attachedInternals(element) orelse return .none;
    return (implementation.read().internals orelse return .none).restorable_state(internals);
}
pub fn validationState(element: *runtime.Instance) ValidationState {
    return (implementation.read().internals orelse return .inapplicable).validation_state(element);
}
pub fn disabledState(element: *runtime.Instance) ?bool {
    return (implementation.read().internals orelse return null).disabled_state(element);
}
pub fn setCustomStatesTarget(states: *runtime.Instance, target: *runtime.Instance) !void {
    return (implementation.read().custom_states orelse return error.InvalidStateError).set_target(states, target);
}
/// DOM's defined-element definition and HTML 4.16.3: registry association
/// does not affect whether an uncustomized or custom element is defined.
pub fn isDefined(element: *runtime.Instance) bool {
    const data = get(element) orelse return false;
    return data.state == .uncustomized or data.state == .custom;
}
/// HTML :state() reads the target's states without materializing internals.
pub fn matchesState(element: *runtime.Instance, name: []const u8) bool {
    const internals = attachedInternals(element) orelse return false;
    const states = (implementation.read().internals orelse return false).states(internals) orelse return false;
    return (implementation.read().custom_states orelse return false).has(states, name);
}
pub fn attachedInternals(element: *runtime.Instance) ?*runtime.Instance {
    return (implementation.read().html_element orelse return null).internals(element);
}
pub fn ensureInternals(element: *runtime.Instance) !*runtime.Instance {
    return (implementation.read().html_element orelse return error.InvalidStateError).ensure_internals(element);
}
pub fn isFormAssociated(element: *runtime.Instance) bool {
    // Its own byte says that nearly every element is no custom one, with nothing looked up.
    const node = @import("node_base.zig").ofLiveNode(element) orelse return false;
    if (node.node_type != @import("node_base.zig").NodeBase.ELEMENT_NODE or node.element.customElementState() != .custom) return false;
    const data = get(element) orelse return false;
    const definition = data.definition orelse return false;
    return definition.form_associated and data.state == .custom;
}
pub fn refreshForm(element: *runtime.Instance) void {
    if (!isFormAssociated(element)) return;
    refreshFormAfterUpgrade(element);
}
/// HTML upgrade step 11 runs just before step 12 makes the element custom.
/// Ordinary mutations must not expose precustomized elements as form controls.
pub fn refreshFormAfterUpgrade(element: *runtime.Instance) void {
    const internals = ensureInternals(element) catch return;
    (implementation.read().internals orelse return).refresh_form(internals);
}
pub fn appendFormEntries(element: *runtime.Instance, form_data: *runtime.Instance) !void {
    const internals = attachedInternals(element) orelse return;
    return (implementation.read().internals orelse return error.InvalidStateError).append_form_entries(internals, form_data);
}
pub fn setInternalsTarget(internals: *runtime.Instance, target: *runtime.Instance) !void {
    return (implementation.read().internals orelse return error.InvalidStateError).set_target(internals, target);
}
pub fn setElementRegistry(element: *runtime.Instance, registry: ?*runtime.Instance) !void {
    return (implementation.read().element orelse return error.InvalidStateError).set_registry(element, registry);
}
pub fn setDocumentRegistry(document: *runtime.Instance, registry: ?*runtime.Instance) !void {
    return (implementation.read().document orelse return error.InvalidStateError).set_registry(document, registry);
}
pub fn ensureGlobalRegistry(document: *runtime.Instance) !*runtime.Instance {
    return (implementation.read().document orelse return error.InvalidStateError).ensure_global_registry(document);
}
pub fn setShadowRegistry(shadow: *runtime.Instance, registry: ?*runtime.Instance) !void {
    return (implementation.read().shadow orelse return error.InvalidStateError).set_registry(shadow, registry);
}
pub fn attachShadow(host: *runtime.Instance, options: ShadowRootInit, registry: ?*runtime.Instance) !*runtime.Instance {
    return (implementation.read().element orelse return error.InvalidStateError).attach_shadow(host, options, registry);
}
/// `host`'s user-agent shadow root, attached now if it has none (closed;
/// Blink's Element::CreateUserAgentShadowRoot). SVG 2 5.5.1's use-element
/// shadow tree (dom.svg_use_shadow).
pub fn attachUserAgentShadow(host: *runtime.Instance) !*runtime.Instance {
    return (implementation.read().element orelse return error.InvalidStateError).attach_user_agent_shadow(host);
}
pub fn createShadow(host: *runtime.Instance, options: ShadowRootInit, registry: ?*runtime.Instance) !*runtime.Instance {
    return (implementation.read().shadow orelse return error.InvalidStateError).create(host, options, registry);
}
pub fn cloneShadowFlags(source: *runtime.Instance, copy: *runtime.Instance) void {
    (implementation.read().shadow orelse return).clone_flags(source, copy);
}
pub fn shadowAvailableToInternals(shadow: *runtime.Instance) bool {
    return (implementation.read().shadow orelse return false).available_to_internals(shadow);
}
pub fn shadowKeepsRegistryNull(shadow: *runtime.Instance) bool {
    return (implementation.read().shadow orelse return false).keeps_registry_null(shadow);
}
/// `node` was inserted (`old_parent` null), removed (`new_parent` null) or
/// moved; the tree is in its new shape.
pub fn formSubtreeMoved(node: *runtime.Instance, old_parent: ?*runtime.Instance, new_parent: ?*runtime.Instance) void {
    (implementation.read().form orelse return).subtree_moved(node, old_parent, new_parent);
}
/// Whether a form owner is kept, not computed on each read, in `node`'s document or for an element
/// of its subtree: what a document whose NodeBase.DocumentBits.form_owners_seen is clear has none of.
pub fn formOwnersKept(node: *runtime.Instance) bool {
    return (implementation.read().form orelse return false).owners_kept(node);
}
const OwnAttributeSteps = @import("attribute_change_steps.zig").OwnSteps;
/// An attribute in no namespace changed on `element`, whose name has at
/// least one of the form steps (`OwnSteps.anyForm`): `steps` says which.
pub fn formAttributeChanged(element: *runtime.Instance, steps: OwnAttributeSteps, local_name: []const u8, old_value: ?[]const u8, new_value: ?[]const u8) void {
    (implementation.read().form orelse return).attribute_changed(element, steps, local_name, old_value, new_value);
}
/// DOM's effective global custom element registry: a scoped registry yields null.
pub fn effectiveGlobal(registry: ?*runtime.Instance) ?*runtime.Instance {
    const value = registry orelse return null;
    return if (isScoped(value)) null else value;
}
pub fn isScoped(registry: *runtime.Instance) bool {
    return (implementation.read().owner orelse return false).is_scoped(registry);
}
pub fn associateDocument(registry: *runtime.Instance, document: *runtime.Instance) !void {
    return (implementation.read().owner orelse return error.InvalidStateError).associate_document(registry, document);
}
pub fn get(element: *runtime.Instance) ?ElementData {
    return (implementation.read().element orelse return null).get(element);
}
/// DOM create-an-element's prefix, is value and custom-element state.
pub fn initialize(element: *runtime.Instance, prefix: ?[]const u8, is_value: ?[]const u8, state: State) !void {
    return (implementation.read().element orelse return error.InvalidStateError).initialize(element, prefix, is_value, state);
}
pub fn setState(element: *runtime.Instance, state: State) void {
    (implementation.read().element orelse return).set_state(element, state);
    @import("style/engine.zig").dynamicStateChanged(element);
}
pub fn setDefinition(element: *runtime.Instance, definition: ?*Definition) void {
    (implementation.read().element orelse return).set_definition(element, definition);
}
/// DOM's shadow root concept, including closed roots. The IDL shadowRoot
/// getter deliberately hides closed roots and cannot serve tree algorithms.
pub fn shadowRootOf(element: *runtime.Instance) ?*runtime.Instance {
    return (implementation.read().element orelse return null).shadow_root_of(element);
}
pub fn markEnqueued(element: *runtime.Instance) void {
    (implementation.read().element orelse return).mark_enqueued(element);
}
pub fn cancelElement(element: *runtime.Instance) void {
    (implementation.read().owner orelse return).cancel_element(element);
}
/// The registry is explicit: lookup never substitutes an entered realm.
pub fn lookup(registry: ?*runtime.Instance, namespace: ?[]const u8, local_name: []const u8, is_value: ?[]const u8) ?*Definition {
    return (implementation.read().owner orelse return null).lookup(registry, namespace, local_name, is_value);
}
/// HTMLConstructor's registry lookup uses SameValue on the constructor.
pub fn definitionForConstructor(registry: *runtime.Instance, realm: runtime.Context, constructor: runtime.JSValue) ?*Definition {
    return (implementation.read().owner orelse return null).definition_for_constructor(registry, realm, constructor);
}
/// The interfaces a copy is made of from its source, with "clone a node"'s construction argument
/// (dom.node_copy), or null when their owner installed none.
pub fn copyMakers() ?*const @import("node_copy.zig").Interfaces {
    return (implementation.read().owner orelse return null).copy_makers;
}
pub fn create(options: Creation) !*runtime.Instance {
    return (implementation.read().owner orelse return error.InvalidStateError).create(options);
}
/// DOM "create an element" of `definition`, an autonomous custom element's that `document`'s registry has, with nothing else
/// asked for and synchronously: `document.createElement(name)`, for the binding call that this is all there is to. The class runs.
/// What is answered has a wrapper, which stays until that call returns, or is the element that a class that failed leaves.
pub fn construct(document: *NodeBase, definition: *Definition) !*runtime.Instance {
    return (implementation.read().owner orelse return error.InvalidStateError).construct(document, definition);
}
pub fn tryUpgrade(element: *runtime.Instance) void {
    (implementation.read().owner orelse return).try_upgrade(element);
}
pub fn hasDefinitions(realm: runtime.Context) bool {
    return (implementation.read().owner orelse return false).has_definitions(realm);
}
pub fn enqueueCallback(element: *runtime.Instance, kind: CallbackType, args: CallbackArgs) void {
    (implementation.read().owner orelse return).enqueue_callback(element, kind, args);
}

/// Whether a change of an attribute that a direct writer is about to make of `element` may owe its reaction (`oweReaction`):
/// there is a stack for it, and none of the element's own reactions waits, which would be invoked before it.
pub inline fn owesAtOnce(element: *runtime.Instance) bool {
    const scopes = element.ctx.reaction_scopes orelse return false;
    return !scopes.has_records or !stateOfScopes(scopes).waitsFor(element);
}

/// `enqueueCallback` for a change that a direct writer made of an element that `owesAtOnce`: the writer runs no script and
/// opened no [CEReactions] scope, and its exit invokes the reaction (runtime.gc.DeferredTeardown.oweReaction). One call of a
/// writer makes one change.
pub inline fn oweReaction(change: OwedChange) void {
    const element = change.node.instance();
    // Asked for by the writer, before its first store.
    const queue = @import("refcount_teardown.zig").queueOf(element) orelse invariant.fail(@src(), "a direct writer's agent has its teardown queue");
    const scopes = element.ctx.reaction_scopes orelse invariant.fail(@src(), "a change that owes its reaction has a stack for it");
    const waiting = &stateOfScopes(scopes).waiting;
    invariant.assert(waiting.owed == null, @src());
    inline for (.{ change.old_value, change.new_value }) |value| if (value != OwedChange.no_value) attribute_values.retain(change.browser, value);
    waiting.owed = change;
    queue.oweReaction(.{ .change = scopes });
}

/// `enqueueCallback` for a change of the tree that a direct writer made: a [CEReactions] scope is opened for its first reaction
/// here, and the writer's exit pops it (runtime.gc.DeferredTeardown.Owing). What else the call owes goes into the same one:
/// several elements come or go in one call, and one that leaves its place for another is told of both.
///
/// A change that an algorithm makes the same way within the bracket of its own member (a range's, impls/Range.zig) has no such exit: its
/// reaction goes where the algorithm's others go, to the scope that the member opened or, with none, to the backup element queue.
pub fn oweCallback(element: *runtime.Instance, kind: CallbackType, args: CallbackArgs) void {
    // Asked for by the writer, before its first store.
    const queue = @import("refcount_teardown.zig").queueOf(element) orelse invariant.fail(@src(), "a direct writer's agent has its teardown queue");
    if (queue.owed.reaction or queue.inBracket()) return enqueueCallback(element, kind, args);
    const scope = runtime.CEReactions.begin(element);
    enqueueCallback(element, kind, args);
    queue.oweReaction(.{ .scope = scope });
}
