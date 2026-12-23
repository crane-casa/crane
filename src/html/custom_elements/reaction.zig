//! Owned data for HTML §4.13.6 custom element reactions.
//!
//! A reaction keeps its definition, by count, and names the callback: a
//! definition's lifecycle callbacks never change once define() has made it, so
//! the standard's "callback function" of a callback reaction is read from it
//! when the reaction is invoked. Blink's reactions are the same
//! (custom_element_reaction.h: a Member<CustomElementDefinition>, whose
//! RunConnectedCallback each one's Invoke calls), and WebKit's name the callback
//! of their queue's interface (CustomElementReactionQueue.cpp). The functions
//! are kept as the definition's own (definition.zig `trace`), from the agent's
//! waiting work too (dom.custom_elements.Waiting). A strong handle a reaction
//! and a block for each were 2,000 of the instructions a connectedCallback cost
//! (lane ins653).
const std = @import("std");

pub const State = enum { undefined, failed, uncustomized, precustomized, custom };
pub const CallbackType = enum {
    connected,
    disconnected,
    adopted,
    connected_move,
    attribute_changed,
    form_associated,
    form_reset,
    form_disabled,
    form_state_restore,
};

pub fn Reaction(comptime runtime: type, comptime engine: type) type {
    const Definition = @import("definition.zig").Definition(runtime, engine);
    return struct {
        const Self = @This();
        /// OWNED, one count.
        definition: *Definition,
        /// The lifecycle callback to call; null for an upgrade reaction.
        callback: ?CallbackType,
        /// formDisabledCallback's argument.
        disabled: bool = false,
        /// What the arguments of the other callbacks that have some keep.
        kept: ?*Kept = null,

        pub const AttributeChangedArgs = struct {
            local_name: []const u8,
            old_value: ?[]const u8,
            new_value: ?[]const u8,
            namespace: ?[]const u8,
        };
        pub const AdoptedArgs = struct { old_document: *runtime.Instance, new_document: *runtime.Instance };
        pub const RestoreMode = enum { restore, autocomplete };
        pub const CallbackArgs = union(enum) {
            none: void,
            attribute_changed: AttributeChangedArgs,
            adopted: AdoptedArgs,
            form_associated: ?*runtime.Instance,
            form_disabled: bool,
            form_state_restore: struct { state: runtime.JSValue, mode: RestoreMode },
        };

        /// One block: this, and behind it the texts of an attribute's change.
        const Kept = struct {
            allocator: std.mem.Allocator,
            /// The block's bytes.
            size: usize,
            attribute: ?AttributeChangedArgs = null,
            /// The document an adopted element left and the one it is in: their
            /// wrappers, captured as it was adopted. A document's realm can end
            /// while the adopted element's lives, and a wrapper does not keep
            /// the native Instance.
            documents: ?[2]engine.Owned = null,
            /// formAssociatedCallback's form, captured as a wrapper before
            /// native adoption or teardown, or formStateRestoreCallback's state.
            value: ?engine.Owned = null,
            mode: RestoreMode = .restore,

            const alignment: std.mem.Alignment = .of(Kept);

            fn make(allocator: std.mem.Allocator, texts: usize) !*Kept {
                const size = @sizeOf(Kept) + texts;
                const memory = try allocator.alignedAlloc(u8, alignment, size);
                const self: *Kept = @ptrCast(memory.ptr);
                self.* = .{ .allocator = allocator, .size = size };
                return self;
            }

            fn ofAttribute(allocator: std.mem.Allocator, given: AttributeChangedArgs) !*Kept {
                const self = try make(allocator, given.local_name.len + lengthOf(given.old_value) + lengthOf(given.new_value) + lengthOf(given.namespace));
                var room: []u8 = self.block()[@sizeOf(Kept)..];
                self.attribute = .{
                    .local_name = copyInto(&room, given.local_name),
                    .old_value = if (given.old_value) |text| copyInto(&room, text) else null,
                    .new_value = if (given.new_value) |text| copyInto(&room, text) else null,
                    .namespace = if (given.namespace) |text| copyInto(&room, text) else null,
                };
                return self;
            }

            fn lengthOf(text: ?[]const u8) usize {
                return if (text) |bytes| bytes.len else 0;
            }

            /// `text` at the start of `room`, which begins after it from now on.
            fn copyInto(room: *[]u8, text: []const u8) []const u8 {
                const copy = room.*[0..text.len];
                @memcpy(copy, text);
                room.* = room.*[text.len..];
                return copy;
            }

            fn block(self: *Kept) []align(alignment.toByteUnits()) u8 {
                const start: [*]align(alignment.toByteUnits()) u8 = @ptrCast(self);
                return start[0..self.size];
            }

            fn deinit(self: *Kept) void {
                if (self.documents) |documents| for (documents) |document| document.release();
                if (self.value) |value| value.release();
                self.allocator.free(self.block());
            }
        };

        pub fn initUpgrade(definition: *Definition) Self {
            return .{ .definition = definition.retain(), .callback = null };
        }

        /// Takes independent copies of every argument before the mutation that
        /// enqueued them can invalidate their original storage. The caller has
        /// asked that `definition` has `kind` (`Definition.lifecycleCallback`).
        pub fn initCallback(allocator: std.mem.Allocator, realm: runtime.Context, definition: *Definition, kind: CallbackType, args: CallbackArgs) !Self {
            var self: Self = .{ .definition = definition, .callback = kind };
            switch (args) {
                .none => {},
                .attribute_changed => |attribute| self.kept = try Kept.ofAttribute(allocator, attribute),
                .adopted => |adopted| {
                    const old_document = try engine.retainValue(realm, .{ .instance = adopted.old_document });
                    errdefer old_document.release();
                    const new_document = try engine.retainValue(realm, .{ .instance = adopted.new_document });
                    errdefer new_document.release();
                    const kept = try Kept.make(allocator, 0);
                    kept.documents = .{ old_document, new_document };
                    self.kept = kept;
                },
                .form_associated => |form| if (form) |object| {
                    self.kept = try keepValue(allocator, realm, .{ .instance = object }, .restore);
                },
                .form_disabled => |disabled| self.disabled = disabled,
                .form_state_restore => |restore| self.kept = try keepValue(allocator, realm, restore.state, restore.mode),
            }
            // Counted last: nothing fails after it.
            _ = definition.retain();
            return self;
        }

        fn keepValue(allocator: std.mem.Allocator, realm: runtime.Context, value: runtime.JSValue, mode: RestoreMode) !*Kept {
            const held = try engine.retainValue(realm, value);
            errdefer held.release();
            const kept = try Kept.make(allocator, 0);
            kept.value = held;
            kept.mode = mode;
            return kept;
        }

        /// The function to call, BORROWED from the definition; null for an
        /// upgrade.
        pub fn callbackFunction(self: *const Self) ?engine.CallbackFunction {
            return self.definition.lifecycleCallback(self.callback orelse return null);
        }

        /// attributeChangedCallback's arguments, BORROWED.
        pub fn attributeChange(self: *const Self) ?AttributeChangedArgs {
            return (self.kept orelse return null).attribute;
        }

        /// adoptedCallback's two documents, BORROWED.
        pub fn adoptedValues(self: *const Self) ?[2]runtime.JSValue {
            const documents = (self.kept orelse return null).documents orelse return null;
            return .{ documents[0].value, documents[1].value };
        }

        /// formAssociatedCallback's form or formStateRestoreCallback's state,
        /// BORROWED.
        pub fn formValue(self: *const Self) runtime.JSValue {
            const kept = self.kept orelse return .null;
            return if (kept.value) |value| value.value else .null;
        }

        /// formStateRestoreCallback's second argument.
        pub fn restoreMode(self: *const Self) RestoreMode {
            return if (self.kept) |kept| kept.mode else .restore;
        }

        pub fn deinit(self: *Self) void {
            if (self.kept) |kept| kept.deinit();
            self.definition.deinit();
            self.* = undefined;
        }
    };
}
