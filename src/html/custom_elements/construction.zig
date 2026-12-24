//! A construction of a custom element's class by the host (GitHub #951): DOM "create an element" step 5.1 and HTML "upgrade an
//! element" step 10, which have in common that a class runs with an entry of the active custom element constructor map in place,
//! and that its call of super() asks HTML 3.2.3 "HTML element constructors" for the element.
//!
//! What the constructor steps look up is known to the one who constructs: the registry, the definition whose constructor
//! NewTarget is, the element on its construction stack. So the construction answers for them (`make`, engine.ElementMaker), and
//! a new element is made as the document's last one of the definition was (dom.prepared_elements). It was 2,000 of the
//! 13,700 instructions of `document.createElement('x-thing')` to look each of them up again, and 1,000 to keep the constructor
//! and the registry by a handle each while the class ran.
//!
//! What lives while script runs: the definition by a reference of the caller's, and its functions by its registry, which traces
//! them. The global registry is its Window's, and a scoped one is held here: script may let go of the last thing that names it.
//!
//! Blink keeps its ScriptCustomElementDefinition's constructor traced by the definition and pushes no handle either
//! (ScriptCustomElementDefinition::CallConstructor; CustomElementConstructorHash maps the constructor to it); WebKit's
//! JSCustomElementInterface::constructElement keeps a Ref of itself (`Ref protectedThis`), and Gecko's
//! CustomElementRegistry finds its definition by the constructor in a hash map.
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const callbacks = @import("callbacks");
const dom = @import("dom");
const driver = @import("driver.zig");
const ce = dom.custom_elements;
const NodeBase = dom.NodeBase;

/// In the frame of the one who constructs, from `begin` to `end`.
pub const Construction = struct {
    state: *ce.AgentState,
    /// The entry of the active custom element constructor map. Its two names are null once the realm ended under it.
    entry: ce.AgentState.ActiveConstructor,
    /// BORROWED: the caller holds it.
    definition: *ce.Definition,
    /// A scoped registry's wrapper.
    registry_root: ?engine.Owned = null,
    /// The document that the constructor steps make elements in (step 9.2, "the current global object's associated Document"), when
    /// it is the one an element is created in; null for an upgrade and in any other document, where the steps themselves run.
    document: ?*NodeBase = null,
    maker: engine.ElementMaker = .{ .make = &make, .interface = &interfaces.HTMLElement.vtable },
    /// What `make` gave last is an element that it made, and not one that is upgraded.
    made_it: bool = false,
    /// `run` answered with an element that `make` made.
    gave_it: bool = false,

    /// The class of `definition` is about to run, in `realm`. Fails with nothing begun.
    pub fn begin(self: *Construction, realm: runtime.Context, definition: *ce.Definition) !void {
        const state = driver.stateForRealm(realm) orelse return error.InvalidStateError;
        // A definition that outlived its registry has none to construct with (Definition.setRegistry: teardown order only).
        const registry = definition.liveRegistry() orelse return error.InvalidStateError;
        const root: ?engine.Owned = if (ce.isScoped(registry)) try engine.retainValue(realm, .{ .instance = registry }) else null;
        self.* = .{ .state = state, .entry = .{ .definition = definition, .registry = registry, .realm = realm }, .definition = definition, .registry_root = root };
        state.pushConstructor(&self.entry);
    }

    /// The class has returned: the map is as it was.
    pub fn end(self: *Construction) void {
        self.state.popConstructor(&self.entry);
        if (self.registry_root) |root| root.release();
    }

    /// "Construct C, with no arguments": the element that its constructor returned, or what it threw (WebIDL "construct a callback
    /// function"). `keeper` keeps an element that `make` gave (engine.ElementKeeper), which has no value of its own in the answer; any
    /// other is held by the value that it comes with.
    pub fn run(self: *Construction, keeper: engine.ElementKeeper) !engine.Returned(*runtime.Instance) {
        const realm = self.entry.realm;
        const Constructor = callbacks.call.CustomElementConstructor;
        const constructor = self.definition.constructorCallback();
        const returned: engine.Returned(*runtime.Instance) = returned: {
            if (!self.isPlain()) break :returned try Constructor.construct(realm, &constructor, .{}, realm.allocator);
            switch (try engine.constructElement(Constructor.return_options, realm, &constructor, &self.maker, keeper, realm.allocator)) {
                .made => |element| {
                    self.gave_it = self.made_it;
                    break :returned .{ .normal = .{ .value = element, .js = .{ .value = runtime.JSValue.jsUndefined } } };
                },
                .returned => |other| break :returned other,
            }
        };
        if (!self.realmEnded()) return returned;
        switch (returned) {
            .normal => |held| held.release(realm.allocator),
            .throw => |exception| exception.release(),
        }
        return error.InvalidStateError;
    }

    /// Whether the realm ended while the class ran: what the class made went with it.
    pub fn realmEnded(self: *const Construction) bool {
        return self.entry.definition == null;
    }

    /// Whether the engine can run the class with nothing asked (engine.constructElement).
    fn isPlain(self: *const Construction) bool {
        return self.definition.constructs_plainly and self.definition.isAutonomous() and self.entry.registry.?.ctx == self.entry.realm;
    }

    /// HTML 3.2.3 steps 9, 12, 13 and 15, for a construct call whose NewTarget is the class and whose active function object is the
    /// interface object HTMLElement. Steps 2-8: the registry and the definition are the entry's; it is an autonomous one
    /// (`isPlain`), so the interface is the one it has to be, and there is no is value. No script, no collection.
    fn make(maker: *engine.ElementMaker) ?engine.HTMLConstructed {
        const self: *Construction = @alignCast(@fieldParentPtr("maker", maker));
        // Another construction began inside this one, for another registry maybe: the map's newest entry says (step 2).
        if (self.state.active_constructors != &self.entry) return null;
        const definition = self.entry.definition orelse return null;
        // Step 13's TypeError is the general way's to throw, which finds the same marker.
        if (definition.takeConstructionElement() catch return null) |element| {
            self.made_it = false;
            return .{ .upgrading = element };
        }
        const element = dom.prepared_elements.construct(self.document orelse return null, definition) orelse return null;
        self.made_it = true;
        return .{ .created = element.instance() };
    }
};
