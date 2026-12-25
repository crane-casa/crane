//! What an interface of script elements keeps of each of its elements, and
//! HTML's steps for them: HTMLScriptElement's, and SVGScriptElement's, which
//! "must be processed as an HTML script element is, following prepare the
//! script element, with its 'href' attribute in place of the HTML 'src'
//! attribute" (SVG 2 15.9). Each impl makes one of its own State; the
//! algorithm itself is script_execution.zig's, and what differs between the two
//! is said there.
//!
//! Blink gives both a ScriptLoader (core/script/script_loader.h), WebKit both a
//! ScriptElement (dom/ScriptElement.h), Gecko both a ScriptElement
//! (dom/script/ScriptElement.h).
//!
//! Spec: https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model

const std = @import("std");
const runtime = @import("runtime");
const dom = @import("dom");
const script_element = @import("script_element.zig");
const instance_bridge = dom.instance_bridge;
const NodeBase = dom.NodeBase;

const log = std.log.scoped(.script_element);

/// The state and the steps of the script elements of `Interface`, the generated
/// one: its `State`, which holds `InternalState`, is asked for only where it is
/// used. `table`: a Browser's table of them. `attribute_changed`: their
/// attribute change steps.
pub fn Owner(
    comptime Interface: type,
    comptime table: runtime.BrowserScope.Table,
    comptime attribute_changed: dom.attribute_change_steps.TypeSteps,
) type {
    return struct {
        /// The processing model's states of a Browser's script elements:
        /// those that a document may wait for (`delaysLoadEvent`).
        const Registry = runtime.InstanceRegistry(table, script_element.State);

        /// The script element's state, and this kind's DOM steps. Kept by
        /// value in the element's own State (runtime.OwnState).
        ///
        /// Made when something is first written there (`stateOf`): a parser
        /// marks the element, it comes to a document, its script text is set,
        /// its async goes. A script that a page makes and gives its source has
        /// none yet.
        pub const InternalState = struct {
            pub const embedded_in_state = true;
            pub const plain_teardown: dom.plain_teardown.Level = .{ .ended_by = &endState };

            /// "Force async" while the element has no `script`. A page says
            /// `script.async = true` of nearly every script it makes, and of
            /// most it says nothing else before the element comes to a
            /// document.
            force_async: bool = true,
            /// The processing model's, 900 bytes of the Browser's arena, which
            /// `Registry` has. OWNED.
            script: ?*script_element.State = null,

            /// Its post-connection, children changed, removing and cloning
            /// steps, this kind's own (dom.node_steps; lane ins653, [ruling
            /// ins653-8]). A script element that becomes connected must run
            /// "prepare the script element", and one whose children change may
            /// too; a clone of one must not run again (its cloning steps copy
            /// "already started", HTML 4.12.1.1).
            pub const node_steps: dom.node_steps.Steps = .{
                .post_connection = &postConnectionSteps,
                .children_changed = &childrenChangedSteps,
                .children_changed_in_clone = .once,
                .removing = &removingSteps,
                .cloning = &cloningSteps,
                .attribute_changed = attribute_changed,
            };
        };

        const Own = runtime.OwnState(Interface.State, InternalState);

        /// What the hooks reach an element of this interface by, installed
        /// once, at process start.
        pub fn install(comptime kind: dom.script_elements.Kind) void {
            // Its states left at its Browser's end (Browser.deinit).
            dom.teardown_sweeps.install(.script_elements, &sweepRemaining);
            // The script processing model reaches its state.
            script_element.install(kind, .{ .state = &stateOf });
            // The parsers set its parser document, force async and already
            // started.
            dom.script_elements.install(kind, .{
                .mark_parser_inserted = &markParserInserted,
                .mark_already_started = &markAlreadyStarted,
                .clear_force_async = &clearForceAsyncOfAny,
                .set_intended_document = &setIntendedDocument,
                .clear_parser_document = &clearParserDocument,
                .script_text = &scriptText,
                .delays_load_event = &delaysLoadEvent,
            });
        }

        fn ownOf(instance: *runtime.Instance) ?*InternalState {
            if (Own.get(instance)) |made| return made;
            const own = Own.create(instance) catch return null;
            own.* = .{};
            return own;
        }

        /// The script element state of `instance`, made now where it has none.
        /// Null for what is no element of this interface, and without memory.
        pub fn stateOf(instance: *runtime.Instance) ?*script_element.State {
            const own = ownOf(instance) orelse return null;
            if (own.script) |made| return made;
            const script = Registry.createIn(instance, runtime.arenaOf(instance)) catch return null;
            script.* = .init(instance.ctx.allocator);
            script.force_async = own.force_async;
            own.script = script;
            return script;
        }

        /// The same for a reader: null too while it has none, which is what a
        /// new one says beside its force async (`forcesAsync`).
        pub fn madeState(instance: *const runtime.Instance) ?*script_element.State {
            return (Own.get(instance) orelse return null).script;
        }

        /// The element's force async, which is true at first.
        pub fn forcesAsync(instance: *const runtime.Instance) bool {
            const own = Own.get(instance) orelse return true;
            return if (own.script) |script| script.force_async else own.force_async;
        }

        /// "Set the element's force async to false".
        pub fn clearForceAsync(instance: *runtime.Instance) void {
            const own = ownOf(instance) orelse return;
            if (own.script) |script| script.force_async = false else own.force_async = false;
        }

        /// Whether `instance` is an element of this interface.
        pub fn is(instance: *const runtime.Instance) bool {
            return instance.stateAs(Interface.State) != null;
        }

        /// The interface's own teardown: the generated chain runs its
        /// ancestor's after it.
        pub fn deinitOwn(instance: *runtime.Instance) void {
            if (endState(instance)) return;
            // Erase borrowed membership before this element's identity can end.
            dom.document_rendering.unblock(instance);
            script_element.forgetQueueMembership(instance);
            const own = Own.get(instance).?;
            own.script.?.deinit();
            own.script = null;
            // The registry owns the block, so this returns it to the arena.
            Registry.remove(instance);
            Own.remove(instance);
        }

        /// The end of a state that no document knows of
        /// (dom.plain_teardown.Level.ended_by). False, and nothing done, for
        /// one with the processing model's: a document's lists of scripts or
        /// its render-blocking set may name the element.
        fn endState(instance: *runtime.Instance) bool {
            const own = Own.get(instance) orelse return true;
            if (own.script != null) return false;
            Own.remove(instance);
            return true;
        }

        /// dom.teardown_sweeps: at its Browser's end, every state still in
        /// `scope`'s table - an orphan's no teardown reached - frees what it
        /// owns.
        fn sweepRemaining(scope: *runtime.BrowserScope) void {
            if (Registry.iterator(scope)) |first| {
                // No element names a state that is gone.
                var entries = first;
                while (entries.next()) |entry| Own.remove(@ptrCast(@alignCast(entry.instance)));
            }
            Registry.deinitAllAndClear(scope);
        }

        // ====================================================================
        // dom.script_elements
        // ====================================================================

        /// "Set the element's parser document to the Document" and - the
        /// parser's script target document being null or its Document - "set
        /// the element's intended document to" it, "and set the element's
        /// force async to false" ("in head", a script start tag, steps 2-4).
        fn markParserInserted(element: *runtime.Instance, parser_document: *runtime.Instance) void {
            const state = stateOf(element) orelse return;
            state.parser_document = parser_document;
            state.intended_document = parser_document;
            state.intended_document_generation = runtime.SlabAllocator.generationOf(parser_document);
            state.force_async = false;
        }

        /// The element's parser document - and intended document - set to null
        /// when it is `document`, a Document going before the element (a
        /// streaming parser's private one).
        fn clearParserDocument(element: *runtime.Instance, document: *runtime.Instance) void {
            const state = madeState(element) orelse return;
            if (state.parser_document == document) state.parser_document = null;
            if (state.intended_document == document) state.intended_document = null;
        }

        /// "Set the element's intended document to the parser's script target
        /// document" (step 3, a streaming parser that runs scripts).
        fn setIntendedDocument(element: *runtime.Instance, document: *runtime.Instance) void {
            const state = stateOf(element) orelse return;
            state.intended_document = document;
            state.intended_document_generation = runtime.SlabAllocator.generationOf(document);
        }

        /// "Set the element's force async to false", with no parser document
        /// (the fragment parser's Fragment scripting mode).
        fn clearForceAsyncOfAny(element: *runtime.Instance) void {
            if (is(element)) clearForceAsync(element);
        }

        /// "Set the script element's already started to true" (the HTML
        /// fragment parsing algorithm's scripts).
        fn markAlreadyStarted(element: *runtime.Instance) void {
            const state = stateOf(element) orelse return;
            state.already_started = true;
        }

        /// The element's script text (Trusted Types 4.1.2.1).
        fn scriptText(element: *runtime.Instance) ?*dom.script_elements.ScriptText {
            const state = stateOf(element) orelse return null;
            return &state.script_text;
        }

        /// A true delaying flag delays the preparation-time document, even
        /// after the element is moved or removed.
        fn delaysLoadEvent(document: *runtime.Instance) bool {
            const generation = runtime.SlabAllocator.generationOf(document);
            // The document's Browser's script elements.
            var entries = Registry.iterator(runtime.BrowserScope.ofInstance(document)) orelse return false;
            while (entries.next()) |entry| {
                const state = entry.internal;
                if (state.delaying_the_load_event and state.preparation_time_document == document and
                    state.preparation_time_document_generation == generation) return true;
            }
            return false;
        }

        // ====================================================================
        // The DOM's steps
        // ====================================================================

        /// The element of this interface that `node` stands for, if it is one.
        fn elementOf(node: *NodeBase) ?*runtime.Instance {
            if (node.node_type != NodeBase.ELEMENT_NODE) return null;
            const instance: *runtime.Instance = @ptrCast(@alignCast(instance_bridge.getInstance(node) orelse return null));
            return if (is(instance)) instance else null;
        }

        /// "Prepare the script element", unless the element is parser-inserted
        /// (the post-connection steps' step 1) or has started, which prepare
        /// step 1 returns for: a text edit of a script that has run does not
        /// pay for a call.
        pub fn prepareUnlessParsers(instance: *runtime.Instance) void {
            if (madeState(instance)) |state| if (state.already_started or state.parser_document != null) return;
            _ = @import("script_execution.zig").prepareScriptElement(instance.ctx.allocator, instance) catch |err| {
                // A script that fails to prepare is not a document that fails
                // to load.
                log.debug("prepare failed: {}", .{err});
            };
        }

        /// HTML 3.1.6: becoming browsing-context disconnected unblocks
        /// rendering. The DOM invokes this for every shadow-including
        /// descendant, after clearing connectedness and before adoption
        /// changes the node document.
        fn removingSteps(node: *NodeBase, _: ?*NodeBase) bool {
            // The remove algorithm invokes these steps after detaching the
            // subtree. A cached flag must not suppress cleanup for a
            // shadow-tree descendant. State-preserving moves invoke moving
            // steps instead of this callback.
            const instance = elementOf(node) orelse return false;
            if (madeState(instance) != null) dom.document_rendering.unblock(instance);
            return true;
        }

        /// The script element's HTML element post-connection steps.
        ///
        /// Step 1 returns for a parser-inserted script. Step 2 prepares the
        /// element. This phase follows the parent's children changed steps and
        /// the whole insertion batch, as WebKit
        /// ScriptElement::postConnectionSteps does:
        /// https://github.com/WebKit/WebKit/blob/main/Source/WebCore/dom/ScriptElement.cpp
        ///
        /// The parser is excluded exactly as the spec excludes it: the
        /// tree-building paths set the parser document on the element *before*
        /// appending it. That matters: the parser appends the script element
        /// while it is still empty, then prepares it at the end tag after
        /// adding its text children.
        fn postConnectionSteps(node: *NodeBase) bool {
            // HTML element post-connection steps run only while the element is
            // still connected. An earlier script in the atomically inserted
            // batch may have removed this one before its turn.
            if (!node.is_connected) return false;
            prepareUnlessParsers(elementOf(node) orelse return false);
            return true;
        }

        /// "script children changed steps given changedNode are:
        ///  1. If the script element is not connected, then return.
        ///  2. Run the script HTML element post-connection steps, given
        ///     changedNode."
        ///
        /// This is how a script that was connected while EMPTY - so preparing
        /// it returned at step 6 without setting already started - runs once
        /// text is put in it: `s.append("code")`, `s.textContent = "code"`, or
        /// a Text child's data changing (DOM "replace data" runs the parent's
        /// children changed steps).
        fn childrenChangedSteps(parent: *NodeBase, change: dom.mutation.ChildrenChange) bool {
            // Golden rule 2: all three browsers skip pure child removal. DOM
            // issues 808/1261 and HTML 10188/4354 track this difference from
            // the current text; insertion and CharacterData replacement still
            // prepare. A child moved in or out by DOM "move" prepares nothing
            // either: the move runs no children changed steps in the standard,
            // and the two shipping browsers that notify on a move skip the
            // script for it - Blink's ChildrenChanged does not call the loader
            // while Document::StatePreservingAtomicMoveInProgress, Gecko's
            // ScriptElement::ContentInserted returns when aInfo.mOldParent is
            // set (dom/nodes/moveBefore/script-move-before.html).
            if (change == .removed or change == .moved) return false;
            // Step 1.
            if (!parent.is_connected) return false;
            prepareUnlessParsers(elementOf(parent) orelse return false);
            return true;
        }

        /// HTML 4.12.1.1: "The cloning steps for script elements given node,
        /// copy, and subtree are to set copy's already started to node's
        /// already started."
        ///
        /// Without them a clone of a script that has run is a script that has
        /// not, and inserting it runs the source again:
        /// `document.cloneNode(true)` from a page's own script re-ran that
        /// script, which cloned the document again, forever. SVG does not say
        /// it, but all three engines copy it for an SVG script too, and WPT
        /// requires it for inert imports.
        fn cloningSteps(node: *runtime.Instance, copy: *runtime.Instance, _: bool) anyerror!bool {
            // This interface's alone (its kind's own step; the Debug audit
            // calls it for every other node and requires false).
            if (!is(node)) return false;
            const state = madeState(node) orelse return true;
            // A copy has not started: nothing to say to it of one that has not.
            if (state.already_started) (stateOf(copy) orelse return error.OutOfMemory).already_started = true;
            return true;
        }
    };
}
