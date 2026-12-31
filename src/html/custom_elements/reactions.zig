//! HTML §4.13.6: agent-owned custom element reaction queues.
//!
//! An element with reactions waiting carries its own queue (`Queue`), and an
//! element queue - a [CEReactions] scope's, or the backup one - is a run of
//! such elements: a scope's in one array for all the scopes that are open,
//! since they end innermost first. So a reaction costs a push on each, looks
//! nothing up, and allocates nothing once the arrays have grown to what a
//! page's scopes need (lane ins653: a map of queues, a list a scope and a list
//! an element were 1,300 instructions a reaction). WebKit keeps the queue in
//! the element's rare data and a scope's `Vector<Ref<Element>, 4>`
//! (dom/CustomElementReactionQueue.h); Blink a map from the element to its
//! queue, and an ElementQueue a scope (custom_element_reaction_stack.h).
//!
//! Element is a pointer to what the caller keeps alive while it has queued
//! work: `reactions`, a `Queue(Payload)`, is its only member read here.
//! Payload.deinit releases the data owned by one successful enqueue.
//! This module does not enter script, select an agent, or schedule microtasks.
const std = @import("std");
const invariant = @import("invariant");
const infra = @import("infra");

/// One element's custom element reaction queue, initially empty. Most hold one
/// reaction at a time, which needs no block of its own.
pub fn Queue(comptime Payload: type) type {
    return struct {
        const Self = @This();
        first: ?Payload = null,
        /// What came after `first`, from `next` on.
        rest: std.ArrayListUnmanaged(Payload) = .empty,
        next: usize = 0,
        /// How deep the scope was, in whose element queue the element was put last; 0: the backup one.
        depth: usize = 0,

        pub fn isEmpty(self: *const Self) bool {
            return self.first == null and self.next == self.rest.items.len;
        }

        /// Room for one more: `push` cannot fail after it.
        fn reserve(self: *Self, allocator: std.mem.Allocator) error{OutOfMemory}!void {
            if (!self.isEmpty()) try self.rest.ensureUnusedCapacity(allocator, 1);
        }

        fn push(self: *Self, payload: Payload) void {
            if (self.isEmpty()) self.first = payload else self.rest.appendAssumeCapacity(payload);
        }

        /// The first reaction, taken out.
        fn take(self: *Self) ?Payload {
            if (self.first) |payload| {
                self.first = null;
                return payload;
            }
            if (self.next == self.rest.items.len) return null;
            const payload = self.rest.items[self.next];
            self.next += 1;
            if (self.next == self.rest.items.len) self.forgetRest();
            return payload;
        }

        fn forgetRest(self: *Self) void {
            self.rest.clearRetainingCapacity();
            self.next = 0;
        }

        /// Drop every reaction that waits.
        pub fn clear(self: *Self) void {
            if (self.first) |*payload| payload.deinit();
            self.first = null;
            for (self.rest.items[self.next..]) |*payload| payload.deinit();
            self.forgetRest();
        }

        pub fn deinit(self: *Self, allocator: std.mem.Allocator) void {
            self.clear();
            self.rest.deinit(allocator);
            self.* = undefined;
        }

        /// The reactions that wait, for a collector's walk: `visit(context, *const Payload)`.
        pub fn forEach(self: *const Self, context: anytype, comptime visit: fn (@TypeOf(context), *const Payload) void) void {
            if (self.first) |*payload| visit(context, payload);
            for (self.rest.items[self.next..]) |*payload| visit(context, payload);
        }
    };
}

pub fn Reactions(comptime Element: type, comptime Payload: type) type {
    comptime if (@FieldType(@typeInfo(Element).pointer.child, "reactions") != Queue(Payload)) @compileError("Reactions: an element keeps its reaction queue in `reactions`");
    return struct {
        const Self = @This();
        /// A scope with an element queue: `queued` from `start` on, up to the
        /// next frame's.
        const Frame = struct { depth: usize, start: usize };

        allocator: std.mem.Allocator,
        // Empty scopes have no frame, including the scopes entered before the
        // agent's first custom element definition is registered.
        // Counted where a realm of the agent finds the count in one load, so a
        // [CEReactions] member whose steps queue nothing never comes here
        // (runtime ce_reactions.zig).
        scopes: infra.ReactionScopes = .{},
        frames: std.ArrayListUnmanaged(Frame) = .empty,
        /// The element queues of the frames, one after the other.
        queued: std.ArrayListUnmanaged(Element) = .empty,
        backup: std.ArrayListUnmanaged(Element) = .empty,
        processing_backup: bool = false,

        pub fn init(allocator: std.mem.Allocator) Self {
            return .{ .allocator = allocator };
        }

        pub fn deinit(self: *Self) void {
            for (self.queued.items) |element| element.reactions.clear();
            for (self.backup.items) |element| element.reactions.clear();
            self.frames.deinit(self.allocator);
            self.queued.deinit(self.allocator);
            self.backup.deinit(self.allocator);
            self.* = undefined;
        }

        /// [CEReactions] step 1: push an initially empty element queue.
        pub fn begin(self: *Self) void {
            self.scopes.depth += 1;
        }

        pub fn hasCurrentQueue(self: *const Self) bool {
            return self.scopes.depth != 0 and self.newestDepth() == self.scopes.depth;
        }

        /// The scope the newest frame is of; 0: no frame.
        fn newestDepth(self: *const Self) usize {
            const frames = self.frames.items;
            return if (frames.len == 0) 0 else frames[frames.len - 1].depth;
        }

        /// [CEReactions] step 3, even on abrupt completion: invoke the custom
        /// element reactions in the current element queue, then pop it.
        ///
        /// Stated deviation from HTML's order, which pops the queue first and
        /// invokes what is in it then (whatwg/html#13263 asks HTML to say it
        /// the other way round, filed 2026-11-14). Chrome 160, Firefox 162 and
        /// Safari 27.3 keep it the current one meanwhile: a connectedCallback
        /// that clicks a form's reset button has the formResetCallback of an
        /// element in that form run before append() returns, and not in a
        /// microtask (asked December 29, 2026). So a reaction the invocation
        /// enqueues - an
        /// upgrade's connectedCallback - joins this queue and runs before the
        /// scope returns; popped first, it went to the backup element queue,
        /// whose stale entry then ran ahead of later reactions
        /// (selectedcontent-custom-element-reactions.html, lane sel1). The
        /// frame grows while it is invoked: it is read by index, and no pointer
        /// into the arrays or an element's queue survives a script call.
        pub fn end(self: *Self, context: anytype, comptime invoke: anytype) void {
            invariant.assert(self.scopes.depth != 0, @src());
            const depth = self.scopes.depth;
            defer self.scopes.depth -= 1;
            if (self.newestDepth() != depth) return;
            // Nested scopes put their elements after this one's and take them
            // away before they return, so this queue is the last one again
            // each time it is read.
            const start = self.frames.items[self.frames.items.len - 1].start;
            var next = start;
            while (next < self.queued.items.len) : (next += 1) self.invokeElement(self.queued.items[next], context, invoke);
            invariant.assert(self.newestDepth() == depth, @src());
            _ = self.frames.pop();
            self.queued.shrinkRetainingCapacity(start);
        }

        /// The engine cannot set aside the pending exception in this native
        /// call. Pop the scope without invoking script, and let a checkpoint
        /// invoke its elements after the exception has unwound. True asks the
        /// owner to schedule the backup microtask; payload ownership never moves.
        pub fn deferCurrent(self: *Self) !bool {
            invariant.assert(self.scopes.depth != 0, @src());
            const depth = self.scopes.depth;
            self.scopes.depth -= 1;
            if (self.newestDepth() != depth) return false;
            const start = self.frames.pop().?.start;
            defer self.queued.shrinkRetainingCapacity(start);
            const elements = self.queued.items[start..];
            for (elements) |element| element.reactions.depth = 0;
            self.backup.appendSlice(self.allocator, elements) catch |err| {
                // No queue has these elements now: what waits for them goes.
                for (elements) |element| element.reactions.clear();
                return err;
            };
            if (self.processing_backup) return false;
            self.processing_backup = true;
            return true;
        }

        /// Enqueue a reaction, then enqueue the element on the appropriate queue.
        /// On error the caller still owns payload. A true result asks the owner
        /// to queue ONE backup-processing microtask (appropriate-queue step 1.4).
        pub fn enqueue(self: *Self, element: Element, payload: Payload) !bool {
            // Every byte first: nothing fails once the reaction is queued.
            try element.reactions.reserve(self.allocator);
            const depth = self.scopes.depth;
            if (depth != 0) {
                // Appropriate-queue step 2. Materialise only a nonempty frame.
                try self.queued.ensureUnusedCapacity(self.allocator, 1);
                if (self.newestDepth() != depth) try self.frames.append(self.allocator, .{ .depth = depth, .start = self.queued.items.len });
                element.reactions.push(payload);
                element.reactions.depth = depth;
                self.append(&self.queued, self.frames.items[self.frames.items.len - 1].start, element);
                return false;
            }

            // Appropriate-queue steps 1.1–1.3: the flag covers both a scheduled
            // microtask and its invocation, including reentrant enqueues.
            try self.backup.ensureUnusedCapacity(self.allocator, 1);
            element.reactions.push(payload);
            element.reactions.depth = 0;
            self.append(&self.backup, 0, element);
            if (self.processing_backup) return false;
            self.processing_backup = true;
            return true;
        }

        /// Whether reactions of `element` wait for the turn that it has in the current element queue already: a place more, for one that does
        /// nothing after them, changes nothing. (A queue is over when all its elements' reactions have run.)
        pub fn waitsHere(self: *const Self, element: Element) bool {
            return !element.reactions.isEmpty() and element.reactions.depth == self.scopes.depth;
        }

        /// `element` at the end of the element queue that is `list` from
        /// `start` on, unless it is there already: its first place invokes
        /// whatever waits when that turn comes, and leaves the second nothing.
        inline fn append(_: *Self, list: *std.ArrayListUnmanaged(Element), start: usize, element: Element) void {
            const items = list.items;
            if (items.len > start and items[items.len - 1] == element) return;
            list.appendAssumeCapacity(element);
        }

        /// Appropriate-queue step 1.4: invoke until the backup queue is empty,
        /// including elements appended by the callbacks being invoked.
        pub fn invokeBackup(self: *Self, context: anytype, comptime invoke: anytype) void {
            var index: usize = 0;
            while (index < self.backup.items.len) : (index += 1) self.invokeElement(self.backup.items[index], context, invoke);
            self.backup.clearRetainingCapacity();
            self.processing_backup = false;
        }

        /// The owner could not schedule the microtask; no callback owns it.
        pub fn cancelBackup(self: *Self) void {
            for (self.backup.items) |element| element.reactions.clear();
            self.backup.clearRetainingCapacity();
            self.processing_backup = false;
        }

        /// What an agent with nothing queued keeps of its arrays: a page that
        /// upgraded thousands of elements at once leaves no room for as many.
        const kept_capacity = 256;

        /// Nothing is queued and no scope is open: the arrays a burst grew go.
        pub fn trim(self: *Self) void {
            invariant.assert(self.scopes.depth == 0 and self.queued.items.len == 0 and self.backup.items.len == 0, @src());
            if (self.queued.capacity > kept_capacity) self.queued.clearAndFree(self.allocator);
            if (self.backup.capacity > kept_capacity) self.backup.clearAndFree(self.allocator);
        }

        fn invokeElement(_: *Self, element: Element, context: anytype, comptime invoke: anytype) void {
            // Invoke custom element reactions steps 1.1–1.2: take the first
            // reaction, invoke it, and look at the queue again after script.
            while (element.reactions.take()) |reaction| {
                var payload = reaction;
                defer payload.deinit();
                invoke(context, element, &payload);
            }
        }
    };
}
