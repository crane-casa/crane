//! Direct members: the DOM members that only read their object, which the binding answers with a function of the object
//! alone (lane bind621, GitHub #621; engines/v8 direct_members.zig says what the binding leaves out for them, and what
//! Gecko and WebKit do for the same members).
//!
//! An entry is a promise about the member's algorithm: it reads its object, or two nodes, and changes nothing a program
//! can see - no object made, no script run, no exception thrown. A member that does more in some states is one for the
//! rest: `matches` and `querySelector` with a selector that parses. IDL has no word for that - Gecko adds its own, [Pure] and
//! [Affects=Nothing] - so it is declared here, a member at a time. The promise is kept by the TYPE of what the impl
//! declares, `direct_<member>`:
//!
//!     fn (node: *const NodeBase) T                                 an attribute, or an operation with no argument
//!     fn (node: *const NodeBase, other: ?*const NodeBase) T        an operation with one `Node?` argument
//!     fn (node: *const NodeBase, text: *dom.CallText) T            an operation with one `DOMString` argument
//!     fn (node: *const NodeBase, index: u32) T                     an operation with one `unsigned long` argument
//!     fn (node: *const NodeBase, options: dom.Omitted) T           an operation with one optional argument, called without it
//!     fn (node: *const NodeBase, text: *dom.CallText, options: dom.Omitted) T   one with an optional argument after a string
//!     fn (state: *const State, input: dom.CallBytes, options: dom.Omitted) T   one whose first argument is a buffer or a view of one
//!     fn (object: *const runtime.Instance, data: dom.CallCharacters) T         one that reads its `DOMString`'s characters, not its text:
//!                                                                  T writes itself where the binding has room (dom.CallCharacters)
//!     fn (state: *const State, input: dom.CallString) dom.Utf8     one whose result the engine makes of the String that is its argument;
//!                                                                  and encodeInto(), which writes it into its second, a `dom.CallArray`
//!     fn (node: *const NodeBase, list: *dom.TextList) void         an operation with no argument whose result is a
//!                                                                  `sequence<DOMString>`, which the member writes
//!     fn (state: *const State, list: *dom.CallObjects) error{AskGeneric}!void    ... or a `sequence` of an interface (`listed_types`):
//!                                                                  the member says which objects, and the binding makes
//!                                                                  the Array, and the wrapper of each that has none
//!     fn (target: anytype, text: *dom.CallText, callback: runtime.BorrowedCallbackInterface, options: *const Dictionary) void
//!                                                                  addEventListener and removeEventListener, of a node or of
//!                                                                  an object with its State
//!     fn (target: *runtime.Instance, own: ?*const State, event: dom.WithState(Event.State), script: anytype) error{AskGeneric}!bool
//!                                                                  dispatchEvent, which runs script, in the bracket of
//!                                                                  the generic callback, `script` (`dispatches`)
//!     fn (node: *NodeBase, script: anytype) error{AskGeneric}!void click(), which has no argument and runs script too
//!     fn (object: dom.ToWrite(State), given: anytype, script: anytype) error{AskGeneric}!void
//!                                                                  abort(), whose one argument is any value, or none, and
//!                                                                  which runs script too
//!
//! - or, for an interface whose objects are no nodes, the same with `state: *const State`, its generated State, first; and for a
//! mixin of several of those, `object: *const runtime.Instance`.
//!
//! An operation that MAKES an object from nothing or from a text - a Range, a Text - says so (`Entry.makes`), and declares
//!
//!     fn (node: *const NodeBase) error{AskGeneric}!*runtime.Instance
//!     fn (node: *const NodeBase, text: *dom.CallText) error{AskGeneric}!*NodeBase
//!     fn (node: *const NodeBase, text: *dom.CallText) error{AskGeneric}!*runtime.Instance        what a search below the node finds
//!     fn (window: *const runtime.Instance, text: *dom.CallText) error{AskGeneric}!*runtime.Instance
//!     fn (node: *const NodeBase, other: *NodeBase, number: ?u32, filter: dom.Omitted) error{AskGeneric}!*runtime.Instance
//!                                                                                 a walker of the nodes below one: a `Node` and
//!                                                                                 an optional `unsigned long`, null where the
//!                                                                                 call has none
//!     fn (node: *const NodeBase, text: *dom.CallText, other: *NodeBase, resolver: dom.Omitted, number: ?u32, result: dom.Omitted)
//!         error{AskGeneric}!*runtime.Instance                                     what an expression gives of a node
//!                                                                                 (`document.evaluate()`)
//!
//! which answers the object it made, a node by its tree node, or `error.AskGeneric` with nothing made. The binding gives the
//! object its wrapper as the call's last step.
//!
//! One that makes a node, an element from a name or a node after another, says so too, and declares
//!
//!     fn (node: *const NodeBase, tag: dom.CallText.HtmlTag) error{AskGeneric}!*NodeBase
//!     fn (node: *const NodeBase, given: bool) error{AskGeneric}!*NodeBase                            one optional `boolean`,
//!                                                                                 false where the call has none
//!     fn (node: *const NodeBase, other: *const NodeBase, given: bool) error{AskGeneric}!*NodeBase    ... after a `Node`
//!
//! which answers the node it made, or `error.AskGeneric` with nothing made. A name that is none of HTML's tag names, exactly
//! as written, is the generic callback's, and so is a call that passes any of its other, optional arguments: the function is
//! not asked. The binding gives the node its wrapper as the
//! call's last step.
//!
//! A WRITER (lane ins653, GitHub #653) takes `node: *NodeBase`: it changes its node, where nothing is told of the change - no
//! script, no observer, no custom element - and an attribute's SETTER is an entry of its own (`Entry.setter`):
//!
//!     fn (node: *NodeBase, value: *dom.CallText) error{AskGeneric}!void           `direct_set_<attribute>`, of a `DOMString`
//!                                                                                 or a `DOMString?`, whose null is no String
//!     fn (node: *NodeBase, value: bool) error{AskGeneric}!void                    ... of a `boolean`, or `hidden`'s boolean
//!     fn (node: *NodeBase, name: *dom.CallText) error{AskGeneric}!void            an operation with one `DOMString` argument
//!     fn (node: *NodeBase, name: *dom.CallText, value: *dom.CallText) error{AskGeneric}!void         ... and with two
//!     fn (node: *NodeBase, other: *NodeBase) error{AskGeneric}!*NodeBase          an operation with one `Node` argument
//!     fn (node: *NodeBase, other: *NodeBase, child: ?*NodeBase) error{AskGeneric}!*NodeBase        ... and a `Node?`
//!     fn (node: *NodeBase, other: *NodeBase, child: *NodeBase) error{AskGeneric}!*NodeBase         ... and a `Node`
//!     fn (node: *NodeBase, nodes: *const dom.CallNodes) error{AskGeneric}!void    any number of `(Node or DOMString)`s, of
//!                                                                                 which the call has eight at most, or none
//!     fn (node: *NodeBase, options: *const Options) error{AskGeneric}!*NodeBase   an options object, whose members are all
//!                                                                                 data, of `made_with_options`: the answer is
//!                                                                                 a node made for the object, which has it
//!     fn (node: *NodeBase, offset: u32) error{AskGeneric}!*NodeBase               an `unsigned long`: the answer is a node that
//!                                                                                 the change made (`splitText()`, GitHub #1063)
//!
//! and, for an interface whose objects are no nodes, `state: *State` first, its generated State:
//!
//!     fn (state: *State, node: *NodeBase) error{AskGeneric}!void                  `direct_set_<attribute>`, of a `Node`
//!     fn (state: *State, texts: *const dom.CallTexts) error{AskGeneric}!void      any number of `DOMString`s, of which the call
//!                                                                                 has one to eight
//!     fn (state: *State, text: *dom.CallText, other: *dom.CallText) error{AskGeneric}!bool        two of them
//!     fn (state: *State, text: *dom.CallText, force: ?bool) error{AskGeneric}!bool        a `DOMString` and an optional
//!                                                                                 `boolean`, null where the call has none
//!     fn (state: *State) error{AskGeneric}!?*const NodeBase                       an operation with no argument that takes its
//!                                                                                 object to another node (GitHub #785)
//!     fn (state: *State, node: *NodeBase) error{AskGeneric}!void                  one that takes it to a `Node`,
//!     fn (state: *State, node: *NodeBase, offset: u32) error{AskGeneric}!void     ... and an `unsigned long` there, a range's
//!                                                                                 boundary point
//!     fn (state: *State, given: ?bool) error{AskGeneric}!void                     one optional `boolean`, null where the call has
//!                                                                                 none
//!     fn (object: dom.ToWrite(State), node: *NodeBase, options: *const Options) error{AskGeneric}!void    a `Node` and an
//!                                                                                 optional options object, whose members are
//!                                                                                 all data, of `options_after_a_node`: with no
//!                                                                                 member where the call has none (GitHub #947)
//!     fn (object: dom.ToWrite(State), target: *NodeBase) error{AskGeneric}!void    one `Element`, given as its node: the member asks
//!                                                                                 whether it is one's
//!     fn (object: dom.ToWrite(State), target: *NodeBase, options: dom.Omitted) error{AskGeneric}!void    ... with an optional argument
//!                                                                                 after it, called without
//!
//! The setter of an attribute that reflects a content attribute has no entry: codegen writes it from the IDL (writer.zig
//! writeReflectingSetters, dom.reflection.directSetter), with an integer for its value too.
//!
//! A `*NodeBase` a writer answers with is an argument, whose value the binding hands back: the last of the two nodes a member
//! takes, else the first. It is the one thing such a member returns, and nothing after the write can fail.
//!
//! It asks everything that can say no, and takes every byte it needs, BEFORE its first write: `error.AskGeneric` means that
//! nothing was done, and the generic callback does all of it. A String, a number and a boolean are the values whose conversion
//! to a text runs no script, so an argument that is any other is the generic callback's (`(TrustedType or DOMString)`'s first
//! half too).
//!
//! An interface's indexed getter that gives nodes may answer for the WHOLE list too (`Entry.whole`; GitHub #864), which script asks for when it
//! makes an Array of the list or looks a node up in it (engines/v8 list_arrays.zig). Beside `direct_<member>` its impl declares
//!
//!     fn (state: *const State, from: u32, nodes: []*const NodeBase) u32           `direct_<member>_run`: the items from an index on, as many
//!                                                                                 as there is room for, and how many it wrote
//!     fn (state: *const State, node: *const NodeBase, from: u32) error{AskGeneric}!?u32
//!                                                                                 `direct_<member>_place`: the first index from one on
//!                                                                                 whose item is the node, null for none
//!
//! which say what the member says of each index, in order. A run ends where the member would answer `error.AskGeneric` or null: the binding
//! asks for the item after it as script does.
//!
//! A CONSTRUCTOR whose first argument is a string and that asks for no other is answered so too when its interface is in
//! `constructors`, for a call that gives the string: its impl declares
//!
//!     fn (realm: runtime.Context, text: *dom.CallText, init: ?*const Init) error{AskGeneric}!*runtime.Instance
//!
//! `direct_constructor`, which makes the object the constructor steps make with no other argument passed, or answers
//! `error.AskGeneric` with nothing made. The binding ties the object V8 made to it as the call's last step. `Init` is the
//! dictionary its second, optional argument converts to, all of whose members are booleans, numbers and `any`s; null when it
//! was not passed. What an `any` holds is lent for the call. An impl whose dictionary has others leaves the parameter out: a
//! call that has options is then the generic callback's. One whose one argument is a callback function of
//! `constructor_callbacks` declares
//!
//!     fn (realm: runtime.Context, callback: runtime.BorrowedCallbackFunction) error{AskGeneric}!*runtime.Instance
//!
//! and is given a callable, lent for the call (GitHub #947). One whose arguments are two optional strings declares
//!
//!     fn (realm: runtime.Context, first: ?*const dom.CallText, second: ?*const dom.CallText) error{AskGeneric}!*runtime.Instance
//!
//! where null is one that the call does not give (GitHub #928).
//!
//! A CONSTRUCTOR is answered so too when its interface is in `plain_constructors`, with no function of the impl's own: the
//! binding calls the generated `call_constructor` outside its bracket, for a call that gives it strings for strings, plain arrays of them
//! for a sequence of what may be one, integers
//! for numbers and options objects that are plain data - or nothing. An interface is in the list when its steps make the
//! object, write it, and do nothing else: they run no script, wrap nothing - not `this` either -, keep no value of the
//! engine's, and one that fails has left nothing. (The generic callback runs them again then, and throws.) One that has a
//! `direct_constructor` as well is asked for that first.
//!
//! T is a boolean, an integer, `?*const NodeBase`, `?*const runtime.Instance`, `[]const u8` (or null for `DOMString?`),
//! a `runtime.JSValue` that the object holds - an event's `detail`, a custom element's constructor, or undefined - or
//! nothing, or an error union of one with `error.AskGeneric` for a state the generic callback should answer. A text is BORROWED: an argument's for the
//! call, a result's from the node, whose bytes the binding hands to script before anything else runs. It is given
//! nothing to make an object or run script with. A member with an
//! entry and no such function does not compile.
//!
//! Codegen writes each entry beside the member's other delegates - in its definer's own module, and by alias in every
//! interface that includes a mixin's - and refuses one whose IDL asks for a step the direct path leaves out (`refusal`).
//! An anonymous getter is listed by its delegate's name, `getter`, `getter__1` (`memberName`). The direct member of an interface's
//! indexed or named getter answers `list[i]` and `map.name` too (engines/v8 interface.zig): so it answers null where the
//! object has no such property, and only there.
//! An attribute that reflects a content attribute (dom.reflection.Direct) or is its object's State's field (field_attributes.zig)
//! is a direct member with no entry here. An entry that names no member of its definer writes nothing: a generation over part of the IDL - every codegen test's
//! - has a `Node` of its own. tests/html/bind621_direct_members_test.zig counts a call of each entry, over the whole.

const std = @import("std");
const types = @import("types.zig");
const same_object_children = @import("same_object_children.zig");
const special_operations = @import("special_operations.zig");

pub const Entry = struct {
    /// The interface or mixin that declares the member.
    definer: []const u8,
    member: []const u8,
    /// The member is an operation that makes the object it answers.
    makes: bool = false,
    /// The attribute's setter, `direct_set_<member>`; its getter is an entry of its own.
    setter: bool = false,
    /// The member is an indexed getter whose impl answers for its whole list as well: `direct_<member>_run` and `direct_<member>_place`.
    whole: bool = false,
    /// Of a namespace's operation: its second overload, with another count of arguments, is a direct member too, `direct_<member>__1`.
    second_overload: bool = false,
};

/// Several members of `definer`.
fn of(comptime definer: []const u8, comptime members: []const []const u8) [members.len]Entry {
    var list: [members.len]Entry = undefined;
    for (&list, members) |*entry, member| entry.* = .{ .definer = definer, .member = member };
    return list;
}

/// The operations of a namespace that the binding answers of the call's arguments alone, for there is no object to ask (engines/v8
/// direct_members.zig `answerWithNoObject`; GitHub #971). The namespace's impl declares `direct_<operation>`:
///
///     fn (text: *dom.CallText, other: *dom.CallText) error{AskGeneric}!bool
///     fn (text: *dom.CallText) error{AskGeneric}!bool
///     fn (data: dom.CallCharacters) error{AskGeneric}!T       T writes itself where the binding has room, as an object's member's does
///
/// `error.AskGeneric` is the generic callback's to answer, and so is a call with a number of arguments that no direct member has.
pub const of_namespaces = [_]Entry{
    .{ .definer = "CSS", .member = "escape" },
    .{ .definer = "CSS", .member = "supports", .second_overload = true },
};

/// The static operations that the binding answers of the realm the call runs in and its argument, a list of objects (engines/v8
/// direct_members.zig `answerOfList`; GitHub #927). The interface's impl declares `direct_static_<operation>`:
///
///     fn (realm: runtime.Context, objects: []const dom.WithState(State)) error{AskGeneric}!*runtime.Instance
///
/// of an operation with one argument, a `sequence` of an interface, that makes the object it answers. `error.AskGeneric` is the generic
/// callback's to answer, with nothing made, and so is every argument but an Array that iterates by default and holds a few objects of that
/// interface.
pub const statics = [_]Entry{
    .{ .definer = "AbortSignal", .member = "any" },
};

pub const entries = [_]Entry{
    .{ .definer = "Node", .member = "nodeType" },
    .{ .definer = "Node", .member = "isConnected" },
    .{ .definer = "Node", .member = "ownerDocument" },
    .{ .definer = "Node", .member = "parentNode" },
    .{ .definer = "Node", .member = "parentElement" },
    .{ .definer = "Node", .member = "firstChild" },
    .{ .definer = "Node", .member = "lastChild" },
    .{ .definer = "Node", .member = "previousSibling" },
    .{ .definer = "Node", .member = "nextSibling" },
    .{ .definer = "Node", .member = "hasChildNodes" },
    .{ .definer = "Node", .member = "isSameNode" },
    .{ .definer = "Node", .member = "contains" },
    .{ .definer = "Node", .member = "compareDocumentPosition" },
    .{ .definer = "Node", .member = "nodeValue" },
    .{ .definer = "Node", .member = "nodeValue", .setter = true },
    .{ .definer = "Node", .member = "textContent" },
    .{ .definer = "Node", .member = "textContent", .setter = true },
    .{ .definer = "Node", .member = "nodeName" },
    .{ .definer = "Node", .member = "getRootNode" },
    .{ .definer = "Node", .member = "appendChild" },
    .{ .definer = "Node", .member = "insertBefore" },
    .{ .definer = "Node", .member = "removeChild" },
    .{ .definer = "Node", .member = "replaceChild" },
    .{ .definer = "Node", .member = "cloneNode", .makes = true },
    .{ .definer = "CharacterData", .member = "data" },
    .{ .definer = "CharacterData", .member = "data", .setter = true },
    .{ .definer = "CharacterData", .member = "length" },
    .{ .definer = "Text", .member = "splitText" },
    .{ .definer = "ChildNode", .member = "remove" },
    .{ .definer = "ChildNode", .member = "before" },
    .{ .definer = "ChildNode", .member = "after" },
    .{ .definer = "ChildNode", .member = "replaceWith" },
    .{ .definer = "ParentNode", .member = "firstElementChild" },
    .{ .definer = "ParentNode", .member = "lastElementChild" },
    .{ .definer = "ParentNode", .member = "childElementCount" },
    .{ .definer = "ParentNode", .member = "querySelector" },
    .{ .definer = "ParentNode", .member = "querySelectorAll", .makes = true },
    .{ .definer = "ParentNode", .member = "append" },
    .{ .definer = "ParentNode", .member = "prepend" },
    .{ .definer = "ParentNode", .member = "replaceChildren" },
    .{ .definer = "NonDocumentTypeChildNode", .member = "previousElementSibling" },
    .{ .definer = "NonDocumentTypeChildNode", .member = "nextElementSibling" },
    .{ .definer = "NonElementParentNode", .member = "getElementById" },
    .{ .definer = "Element", .member = "id" },
    .{ .definer = "Element", .member = "id", .setter = true },
    .{ .definer = "Element", .member = "className" },
    .{ .definer = "Element", .member = "className", .setter = true },
    .{ .definer = "Element", .member = "slot" },
    .{ .definer = "Element", .member = "slot", .setter = true },
    .{ .definer = "Element", .member = "attachShadow" },
    .{ .definer = "Element", .member = "localName" },
    .{ .definer = "Element", .member = "tagName" },
    .{ .definer = "Element", .member = "namespaceURI" },
    .{ .definer = "Element", .member = "prefix" },
    .{ .definer = "Element", .member = "shadowRoot" },
    .{ .definer = "Element", .member = "hasAttributes" },
    .{ .definer = "Element", .member = "getAttribute" },
    .{ .definer = "Element", .member = "getAttributeNames" },
    .{ .definer = "Element", .member = "hasAttribute" },
    .{ .definer = "Element", .member = "setAttribute" },
    .{ .definer = "Element", .member = "removeAttribute" },
    .{ .definer = "Element", .member = "toggleAttribute" },
    .{ .definer = "Element", .member = "insertAdjacentText" },
    .{ .definer = "Element", .member = "matches" },
    .{ .definer = "Element", .member = "closest" },
    .{ .definer = "Element", .member = "getElementsByTagName" },
    .{ .definer = "Element", .member = "getElementsByClassName" },
    .{ .definer = "HTMLElement", .member = "title", .setter = true },
    .{ .definer = "HTMLElement", .member = "hidden", .setter = true },
    .{ .definer = "HTMLInputElement", .member = "checked", .setter = true },
    .{ .definer = "HTMLInputElement", .member = "type", .setter = true },
    .{ .definer = "Document", .member = "title", .setter = true },
    .{ .definer = "HTMLElement", .member = "dir" },
    .{ .definer = "HTMLElement", .member = "hidden" },
    .{ .definer = "HTMLElement", .member = "click" },
    .{ .definer = "HTMLOrSVGOrMathMLElement", .member = "tabIndex" },
    .{ .definer = "HTMLInputElement", .member = "checked" },
    .{ .definer = "HTMLInputElement", .member = "indeterminate" },
    .{ .definer = "HTMLInputElement", .member = "type" },
    .{ .definer = "HTMLInputElement", .member = "value" },
    .{ .definer = "HTMLTemplateElement", .member = "content" },
    .{ .definer = "Document", .member = "documentElement" },
    .{ .definer = "Document", .member = "head" },
    .{ .definer = "Document", .member = "body" },
    .{ .definer = "Document", .member = "createElement", .makes = true },
    .{ .definer = "Document", .member = "createElementNS", .makes = true },
    .{ .definer = "Document", .member = "importNode", .makes = true },
    .{ .definer = "Document", .member = "createTextNode", .makes = true },
    .{ .definer = "Document", .member = "createComment", .makes = true },
    .{ .definer = "Document", .member = "createDocumentFragment", .makes = true },
    .{ .definer = "Document", .member = "createAttribute", .makes = true },
    .{ .definer = "Document", .member = "createAttributeNS", .makes = true },
    .{ .definer = "Document", .member = "createRange", .makes = true },
    .{ .definer = "Document", .member = "createNodeIterator", .makes = true },
    .{ .definer = "Document", .member = "createTreeWalker", .makes = true },
    .{ .definer = "Range", .member = "cloneContents", .makes = true },
    .{ .definer = "Document", .member = "createEvent", .makes = true },
    .{ .definer = "Window", .member = "matchMedia", .makes = true },
    .{ .definer = "XPathEvaluatorBase", .member = "evaluate", .makes = true },
    .{ .definer = "Document", .member = "getElementsByName" },
    .{ .definer = "Document", .member = "getElementsByTagName" },
    .{ .definer = "Document", .member = "getElementsByClassName" },
    .{ .definer = "NodeList", .member = "length" },
    .{ .definer = "NodeList", .member = "item", .whole = true },
    .{ .definer = "HTMLCollection", .member = "length" },
    .{ .definer = "HTMLCollection", .member = "item", .whole = true },
    .{ .definer = "HTMLCollection", .member = "namedItem" },
    .{ .definer = "HTMLFormControlsCollection", .member = "namedItem" },
    .{ .definer = "HTMLFormElement", .member = "length" },
    .{ .definer = "HTMLFormElement", .member = "getter" },
    .{ .definer = "HTMLFormElement", .member = "getter__1" },
    .{ .definer = "NamedNodeMap", .member = "length" },
    .{ .definer = "NamedNodeMap", .member = "item" },
    .{ .definer = "NamedNodeMap", .member = "getNamedItem" },
    .{ .definer = "DOMStringMap", .member = "getter" },
    .{ .definer = "DOMStringMap", .member = "setter" },
    .{ .definer = "DOMTokenList", .member = "length" },
    .{ .definer = "DOMTokenList", .member = "value" },
    .{ .definer = "DOMTokenList", .member = "item" },
    .{ .definer = "DOMTokenList", .member = "contains" },
    .{ .definer = "DOMTokenList", .member = "add" },
    .{ .definer = "DOMTokenList", .member = "remove" },
    .{ .definer = "DOMTokenList", .member = "toggle" },
    .{ .definer = "DOMTokenList", .member = "replace" },
    .{ .definer = "Storage", .member = "length" },
    .{ .definer = "Storage", .member = "key" },
    .{ .definer = "Storage", .member = "getItem" },
    .{ .definer = "AbortController", .member = "abort" },
    .{ .definer = "AbortSignal", .member = "aborted" },
    .{ .definer = "AbortSignal", .member = "reason" },
    .{ .definer = "AbortSignal", .member = "throwIfAborted" },
    .{ .definer = "EventTarget", .member = "addEventListener" },
    .{ .definer = "EventTarget", .member = "removeEventListener" },
    .{ .definer = "EventTarget", .member = "dispatchEvent" },
    .{ .definer = "Event", .member = "type" },
    .{ .definer = "Event", .member = "target" },
    .{ .definer = "Event", .member = "srcElement" },
    .{ .definer = "Event", .member = "currentTarget" },
    .{ .definer = "Event", .member = "eventPhase" },
    .{ .definer = "Event", .member = "cancelBubble" },
    .{ .definer = "Event", .member = "returnValue" },
    .{ .definer = "Event", .member = "defaultPrevented" },
    .{ .definer = "Event", .member = "isTrusted" },
    .{ .definer = "Event", .member = "timeStamp" },
    .{ .definer = "Event", .member = "stopPropagation" },
    .{ .definer = "Event", .member = "stopImmediatePropagation" },
    .{ .definer = "Event", .member = "preventDefault" },
} ++
    // Where an element is, and how large. A read that has to bring style up to date first is the generic callback's.
    [_]Entry{ .{ .definer = "Element", .member = "getClientRects", .makes = true }, .{ .definer = "Element", .member = "getBoundingClientRect", .makes = true }, .{ .definer = "DOMQuad", .member = "getBounds", .makes = true } } ++
    of("Element", &.{ "scrollWidth", "scrollHeight", "clientTop", "clientLeft", "clientWidth", "clientHeight" }) ++
    of("HTMLElement", &.{ "offsetParent", "offsetTop", "offsetLeft", "offsetWidth", "offsetHeight" }) ++
    of("DOMRectList", &.{"length"}) ++
    of("ResizeObserver", &.{ "observe", "unobserve", "disconnect" }) ++
    of("IntersectionObserver", &.{ "observe", "unobserve", "disconnect" }) ++
    // The nodes and the words of what a page observes and walks.
    [_]Entry{.{ .definer = "TreeWalker", .member = "currentNode", .setter = true }} ++
    of("MutationRecord", &.{ "type", "target" }) ++
    of("MutationObserver", &.{ "observe", "takeRecords" }) ++
    of("Event", &.{ "composedPath", "initEvent" }) ++
    of("TreeWalker", &.{ "root", "currentNode", "parentNode", "firstChild", "lastChild", "previousSibling", "nextSibling", "previousNode", "nextNode" }) ++
    of("NodeIterator", &.{ "root", "referenceNode", "pointerBeforeReferenceNode", "nextNode", "previousNode" }) ++
    of("XPathResult", &.{ "resultType", "numberValue", "stringValue", "booleanValue", "singleNodeValue", "invalidIteratorState", "snapshotLength", "iterateNext", "snapshotItem" }) ++
    // What a page asks of its window, its document, its history and its clock.
    of("Window", &.{ "name", "innerWidth", "innerHeight", "outerWidth", "outerHeight", "screenX", "screenY", "screenLeft", "screenTop", "scrollX", "scrollY", "pageXOffset", "pageYOffset", "devicePixelRatio", "location", "parent", "top", "length", "history", "navigation", "customElements", "event", "getSelection" }) ++
    of("Document", &.{ "URL", "documentURI", "compatMode", "characterSet", "charset", "inputEncoding", "contentType", "referrer", "readyState", "title", "hidden", "visibilityState", "hasFocus", "defaultView", "getSelection" }) ++
    of("DocumentOrShadowRoot", &.{ "activeElement", "adoptedStyleSheets" }) ++
    of("History", &.{ "length", "state" }) ++
    of("Performance", &.{ "now", "timeOrigin" }) ++
    of("TextDecoder", &.{"decode"}) ++ of("TextEncoder", &.{ "encode", "encodeInto" }) ++ of("WindowOrWorkerGlobalScope", &.{ "atob", "btoa" }) ++
    of("MediaQueryList", &.{ "media", "matches" }) ++
    of("CSSStyleSheet", &.{ "cssRules", "rules" }) ++ of("CSSRuleList", &.{ "length", "item" }) ++ of("CSSRule", &.{ "type", "parentRule", "parentStyleSheet" }) ++ of("CSSStyleRule", &.{ "selectorText", "style" }) ++
    of("Location", &.{ "href", "origin", "protocol", "host", "hostname", "port", "pathname", "search", "hash" }) ++
    of("Navigator", &.{"maxTouchPoints"}) ++
    of("NavigatorCookies", &.{"cookieEnabled"}) ++
    of("NavigatorID", &.{ "appCodeName", "appName", "appVersion", "platform", "product", "productSub", "userAgent", "vendor", "vendorSub", "oscpu" }) ++
    of("NavigatorOnLine", &.{"onLine"}) ++
    of("CustomElementRegistry", &.{"get"}) ++
    // What a page reads of a form's controls.
    of("HTMLButtonElement", &.{ "form", "type" }) ++
    of("HTMLFieldSetElement", &.{"form"}) ++
    of("HTMLFormElement", &.{"action"}) ++
    of("Slottable", &.{"assignedSlot"}) ++
    of("HTMLInputElement", &.{ "form", "selectionStart", "selectionEnd", "willValidate", "checkValidity", "validationMessage" }) ++
    of("HTMLObjectElement", &.{"form"}) ++
    of("HTMLOptionElement", &.{ "form", "label", "selected", "value", "text", "index" }) ++
    of("HTMLOutputElement", &.{"form"}) ++
    of("HTMLOptionsCollection", &.{"length"}) ++
    of("HTMLSelectElement", &.{ "form", "type", "length", "selectedIndex", "value", "item", "willValidate", "checkValidity", "validationMessage" }) ++
    of("HTMLTextAreaElement", &.{ "form", "type", "value", "textLength", "selectionStart", "selectionEnd", "willValidate", "checkValidity", "validationMessage" }) ++
    of("ValidityState", &.{ "valueMissing", "typeMismatch", "patternMismatch", "tooLong", "tooShort", "rangeUnderflow", "rangeOverflow", "stepMismatch", "badInput", "customError", "valid" }) ++
    // What it reads of a node and of the parts of a tree beside its elements.
    of("Node", &.{ "baseURI", "isEqualNode" }) ++
    of("Attr", &.{ "namespaceURI", "prefix", "localName", "name", "value", "ownerElement" }) ++
    [_]Entry{.{ .definer = "Attr", .member = "value", .setter = true }} ++
    of("ShadowRoot", &.{ "host", "mode" }) ++
    of("AbstractRange", &.{ "startContainer", "startOffset", "endContainer", "endOffset", "collapsed" }) ++
    of("Range", &.{ "setStart", "setEnd", "setStartBefore", "setStartAfter", "setEndBefore", "setEndAfter", "selectNode", "selectNodeContents", "collapse", "commonAncestorContainer", "serialize" }) ++
    of("HTMLImageElement", &.{ "complete", "currentSrc" }) ++
    // What it asks a request, an answer and a file for.
    of("Request", &.{ "method", "url", "destination", "referrer", "referrerPolicy", "mode", "credentials", "cache", "redirect", "integrity", "keepalive" }) ++
    of("Response", &.{ "type", "url", "redirected", "status", "ok", "statusText" }) ++
    of("Headers", &.{ "get", "has" }) ++
    of("URLSearchParams", &.{ "get", "has", "size" }) ++
    of("FormData", &.{ "get", "has" }) ++
    of("Blob", &.{ "size", "type" }) ++
    of("File", &.{ "name", "lastModified", "webkitRelativePath" }) ++
    // URLs. A [ReflectURL] attribute is one with no entry (dom.reflection.Direct).
    of("URL", &.{ "href", "origin", "protocol", "username", "password", "host", "hostname", "port", "pathname", "search", "hash" }) ++
    of("WorkerLocation", &.{ "href", "origin", "protocol", "host", "hostname", "port", "pathname", "search", "hash" }) ++
    of("HyperlinkElementUtils", &.{ "origin", "protocol", "username", "password", "host", "hostname", "port", "pathname", "search", "hash" }) ++
    of("HTMLHyperlinkElementUtils", &.{"href"}) ++
    of("HTMLScriptElement", &.{"src"}) ++
    // What an event was initialized to, for the attributes that are no field of its State (field_attributes.zig).
    of("AnimationEvent", &.{ "animationName", "pseudoElement" }) ++
    of("CloseEvent", &.{"reason"}) ++
    of("CompositionEvent", &.{"data"}) ++
    of("CustomEvent", &.{"detail"}) ++
    of("DataTransfer", &.{"types"}) ++
    of("DOMException", &.{ "name", "message", "code" }) ++
    of("ErrorEvent", &.{ "message", "filename", "lineno", "colno" }) ++
    of("FocusEvent", &.{"relatedTarget"}) ++
    of("HashChangeEvent", &.{ "oldURL", "newURL" }) ++
    of("InputEvent", &.{ "data", "isComposing", "inputType" }) ++
    of("MessageEvent", &.{"data"}) ++
    of("KeyboardEvent", &.{ "key", "code", "location", "ctrlKey", "shiftKey", "altKey", "metaKey", "repeat", "isComposing", "charCode", "keyCode" }) ++
    of("MouseEvent", &.{"relatedTarget"}) ++
    of("StorageEvent", &.{ "key", "oldValue", "newValue", "url", "storageArea" }) ++
    of("SubmitEvent", &.{"submitter"}) ++
    of("TextEvent", &.{"data"}) ++
    of("ToggleEvent", &.{ "oldState", "newState" }) ++
    of("TransitionEvent", &.{ "propertyName", "pseudoElement" }) ++
    // What is made of a rectangle's numbers and of a matrix's, and the elements that have two names.
    of("DOMRectReadOnly", &.{ "top", "right", "bottom", "left" }) ++
    of("DOMMatrixReadOnly", &.{ "a", "b", "c", "d", "e", "f", "isIdentity" }) ++
    of("DOMMatrix", &.{ "a", "b", "c", "d", "e", "f" });

/// The interfaces whose constructor the binding answers with their impl's `direct_constructor`.
pub const constructors = [_][]const u8{
    "Event",
    "CustomEvent",
    // Those whose attributes are 0, false, null and "" of themselves, which their State is made with, or nearly all of them.
    "UIEvent",
    "MouseEvent",
    "PointerEvent",
    "FocusEvent",
    "WheelEvent",
    "KeyboardEvent",
    "InputEvent",
    "ProgressEvent",
    "CompositionEvent",
    // Nodes, of their data.
    "Comment",
    "Text",
    // Of the function they call.
    "MutationObserver",
    "ResizeObserver",
    // Of a message and a name.
    "DOMException",
};

/// The callback functions that a direct constructor may be given for its one argument.
const constructor_callbacks = [_][]const u8{ "MutationCallback", "ResizeObserverCallback" };

/// The interfaces whose constructor the binding answers with their generated `call_constructor` when what it is given is plain.
pub const plain_constructors = [_][]const u8{
    "AbortController", "DataTransfer",              "DocumentFragment",     "DOMMatrix",     "DOMMatrixReadOnly", "DOMParser", "DOMPoint",    "DOMPointReadOnly", "DOMRect",       "DOMRectReadOnly",
    "EventTarget",     "FileReader",                "FormData",             "Headers",       "Path2D",            "Range",     "TextDecoder", "TextEncoder",      "XMLSerializer", "XPathEvaluator",
    "StaticRange",     "ByteLengthQueuingStrategy", "CountQueuingStrategy", "CSSStyleSheet", "URLSearchParams",
    // Events with options: the ones with a type alone have a `direct_constructor`.
      "UIEvent",   "FocusEvent",  "MouseEvent",       "WheelEvent",    "PointerEvent",
    "KeyboardEvent",   "InputEvent",                "CompositionEvent",     "ProgressEvent",
    // Of its two ports, on a channel of their own.
    "MessageChannel",
    // Of plain texts.
       "Blob",
    // Of a text, or of nothing.
         "Response",
};

/// The interfaces whose objects have no state (engines/v8 stateless_objects.zig, GitHub #1013): the constructor steps are to
/// do nothing, and every member is a function of its arguments and of the realm the object is of. The binding makes no native
/// half for an object of one, and one instance in each realm stands for all of them: so nothing that a member writes may be in
/// the State, and no member may hand out the object itself or tie anything to it.
pub const stateless = [_][]const u8{ "DOMParser", "FileReaderSync", "TextEncoder", "XMLSerializer", "XPathEvaluator" };

/// An interface whose objects' state is a few numbers (engines/v8 number_objects.zig, GitHub #1041): the engine's own object has them, and
/// nothing is beside it until something asks for the object as such. Each attribute is one of the numbers, or has a direct member that makes
/// it of them; a setter writes one of the numbers, and an object that any other setter wrote has an instance. An interface that inherits
/// one of these is one too, of the same numbers.
pub const OfNumbers = struct {
    interface: []const u8,
    /// Its numbers, where they are others than the ones its constructor takes. The impl says then which ones a constructor's object is
    /// (`numbers_constructor`).
    numbers: []const Number = &.{},
    /// What else its State has: the same in every object that is numbers alone.
    beside: []const Number = &.{},

    /// An attribute, and what it is in an object that was given nothing.
    pub const Number = struct {
        name: []const u8,
        value: union(enum) { number: u1, flag: bool },
        /// Another attribute that is the same number.
        alias: ?[]const u8 = null,
    };

    /// `interface`'s in `list`.
    pub fn of(list: []const OfNumbers, interface: []const u8) ?OfNumbers {
        for (list) |one| if (std.mem.eql(u8, one.interface, interface)) return one;
        return null;
    }
};

/// A 2D matrix is six numbers, its `is2D` and ten elements that every one of them has (Geometry Interfaces 1 6.3 "create a 2d matrix").
const matrix_numbers = [_]OfNumbers.Number{
    .{ .name = "m11", .value = .{ .number = 1 }, .alias = "a" }, .{ .name = "m12", .value = .{ .number = 0 }, .alias = "b" },
    .{ .name = "m21", .value = .{ .number = 0 }, .alias = "c" }, .{ .name = "m22", .value = .{ .number = 1 }, .alias = "d" },
    .{ .name = "m41", .value = .{ .number = 0 }, .alias = "e" }, .{ .name = "m42", .value = .{ .number = 0 }, .alias = "f" },
};
const matrix_beside = [_]OfNumbers.Number{
    .{ .name = "m13", .value = .{ .number = 0 } }, .{ .name = "m14", .value = .{ .number = 0 } },   .{ .name = "m23", .value = .{ .number = 0 } },
    .{ .name = "m24", .value = .{ .number = 0 } }, .{ .name = "m31", .value = .{ .number = 0 } },   .{ .name = "m32", .value = .{ .number = 0 } },
    .{ .name = "m33", .value = .{ .number = 1 } }, .{ .name = "m34", .value = .{ .number = 0 } },   .{ .name = "m43", .value = .{ .number = 0 } },
    .{ .name = "m44", .value = .{ .number = 1 } }, .{ .name = "is2D", .value = .{ .flag = true } },
};

pub const of_numbers = [_]OfNumbers{
    .{ .interface = "DOMMatrix", .numbers = &matrix_numbers, .beside = &matrix_beside },
    .{ .interface = "DOMMatrixReadOnly", .numbers = &matrix_numbers, .beside = &matrix_beside },
    .{ .interface = "DOMPoint" },
    .{ .interface = "DOMPointReadOnly" },
    .{ .interface = "DOMRect" },
    .{ .interface = "DOMRectReadOnly" },
};

/// The most numbers an object of one has.
pub const most_numbers = 6;

/// The operations of an interface whose objects are numbers that its impl has as functions of the numbers too (`numbers_<operation>`,
/// each name without its delegate's `call_`, so `static_fromRect` for a static one): of an object that is numbers alone the binding answers
/// them so, and one that makes an object makes it of the numbers that the function returns (engines/v8 number_operations.zig).
pub const NumberOperations = struct { interface: []const u8, operations: []const []const u8 };

pub const number_operations = [_]NumberOperations{
    .{ .interface = "DOMMatrix", .operations = &.{ "static_fromMatrix", "multiplySelf", "preMultiplySelf", "translateSelf", "scaleSelf", "scale3dSelf", "rotateSelf", "rotateFromVectorSelf", "rotateAxisAngleSelf", "skewXSelf", "skewYSelf", "invertSelf" } },
    .{ .interface = "DOMMatrixReadOnly", .operations = &.{ "static_fromMatrix", "translate", "scale", "scaleNonUniform", "scale3d", "rotate", "rotateFromVector", "rotateAxisAngle", "skewX", "skewY", "multiply", "flipX", "flipY", "inverse", "transformPoint" } },
    .{ .interface = "DOMPoint", .operations = &.{"static_fromPoint"} },
    .{ .interface = "DOMPointReadOnly", .operations = &.{ "static_fromPoint", "matrixTransform" } },
    .{ .interface = "DOMRect", .operations = &.{"static_fromRect"} },
    .{ .interface = "DOMRectReadOnly", .operations = &.{"static_fromRect"} },
};

pub fn hasConstructor(list: []const []const u8, interface: []const u8) bool {
    for (list) |name| if (std.mem.eql(u8, name, interface)) return true;
    return false;
}

/// Why the interface whose own constructors are `own` cannot have a direct one, or null when it can.
pub fn constructorRefusal(own: []const types.Constructor) ?[]const u8 {
    if (own.len != 1) return "it has not one constructor";
    for (own[0].extAttrs) |ext| if (std.mem.eql(u8, ext.name, "HTMLConstructor")) return "its constructor's steps are HTML's";
    const arguments = own[0].arguments;
    if (arguments.len == 0) return "its constructor takes no argument";
    for (constructor_callbacks) |name| if (takesPlain(arguments[0], name) and !arguments[0].optional and !arguments[0].variadic)
        return if (arguments.len == 1) null else "it takes another argument after its callback";
    for (arguments, 0..) |argument, i| {
        if (i == 0) {
            if (argument.variadic or argument.idlType.nullable or argument.extAttrs.len != 0 or !std.mem.eql(u8, argument.idlType.type, "DOMString")) return "its first argument is not a `DOMString`";
        } else if (!argument.optional) return "it takes more than one required argument";
    }
    return null;
}

/// Why the constructor of the interface whose own constructors are `own` cannot be answered from plain arguments, or null when
/// it can: the binding asks each argument itself.
pub fn plainConstructorRefusal(own: []const types.Constructor) ?[]const u8 {
    if (own.len != 1) return "it has not one constructor";
    for (own[0].extAttrs) |ext| if (std.mem.eql(u8, ext.name, "HTMLConstructor")) return "its constructor's steps are HTML's";
    return null;
}

/// Why the objects of the interface whose constructors are `own` and whose attributes are `attributes` have a state, or null for
/// what the IDL shows of one that has none: the impl keeps its part (`stateless`).
pub fn statelessRefusal(own: []const types.Constructor, attributes: []const types.Attribute, inherits: bool) ?[]const u8 {
    if (plainConstructorRefusal(own)) |why| return why;
    if (own[0].arguments.len != 0) return "its constructor takes an argument";
    if (inherits) return "it inherits another interface";
    for (attributes) |attribute| if (!attribute.readonly) return "an attribute of it can be written";
    return null;
}

/// Why the objects of `entry`'s interface, whose constructors are `own`, are no numbers alone, or null for what the IDL shows of one whose
/// are: the binding asks for each attribute's direct member (number_objects.zig).
pub fn numbersRefusal(own: []const types.Constructor, entry: OfNumbers) ?[]const u8 {
    if (plainConstructorRefusal(own)) |why| return why;
    const arguments = own[0].arguments;
    if (entry.numbers.len != 0) {
        if (entry.numbers.len > most_numbers) return "it has too many numbers";
        for (entry.numbers) |number| if (number.value != .number) return "one of its numbers is none";
        return if (arguments.len == 1 and arguments[0].optional) null else "its constructor takes no one thing that the numbers may be made of";
    }
    if (arguments.len == 0 or arguments.len > most_numbers) return "its constructor takes no number, or too many";
    for (arguments) |argument| {
        if (!argument.optional or argument.variadic or argument.idlType.nullable or argument.extAttrs.len != 0 or !std.mem.eql(u8, argument.idlType.type, "unrestricted double"))
            return "its constructor takes something else than optional `unrestricted double`s";
        if (argument.default == null or argument.default.? != .integer or argument.default.?.integer < 0 or argument.default.?.integer > 1) return "an argument's default is another number than 0 or 1";
    }
    return null;
}

pub const CheckError = error{DirectMember};

/// The name the delegate of `operations[at]` has after `call_`: its identifier, or an anonymous operation's keyword, with its
/// number for one that is not the first of its keyword (special_operations.anonymousFunctions). `buffer` holds a numbered one.
/// A stringifier with no identifier, `toString()`, has the name of its delegate: `serialize`.
pub fn memberName(operations: []const types.Operation, at: usize, buffer: *[32]u8) ?[]const u8 {
    const op = operations[at];
    if (op.name) |name| return name;
    if (op.special == .stringifier) return "serialize";
    if (!special_operations.isAnonymous(op)) return null;
    const keyword = @tagName(op.special.?);
    const number = special_operations.anonymousNumber(operations, at) orelse return null;
    return if (number == 0) keyword else std.fmt.bufPrint(buffer, "{s}__{d}", .{ keyword, number }) catch null;
}

/// Whether `list` has the attribute's getter or the operation `member` of `definer`.
pub fn has(list: []const Entry, definer: []const u8, member: []const u8) bool {
    return find(list, definer, member) != null;
}

/// `definer`'s entry for the attribute's getter or the operation `member`.
pub fn find(list: []const Entry, definer: []const u8, member: []const u8) ?Entry {
    return findEntry(list, definer, member, false);
}

/// Whether `list` has the setter of the attribute `member` of `definer`.
pub fn hasSetter(list: []const Entry, definer: []const u8, member: []const u8) bool {
    return findEntry(list, definer, member, true) != null;
}

fn findEntry(list: []const Entry, definer: []const u8, member: []const u8, setter: bool) ?Entry {
    for (list) |entry| {
        if (entry.setter == setter and std.mem.eql(u8, entry.definer, definer) and std.mem.eql(u8, entry.member, member)) return entry;
    }
    return null;
}

/// What `types_of` says of an attribute whose type is an enumeration.
pub const enumeration = "an enumeration";

/// The result types the direct path sets: a boolean, an integer a Smi or a heap number holds, a node, a string, an enumeration's.
/// A union with a boolean is answered where it is one (`hidden`), and is the generic callback's where it is not. A 64-bit integer's member
/// returns the Number it is (WebIDL 3.2.4.7); a ByteString's answers where every byte is ASCII, and its text the same.
const result_types = [_][]const u8{
    "u64",                                    "i64",                 "runtime.ByteString",
    "bool",                                   "u8",                  "u16",
    "i16",                                    "i32",                 "u32",
    "f64",                                    "DOMHighResTimeStamp", "*runtime.Instance",
    "runtime.DOMString",                      "runtime.USVString",   "CSSOMString",
    "BooleanOrUnrestrictedDoubleOrDOMString", enumeration,           "runtime.JSValue",
    "WindowProxy",                            "EventOrUndefined",
};

/// An operation's. A list or a collection is one its object made before, for the same argument, and whose wrapper lives:
/// one there is none of yet is the generic callback's to make.
/// The direct member of an operation that returns a union returns an object of it.
const operation_result_types = [_][]const u8{ "boolean", "unsigned short", "DOMString", "USVString", "ByteString", "FormDataEntryValue", "Node", "Element", "HTMLOptionElement", "Attr", "CSSRule", "NodeList", "HTMLCollection", "RadioNodeListOrElement", "DOMHighResTimeStamp", "undefined", "Selection", "CustomElementConstructorOrUndefined", "Uint8Array" };

/// The extended attributes whose steps the direct path does not run. [CEReactions] is none of them: its steps (HTML
/// 4.13.6) run the reactions the member enqueued, a direct member changes nothing that enqueues one, and a state in
/// which the member would is `error.AskGeneric`'s.
const refused_attributes = [_][]const u8{ "SameObject", "NewObject", "LegacyLenientThis" };

fn refusedAttribute(ext_attrs: []const types.ExtendedAttribute) ?[]const u8 {
    for (ext_attrs) |ext| {
        for (refused_attributes) |name| if (std.mem.eql(u8, ext.name, name)) return name;
    }
    return null;
}

/// Why `attr`, whose getter returns `return_type`, cannot be a direct member, or null when it can. A writable
/// attribute's getter can, its setter keeping its own path. [Reflect] is no refusal: the getter reads a content
/// attribute, and an impl that declares it does so (Element.id).
pub fn refusal(attr: types.Attribute, return_type: []const u8) ?[]const u8 {
    if (attr.static) return "it is static";
    if (refusedAttribute(attr.extAttrs) != null) return "its extended attribute asks for a step the direct path does not run";
    return typeRefusal(return_type);
}

fn typeRefusal(return_type: []const u8) ?[]const u8 {
    for (result_types) |name| if (std.mem.eql(u8, name, return_type)) return null;
    return "its type is not a boolean, a number, an enumeration, a node or a string";
}

/// The extended attributes that give an attribute's setter other steps than the impl's. [LegacyNullToEmptyString] is none of
/// them: it converts null, which is no String, so it is the generic callback's to convert.
const refused_setter_attributes = [_][]const u8{ "PutForwards", "Replaceable", "LegacyLenientThis", "LegacyLenientSetter" };

/// Why `attr`'s setter cannot be a direct member, or null when it can.
pub fn setterRefusal(attr: types.Attribute) ?[]const u8 {
    if (setterStepsRefusal(attr)) |refused| return refused;
    // Of a nullable one the direct path takes a String too: null and undefined are the generic callback's.
    for (setter_types) |name| if (std.mem.eql(u8, attr.idlType.type, name)) return null;
    return "its value is not a `DOMString`, a `boolean` or a `Node`";
}

/// The types of the attributes whose setter is a direct member: a String's, a boolean's, a node's, and `hidden`'s, a union by
/// the name argument_unions.zig gives it, of which the member is given the boolean that most of its writes are.
const setter_types = [_][]const u8{ "DOMString", "boolean", "Node", "BooleanOrUnrestrictedDoubleOrDOMString" };

/// `setterRefusal` on account of its steps, whatever its type.
pub fn setterStepsRefusal(attr: types.Attribute) ?[]const u8 {
    if (attr.static) return "it is static";
    if (attr.readonly) return "it has no setter";
    for (attr.extAttrs) |ext| {
        for (refused_setter_attributes) |name| if (std.mem.eql(u8, ext.name, name)) return "its extended attribute asks for a step the direct path does not run";
    }
    return null;
}

/// Why the operation `op` cannot be a direct member, or null when it can. `overloads` is how many operations of its
/// definer have its name.
pub fn operationRefusal(op: types.Operation, overloads: usize) ?[]const u8 {
    if (op.static) return "it is static";
    if (overloads != 1) return "it is overloaded";
    if (splits(op)) return null;
    // [NewObject] says of an array of bytes what the engine does for a `dom.Utf8`.
    if (refusedAttribute(op.extAttrs)) |name| if (!std.mem.eql(u8, name, "NewObject") or !std.mem.eql(u8, op.idlType.type, "Uint8Array")) return "its extended attribute asks for a step the direct path does not run";
    if (madeWithOptions(op) or takesNodeAndOptions(op)) return null;
    // A second one, optional, after a string: the member's is the call that leaves it out.
    const one_more = op.arguments.len == 2 and op.arguments[1].optional and !op.arguments[1].variadic;
    if (dispatches(op) or encodesInto(op)) return null;
    if (op.arguments.len == 1 or one_more) {
        const argument = op.arguments[0];
        const plain = !argument.idlType.nullable and argument.extAttrs.len == 0;
        const string = takesText(argument) or (plain and isString(argument.idlType.type));
        // Its member is given the bytes: TextDecoder.decode.
        const buffer = plain and std.mem.eql(u8, argument.idlType.type, "AllowSharedBufferSource");
        const element = plain and std.mem.eql(u8, argument.idlType.type, "Element");
        if (one_more and !string and !buffer and !element) return "it takes a second argument after one that is neither a string, a buffer nor an element";
        const index = plain and std.mem.eql(u8, argument.idlType.type, "unsigned long");
        // An optional argument's member is the call's that leaves it out, or is told so; one of any number is the call's that passes one.
        const taken = if (argument.variadic) takesText(argument) or takesNodeOrText(argument) else argument.optional or takesNode(argument) or element or string or index or buffer;
        if (!taken) return "its argument is not optional, nor a `Node`, an `Element`, a string or an `unsigned long`, nor any number of `DOMString`s or of `(Node or DOMString)`s";
    } else if (op.arguments.len == 2) {
        const first = op.arguments[0];
        const second = op.arguments[1];
        const nodes = takesNode(first) and !first.idlType.nullable and takesNode(second);
        const point = takesNode(first) and !first.idlType.nullable and takesPlain(second, "unsigned long");
        const taken = if (second.optional) takesText(first) and takesPlain(second, "boolean") else nodes or point or (takesText(first) and takesText(second));
        if (first.optional or first.variadic or second.variadic or !taken)
            return "its two arguments are not required `DOMString`s, two `Node`s, a `Node` and an `unsigned long`, nor a `DOMString` and an optional `boolean`";
    } else if (op.arguments.len > 2 and !changesListeners(op) and !takesTextAndFlags(op)) return "it takes more than two arguments, and is not told a `DOMString` and two optional `boolean`s";
    if (listOf(op.idlType)) |item| for (listed_types) |name| if (std.mem.eql(u8, name, item))
        return if (op.arguments.len == 0) null else "its result is a list and it takes an argument";
    for (operation_result_types) |name| if (std.mem.eql(u8, name, op.idlType.type)) return null;
    return "its result is not a boolean, an `unsigned short`, a string, a list of strings, of targets or of records, a node, a style rule, a NodeList, an HTMLCollection or nothing";
}

/// Whether `op` is EventTarget's `boolean dispatchEvent(Event event)` (DOM 2.7). The one direct member that runs script: it is
/// given the two objects the call is of, and the bracket the generic callback runs in, to open when somebody may hear the event.
fn dispatches(op: types.Operation) bool {
    if (op.arguments.len != 1 or !std.mem.eql(u8, op.name orelse return false, "dispatchEvent")) return false;
    const event = op.arguments[0];
    return !event.optional and !event.variadic and !event.idlType.nullable and std.mem.eql(u8, event.idlType.type, "Event") and
        std.mem.eql(u8, op.idlType.type, "boolean");
}

/// The dictionaries a writer is given as its one argument, each with the interface of the node the call makes with it.
const made_with_options = [_][2][]const u8{.{ "ShadowRootInit", "ShadowRoot" }};

fn madeWithOptions(op: types.Operation) bool {
    if (op.arguments.len != 1 or op.arguments[0].optional or op.arguments[0].variadic or op.idlType.nullable) return false;
    for (made_with_options) |pair| if (takesPlain(op.arguments[0], pair[0]) and std.mem.eql(u8, op.idlType.type, pair[1])) return true;
    return false;
}

/// Whether `op` is Text's `[NewObject] Text splitText(unsigned long offset)` (DOM 4.12): a writer that is given a number, and answers with
/// the node that its change made.
fn splits(op: types.Operation) bool {
    if (op.arguments.len != 1 or op.idlType.nullable or !std.mem.eql(u8, op.idlType.type, "Text")) return false;
    const offset = op.arguments[0];
    return !offset.optional and !offset.variadic and takesPlain(offset, "unsigned long");
}

/// The dictionaries a writer of an object that is no node is given after a node, its first argument.
const options_after_a_node = [_][]const u8{"MutationObserverInit"};

/// Whether `op` is `undefined observe(Node target, optional MutationObserverInit options = {})`, or like it.
fn takesNodeAndOptions(op: types.Operation) bool {
    if (op.arguments.len != 2 or op.idlType.nullable or !std.mem.eql(u8, op.idlType.type, "undefined")) return false;
    const target = op.arguments[0];
    const options = op.arguments[1];
    if (!takesNode(target) or target.idlType.nullable or target.optional or target.variadic or !options.optional) return false;
    for (options_after_a_node) |name| if (takesPlain(options, name)) return true;
    return false;
}

/// Whether `op` is TextEncoder's `TextEncoderEncodeIntoResult encodeInto(USVString source, [AllowShared] Uint8Array destination)` (Encoding
/// 8.3.2), of which the engine does all but the conversions of other values.
fn encodesInto(op: types.Operation) bool {
    if (op.arguments.len != 2 or !std.mem.eql(u8, op.name orelse return false, "encodeInto")) return false;
    for (op.arguments, [_][]const u8{ "USVString", "Uint8Array" }) |argument, name| {
        if (argument.optional or argument.variadic or argument.idlType.nullable or !std.mem.eql(u8, argument.idlType.type, name)) return false;
    }
    return std.mem.eql(u8, op.idlType.type, "TextEncoderEncodeIntoResult");
}

/// Whether a string type, whose argument a direct member is given where it is a String: a USVString's and a ByteString's where it is ASCII
/// (engines/v8 direct_members.zig ofArgument).
fn isString(name: []const u8) bool {
    return std.mem.eql(u8, name, "DOMString") or std.mem.eql(u8, name, "USVString") or std.mem.eql(u8, name, "ByteString");
}

/// What a direct member may answer with a list of: texts (dom.TextList), and the objects of an interface (dom.CallObjects).
const listed_types = [_][]const u8{ "DOMString", "EventTarget", "MutationRecord" };

/// The type of the items of `idl_type`, a `sequence`, in either form the parsers write one in (writer.zig writeIDLType); null for
/// any other type.
fn listOf(idl_type: types.IDLType) ?[]const u8 {
    if (idl_type.nullable) return null;
    if (idl_type.sequence) |inner| return inner.type;
    return if (std.mem.eql(u8, idl_type.type, "sequence")) idl_type.generic else null;
}

/// Whether `op`'s arguments are an event listener's (DOM 2.7): `DOMString type, EventListener? callback, optional (... or
/// boolean) options = {}`. The direct member is given a callback that is an object and an `options` that is a boolean, not
/// passed, or a plain object with no getter to run.
fn changesListeners(op: types.Operation) bool {
    if (op.arguments.len != 3) return false;
    const event_type = op.arguments[0];
    const callback = op.arguments[1];
    const options = op.arguments[2];
    return !event_type.optional and !event_type.idlType.nullable and std.mem.eql(u8, event_type.idlType.type, "DOMString") and
        !callback.optional and callback.idlType.nullable and std.mem.eql(u8, callback.idlType.type, "EventListener") and
        options.optional and !options.variadic;
}

/// The types an optional argument may have that a maker is given as a boolean, by the names argument_unions.zig gives them: a
/// `boolean`, and the union whose other member, a dictionary, is the generic callback's.
const flag_types = [_][]const u8{ "boolean", "BooleanOrImportNodeOptions" };

/// The types whose value a String is the text of: `DOMString`, and the union with a member of it that a direct member
/// takes, by the name argument_unions.zig gives it.
const text_types = [_][]const u8{ "DOMString", "TrustedTypeOrDOMString" };

fn takesNode(argument: types.Argument) bool {
    return argument.extAttrs.len == 0 and std.mem.eql(u8, argument.idlType.type, "Node");
}

/// An argument of exactly the type `name`, with no conversion but its own.
fn takesPlain(argument: types.Argument, name: []const u8) bool {
    return !argument.idlType.nullable and argument.extAttrs.len == 0 and argument.idlType.unionTypes == null and std.mem.eql(u8, argument.idlType.type, name);
}

/// Event's `initEvent(DOMString type, optional boolean bubbles = false, optional boolean cancelable = false)`.
fn takesTextAndFlags(op: types.Operation) bool {
    if (op.arguments.len != 3 or op.arguments[0].optional or op.arguments[0].variadic or !takesText(op.arguments[0])) return false;
    for (op.arguments[1..]) |flag| if (!flag.optional or !takesPlain(flag, "boolean")) return false;
    return true;
}

/// `(Node or DOMString)`, of which a direct member takes a node.
fn takesNodeOrText(argument: types.Argument) bool {
    const members = argument.idlType.unionTypes orelse return false;
    if (argument.idlType.nullable or argument.extAttrs.len != 0 or members.len != 2) return false;
    return std.mem.eql(u8, members[0].type, "Node") and std.mem.eql(u8, members[1].type, "DOMString");
}

fn takesText(argument: types.Argument) bool {
    if (argument.idlType.nullable or argument.extAttrs.len != 0) return false;
    for (text_types) |name| if (std.mem.eql(u8, argument.idlType.type, name)) return true;
    return false;
}

/// The types whose value is a text as it is: a name to make an object from, or what it is to hold.
const name_types = [_][]const u8{ "DOMString", "CSSOMString" };
/// What an operation can answer that makes it: nodes, and the objects of an interface whose wrapper takes no more than a copy.
const made_types = [_][]const u8{ "Node", "Element", "Text", "Comment", "DocumentFragment", "Attr", "Range", "NodeList", "MediaQueryList", "NodeIterator", "TreeWalker", "XPathResult", "Event", "DOMRect", "DOMRectList" };

/// Why the operation `op` cannot be a direct member that makes the object it answers (`Entry.makes`), or null when it can: it
/// answers one of its own making ([NewObject]) for nothing, for a text, its one required argument, or - a node, an attribute - for a
/// namespace and a name, its two required arguments, or after a node, its object or its one required argument, with an optional `boolean` last; or - a walker -
/// for a node, its one required argument, with an optional `unsigned long` next; or - an XPathResult - for a text and a node, its two
/// required ones.
pub fn makerRefusal(op: types.Operation, overloads: usize) ?[]const u8 {
    if (op.static) return "it is static";
    if (overloads != 1) return "it is overloaded";
    var new_object = false;
    for (op.extAttrs) |ext| {
        if (std.mem.eql(u8, ext.name, "NewObject")) new_object = true;
        if (std.mem.eql(u8, ext.name, "LegacyLenientThis")) return "its extended attribute asks for a step the direct path does not run";
    }
    const evaluates = std.mem.eql(u8, op.idlType.type, "XPathResult");
    // (DOM Level 3 XPath lets evaluate() answer with the result that it is given. No browser does, nor does Crane. CSSOM View's IDL says
    // [NewObject] of getBoundingClientRect() and not of getClientRects(), whose steps return a new list too.)
    if (!new_object and !evaluates and !std.mem.eql(u8, op.idlType.type, "DOMRectList")) return "it makes no [NewObject]";
    if (op.idlType.nullable) return "its result can be null";
    const made = for (made_types) |name| {
        if (std.mem.eql(u8, op.idlType.type, name)) break true;
    } else false;
    if (!made) return "its result is not a node, a Range, a NodeList, a MediaQueryList, a walker of nodes, an XPathResult, an Event, nor a rect or a list of them";
    if (evaluates) {
        if (op.arguments.len < 2) return "it takes no text and no `Node`";
        const text = op.arguments[0];
        if (text.optional or text.variadic or !takesPlain(text, "DOMString")) return "its first argument is no required `DOMString`";
        const node = op.arguments[1];
        if (node.optional or node.variadic or node.idlType.nullable or !takesNode(node)) return "its second argument is no required `Node`";
        // A number, or the generic callback's when a call has it.
        for (op.arguments[2..]) |argument| if (!argument.optional or argument.variadic) return "it takes more than two required arguments";
        return null;
    }
    if (std.mem.eql(u8, op.idlType.type, "NodeIterator") or std.mem.eql(u8, op.idlType.type, "TreeWalker")) {
        if (op.arguments.len < 2) return "it takes no `Node` and no `unsigned long`";
        const root = op.arguments[0];
        if (!takesNode(root) or root.idlType.nullable or root.optional or root.variadic) return "its first argument is no required `Node`";
        const number = op.arguments[1];
        if (!number.optional or number.variadic or !takesPlain(number, "unsigned long")) return "its second argument is not an optional `unsigned long`";
        // The rest is the generic callback's when a call has any of it.
        for (op.arguments[2..]) |argument| if (!argument.optional or argument.variadic) return "it takes more than one required argument";
        return null;
    }
    const node = std.mem.eql(u8, op.idlType.type, "Node") or std.mem.eql(u8, op.idlType.type, "Element");
    if (op.arguments.len == 0) return if (node) "it takes no name, and no `boolean`" else null;
    const first = op.arguments[0];
    const text = for (name_types) |name| {
        if (takesPlain(first, name)) break true;
    } else false;
    if (text and !first.optional and !first.variadic) {
        // The rest is the generic callback's when a call has any of it.
        for (op.arguments[1..]) |argument| if (!argument.optional) return "it takes more than one required argument";
        return null;
    }
    if (!node and !std.mem.eql(u8, op.idlType.type, "Attr")) return "its first argument is no required `DOMString`";
    if (first.idlType.nullable and std.mem.eql(u8, first.idlType.type, "DOMString") and op.arguments.len > 1 and takesPlain(op.arguments[1], "DOMString")) {
        // `createElementNS(DOMString? namespace, DOMString qualifiedName, ...)`, `createAttributeNS()`.
        for (op.arguments[0..2]) |argument| if (argument.optional or argument.variadic or argument.extAttrs.len != 0) return "its namespace and its name are not both required";
        for (op.arguments[2..]) |argument| if (!argument.optional) return "it takes more than two required arguments";
        return null;
    }
    if (!node) return "its arguments are not a namespace and a name";
    const flag = switch (op.arguments.len) {
        1 => first,
        2 => if (takesNode(first) and !first.idlType.nullable and !first.optional) op.arguments[1] else return "its first argument is no required `DOMString` or `Node`",
        else => return "it takes no name, and more than a `Node` before a `boolean`",
    };
    if (!flag.optional or flag.variadic or flag.idlType.nullable or flag.extAttrs.len != 0) return "its last argument is not an optional `boolean`";
    for (flag_types) |name| if (std.mem.eql(u8, flag.idlType.type, name)) return null;
    return "its last argument is not an optional `boolean`";
}

/// Every entry of `definer`, checked against its own members: each that names one names one `refusal`, `setterRefusal`,
/// `operationRefusal` or `makerRefusal` allows. `types_of` answers an attribute's getter return type (`returnType(attr)`).
pub fn check(
    definer: []const u8,
    own_attributes: []const types.Attribute,
    every_operation: []const types.Operation,
    list: []const Entry,
    types_of: anytype,
) CheckError!void {
    for (list) |entry| {
        if (!std.mem.eql(u8, entry.definer, definer)) continue;
        const why = refusalOf(entry, own_attributes, every_operation, types_of) orelse continue;
        std.debug.print("codegen: direct_members.zig: {s}.{s}{s} cannot be a direct member: {s}\n", .{ definer, entry.member, if (entry.setter) "'s setter" else "", why });
        return error.DirectMember;
    }
}

fn refusalOf(entry: Entry, own_attributes: []const types.Attribute, every_operation: []const types.Operation, types_of: anytype) ?[]const u8 {
    const member = entry.member;
    for (own_attributes) |attr| {
        if (attr.mixin != null or !std.mem.eql(u8, attr.name, member)) continue;
        if (entry.setter) return setterRefusal(attr);
        // [SameObject] asks for a step where codegen caches the child. A node the object holds is cached nowhere, nor an object its model names.
        if (same_object_children.needsNoCache(entry.definer, member)) return typeRefusal(types_of.returnType(attr));
        return if (entry.makes) "an attribute makes no node" else refusal(attr, types_of.returnType(attr));
    }
    var found: ?types.Operation = null;
    var overloads: usize = 0;
    var buffer: [32]u8 = undefined;
    for (every_operation, 0..) |op, at| {
        if (op.mixin != null or !std.mem.eql(u8, memberName(every_operation, at, &buffer) orelse continue, member)) continue;
        if (found == null) found = op;
        overloads += 1;
    }
    if (entry.setter and found != null) return "it is no attribute";
    const op = found orelse return null;
    if (entry.whole and !isIndexedGetter(op)) return "only an indexed getter answers for its whole list";
    return if (entry.makes) makerRefusal(op, overloads) else operationRefusal(op, overloads);
}

/// Why `definer`'s static operation `op`, which `statics` lists, cannot be answered so, or null when it can.
pub fn staticRefusal(op: types.Operation, overloads: usize) ?[]const u8 {
    if (!op.static) return "it is not static";
    if (overloads != 1) return "it is overloaded";
    if (op.arguments.len != 1 or op.arguments[0].optional or op.arguments[0].variadic or op.arguments[0].extAttrs.len != 0) return "it has not one required argument";
    const item = listOf(op.arguments[0].idlType) orelse return "its argument is no list";
    if (!std.mem.eql(u8, item, op.idlType.type) or op.idlType.nullable) return "what it makes is no object of the interface that the listed ones are of";
    return null;
}

fn isIndexedGetter(op: types.Operation) bool {
    return op.special == .getter and op.arguments.len == 1 and takesPlain(op.arguments[0], "unsigned long");
}

// ============================================================================
// Tests
// ============================================================================

const testing = std.testing;

const Typed = struct {
    answer: []const u8,

    fn returnType(self: Typed, _: types.Attribute) []const u8 {
        return self.answer;
    }
};

test "an attribute that is a boolean, an integer, a node or a string can be a direct member; one that is not, or that caches, cannot" {
    var same_object = [_]types.ExtendedAttribute{.{ .name = "SameObject" }};
    var reflect = [_]types.ExtendedAttribute{.{ .name = "Reflect" }};
    var reactions = [_]types.ExtendedAttribute{.{ .name = "CEReactions" }};
    const plain: types.Attribute = .{ .name = "a", .idlType = .{ .type = "Node" }, .readonly = true };
    for (result_types) |name| try testing.expectEqual(@as(?[]const u8, null), refusal(plain, name));
    // An event handler is looked for among its object's listeners.
    try testing.expect(refusal(plain, "EventHandler") != null);
    // A value that a script gave the object, `event.detail`, is answered; not one that a step of codegen's keeps for it, nor one that an
    // operation makes.
    const detail: types.Attribute = .{ .name = "detail", .idlType = .{ .type = "any" }, .readonly = true };
    try testing.expectEqual(@as(?[]const u8, null), refusal(detail, "runtime.JSValue"));
    try testing.expect(refusal(.{ .name = "detail", .idlType = .{ .type = "any" }, .extAttrs = &same_object }, "runtime.JSValue") != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "any" } }, 1) != null);
    try testing.expect(refusal(.{ .name = "a", .idlType = .{ .type = "Node" }, .static = true }, "bool") != null);
    try testing.expect(refusal(.{ .name = "a", .idlType = .{ .type = "Node" }, .extAttrs = &same_object }, "*runtime.Instance") != null);
    try testing.expectEqual(@as(?[]const u8, null), refusal(.{ .name = "a", .idlType = .{ .type = "DOMString" }, .extAttrs = &reflect }, "runtime.DOMString"));
    // A getter enqueues no reaction.
    try testing.expectEqual(@as(?[]const u8, null), refusal(.{ .name = "a", .idlType = .{ .type = "Node" }, .extAttrs = &reactions }, "*runtime.Instance"));
}

test "a stringifier with no name is a member by its delegate's" {
    const ops = [_]types.Operation{
        .{ .name = "detach", .idlType = .{ .type = "undefined" } },
        .{ .idlType = .{ .type = "DOMString" }, .special = .stringifier },
    };
    var buffer: [32]u8 = undefined;
    try testing.expectEqualStrings("detach", memberName(&ops, 0, &buffer).?);
    try testing.expectEqualStrings("serialize", memberName(&ops, 1, &buffer).?);
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(ops[1], 1));
}

test "an operation that is given a number and answers with the Text it made is a writer" {
    var made = [_]types.ExtendedAttribute{.{ .name = "NewObject" }};
    var offset = [_]types.Argument{.{ .name = "offset", .idlType = .{ .type = "unsigned long" } }};
    var optional = [_]types.Argument{.{ .name = "offset", .idlType = .{ .type = "unsigned long" }, .optional = true }};
    const split: types.Operation = .{ .name = "splitText", .idlType = .{ .type = "Text" }, .extAttrs = &made, .arguments = &offset };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(split, 1));
    try testing.expect(operationRefusal(split, 2) != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "Text" }, .extAttrs = &made, .arguments = &optional }, 1) != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "Range" }, .extAttrs = &made, .arguments = &offset }, 1) != null);
}

test "an indexed getter's impl may answer for the whole of its list, and no other operation's" {
    var index = [_]types.Argument{.{ .name = "index", .idlType = .{ .type = "unsigned long" } }};
    var name = [_]types.Argument{.{ .name = "name", .idlType = .{ .type = "DOMString" } }};
    const ops = [_]types.Operation{
        .{ .name = "item", .idlType = .{ .type = "Node", .nullable = true }, .special = .getter, .arguments = &index },
        .{ .name = "namedItem", .idlType = .{ .type = "Node", .nullable = true }, .special = .getter, .arguments = &name },
        .{ .name = "at", .idlType = .{ .type = "Node", .nullable = true }, .arguments = &index },
    };
    const node: Typed = .{ .answer = "*runtime.Instance" };
    try check("Box", &.{}, &ops, &.{.{ .definer = "Box", .member = "item", .whole = true }}, node);
    for ([_][]const u8{ "namedItem", "at" }) |member| {
        try check("Box", &.{}, &ops, &.{.{ .definer = "Box", .member = member }}, node);
        try testing.expectError(error.DirectMember, check("Box", &.{}, &ops, &.{.{ .definer = "Box", .member = member, .whole = true }}, node));
    }
}

test "a [SameObject] attribute can be a direct member where its value is a node the object holds, and nowhere else" {
    var same_object = [_]types.ExtendedAttribute{.{ .name = "SameObject" }};
    const attributes = [_]types.Attribute{.{ .name = "target", .idlType = .{ .type = "Node" }, .readonly = true, .extAttrs = &same_object }};
    const node: Typed = .{ .answer = "*runtime.Instance" };
    try check("MutationRecord", &attributes, &.{}, &.{.{ .definer = "MutationRecord", .member = "target" }}, node);
    try testing.expectError(error.DirectMember, check("MutationRecord", &attributes, &.{}, &.{.{ .definer = "MutationRecord", .member = "target" }}, Typed{ .answer = "EventHandler" }));
    try testing.expectError(error.DirectMember, check("Box", &attributes, &.{}, &.{.{ .definer = "Box", .member = "target" }}, node));
}

test "an operation can be a direct member with no argument, a `Node`, a string or an `unsigned long`, any number of texts or nodes, an optional argument after a string, two texts, or two nodes of which the second may be null" {
    var reactions = [_]types.ExtendedAttribute{.{ .name = "CEReactions" }};
    var node_or_null = [_]types.Argument{.{ .name = "other", .idlType = .{ .type = "Node", .nullable = true } }};
    var node = [_]types.Argument{.{ .name = "other", .idlType = .{ .type = "Node" } }};
    var string = [_]types.Argument{.{ .name = "name", .idlType = .{ .type = "DOMString" } }};
    var scalar_string = [_]types.Argument{.{ .name = "name", .idlType = .{ .type = "USVString" } }};
    var null_to_empty = [_]types.ExtendedAttribute{.{ .name = "LegacyNullToEmptyString" }};
    var marked_string = [_]types.Argument{.{ .name = "name", .idlType = .{ .type = "DOMString" }, .extAttrs = &null_to_empty }};
    var index = [_]types.Argument{.{ .name = "index", .idlType = .{ .type = "unsigned long" } }};
    var clamp = [_]types.ExtendedAttribute{.{ .name = "Clamp" }};
    var clamped = [_]types.Argument{.{ .name = "index", .idlType = .{ .type = "unsigned long" }, .extAttrs = &clamp }};
    var optional = [_]types.Argument{.{ .name = "other", .idlType = .{ .type = "Node", .nullable = true }, .optional = true }};
    const boolean: types.IDLType = .{ .type = "boolean" };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean }, 1));
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &node_or_null }, 1));
    // `Node` alone throws a TypeError for null: the generic callback's, which a direct member leaves every other value to.
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &node }, 1));
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &string }, 1));
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &scalar_string }, 1));
    var with_more = [_]types.Argument{ scalar_string[0], .{ .name = "value", .idlType = .{ .type = "USVString" }, .optional = true } };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &with_more }, 1));
    with_more[1].optional = false;
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &with_more }, 1) != null);
    var node_and_more = [_]types.Argument{ node_or_null[0], .{ .name = "deep", .idlType = boolean, .optional = true } };
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &node_and_more }, 1) != null);
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &index }, 1));
    // [Clamp] and [EnforceRange] are other conversions.
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &clamped }, 1) != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &marked_string }, 1) != null);
    // An optional argument: the call without it (dom.Omitted).
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &optional }, 1));
    var rest = [_]types.Argument{.{ .name = "nodes", .idlType = .{ .type = "Node", .nullable = true }, .variadic = true }};
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &rest }, 1) != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean }, 2) != null);
    // An event listener's three.
    var listener = [_]types.Argument{
        .{ .name = "type", .idlType = .{ .type = "DOMString" } },
        .{ .name = "callback", .idlType = .{ .type = "EventListener", .nullable = true } },
        .{ .name = "options", .idlType = .{ .type = "AddEventListenerOptionsOrBoolean" }, .optional = true },
    };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .arguments = &listener }, 1));
    listener[1].idlType.type = "NodeFilter";
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .arguments = &listener }, 1) != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .arguments = listener[0..2] }, 1) != null);
    // A direct member enqueues no reaction, so it has none to run.
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .extAttrs = &reactions }, 1));
    var new_object = [_]types.ExtendedAttribute{.{ .name = "NewObject" }};
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "Element" }, .extAttrs = &new_object }, 1) != null);
    // But for new bytes, which the binding makes an array of: TextEncoder.encode.
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "Uint8Array" }, .extAttrs = &new_object }, 1));
    // The bytes of a buffer, with nothing after it or with something left out: TextDecoder.decode.
    var buffer = [_]types.Argument{ .{ .name = "input", .idlType = .{ .type = "AllowSharedBufferSource" }, .optional = true }, .{ .name = "options", .idlType = .{ .type = "TextDecodeOptions" }, .optional = true } };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "USVString" }, .arguments = &buffer }, 1));
    // Two texts, one of them a union's member: setAttribute.
    var two = [_]types.Argument{ string[0], .{ .name = "value", .idlType = .{ .type = "TrustedTypeOrDOMString" } } };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .arguments = &two }, 1));
    var other_union = [_]types.Argument{.{ .name = "value", .idlType = .{ .type = "NodeOrString" } }};
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &other_union }, 1) != null);
    // A node and the child it goes before, which may be null: insertBefore. Two that may both be null are no member's.
    var node_and_child = [_]types.Argument{ node[0], node_or_null[0] };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "Node" }, .arguments = &node_and_child }, 1));
    var two_or_null = [_]types.Argument{ node_or_null[0], node_or_null[0] };
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "Node" }, .arguments = &two_or_null }, 1) != null);
    var node_and_text = [_]types.Argument{ node_or_null[0], string[0] };
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &node_and_text }, 1) != null);
    // Two nodes: replaceChild. Not a first that may be null.
    var node_twice = [_]types.Argument{ node[0], node[0] };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "Node" }, .arguments = &node_twice }, 1));
    var null_then_node = [_]types.Argument{ node_or_null[0], node[0] };
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "Node" }, .arguments = &null_then_node }, 1) != null);
    // A text and an optional boolean, which the member may be told: toggle.
    var toggles = [_]types.Argument{ string[0], .{ .name = "force", .idlType = .{ .type = "boolean" }, .optional = true } };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &toggles }, 1));
    var three = [_]types.Argument{ string[0], string[0], string[0] };
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = boolean, .arguments = &three }, 1) != null);
    // A text and two such booleans: initEvent.
    var flags = [_]types.Argument{ string[0], toggles[1], toggles[1] };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .arguments = &flags }, 1));
    flags[2].optional = false;
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .arguments = &flags }, 1) != null);
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "Element", .nullable = true } }, 1));
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "NodeList" } }, 1));
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "TreeWalker" } }, 1) != null);
}

test "an operation that makes a node with an options object can be a direct member where the pair of them is listed" {
    var init = [_]types.Argument{.{ .name = "init", .idlType = .{ .type = "ShadowRootInit" } }};
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "attachShadow", .idlType = .{ .type = "ShadowRoot" }, .arguments = &init }, 1));
    // Another result, and options that a call can leave out.
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "Element" }, .arguments = &init }, 1) != null);
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "ShadowRoot", .nullable = true }, .arguments = &init }, 1) != null);
    init[0].optional = true;
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "ShadowRoot" }, .arguments = &init }, 1) != null);
    var other = [_]types.Argument{.{ .name = "init", .idlType = .{ .type = "ScrollToOptions" } }};
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "ShadowRoot" }, .arguments = &other }, 1) != null);
}

test "a list of strings, of targets or of records can be a direct member's result, with no argument" {
    var target: types.IDLType = .{ .type = "EventTarget" };
    // In either form the parsers write one in.
    const forms = [_]types.IDLType{ .{ .type = "sequence", .generic = "DOMString" }, .{ .type = "sequence", .generic = "MutationRecord" }, .{ .type = "sequence<EventTarget>", .sequence = &target } };
    var flag = [_]types.Argument{.{ .name = "flag", .idlType = .{ .type = "Node", .nullable = true } }};
    for (forms) |form| {
        try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = form }, 1));
        try testing.expect(operationRefusal(.{ .name = "o", .idlType = form, .arguments = &flag }, 1) != null);
        var or_null = form;
        or_null.nullable = true;
        try testing.expect(operationRefusal(.{ .name = "o", .idlType = or_null }, 1) != null);
    }
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "sequence", .generic = "PerformanceEntry" } }, 1) != null);
}

test "any number of texts, or of nodes and texts, can be a direct member's argument: it is given a list" {
    var members = [_]types.IDLType{ .{ .type = "Node" }, .{ .type = "DOMString" } };
    var others = [_]types.IDLType{ .{ .type = "Node" }, .{ .type = "long" } };
    const nothing: types.IDLType = .{ .type = "undefined" };
    var tokens = [_]types.Argument{.{ .name = "tokens", .idlType = .{ .type = "DOMString" }, .variadic = true }};
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "add", .idlType = nothing, .arguments = &tokens }, 1));
    var nodes = [_]types.Argument{.{ .name = "nodes", .idlType = .{ .type = "(Node or DOMString)", .unionTypes = &members }, .variadic = true }};
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "append", .idlType = nothing, .arguments = &nodes }, 1));
    // One such argument is a conversion by its type, which a direct member has none of.
    nodes[0].variadic = false;
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = nothing, .arguments = &nodes }, 1) != null);
    var numbers = [_]types.Argument{.{ .name = "numbers", .idlType = .{ .type = "unsigned long" }, .variadic = true }};
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = nothing, .arguments = &numbers }, 1) != null);
    var mixed = [_]types.Argument{.{ .name = "mixed", .idlType = .{ .type = "(Node or long)", .unionTypes = &others }, .variadic = true }};
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = nothing, .arguments = &mixed }, 1) != null);
}

test "an operation that makes a node can be a direct member when it takes an optional `boolean`, after a node or alone" {
    var made = [_]types.ExtendedAttribute{ .{ .name = "CEReactions" }, .{ .name = "NewObject" } };
    var flag = [_]types.Argument{.{ .name = "subtree", .idlType = .{ .type = "boolean" }, .optional = true }};
    var required = [_]types.Argument{.{ .name = "subtree", .idlType = .{ .type = "boolean" } }};
    var after_node = [_]types.Argument{ .{ .name = "node", .idlType = .{ .type = "Node" } }, .{ .name = "options", .idlType = .{ .type = "BooleanOrImportNodeOptions" }, .optional = true } };
    var after_null = [_]types.Argument{ .{ .name = "node", .idlType = .{ .type = "Node", .nullable = true } }, flag[0] };
    var after_number = [_]types.Argument{ .{ .name = "number", .idlType = .{ .type = "long" } }, flag[0] };
    const node: types.IDLType = .{ .type = "Node" };
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "o", .idlType = node, .extAttrs = &made, .arguments = &flag }, 1));
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "o", .idlType = node, .extAttrs = &made, .arguments = &after_node }, 1));
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = node, .extAttrs = &made, .arguments = &required }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = node, .extAttrs = &made, .arguments = &after_null }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = node, .extAttrs = &made, .arguments = &after_number }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = node, .extAttrs = &made }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = node, .extAttrs = &made, .arguments = &flag }, 2) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = node, .arguments = &flag }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = node, .extAttrs = &made, .arguments = &flag, .static = true }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = .{ .type = "Range" }, .extAttrs = &made, .arguments = &flag }, 1) != null);
    // A namespace and a name, with options that a call leaves out: createElementNS. The namespace alone can be null.
    var named = [_]types.Argument{ .{ .name = "namespace", .idlType = .{ .type = "DOMString", .nullable = true } }, .{ .name = "qualifiedName", .idlType = .{ .type = "DOMString" } }, .{ .name = "options", .idlType = .{ .type = "DOMStringOrElementCreationOptions" }, .optional = true } };
    const element: types.IDLType = .{ .type = "Element" };
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = &named }, 1));
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = named[0..2] }, 1));
    // An attribute is made of a name, or of the two; and of no `boolean`.
    const attribute: types.IDLType = .{ .type = "Attr" };
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "o", .idlType = attribute, .extAttrs = &made, .arguments = named[0..2] }, 1));
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "o", .idlType = attribute, .extAttrs = &made, .arguments = named[1..2] }, 1));
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = attribute, .extAttrs = &made, .arguments = &flag }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = named[0..1] }, 1) != null);
    named[2].optional = false;
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = &named }, 1) != null);
    named[1].idlType.nullable = true;
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = named[0..2] }, 1) != null);
    // An entry that does not say that it makes one is a reader's, or a writer's.
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = node, .extAttrs = &made, .arguments = &flag }, 1) != null);
}

test "a setter can be a direct member when its value is a `DOMString` or a `boolean`, with no conversion but a String's" {
    var reactions = [_]types.ExtendedAttribute{ .{ .name = "CEReactions" }, .{ .name = "Reflect" } };
    var null_to_empty = [_]types.ExtendedAttribute{.{ .name = "LegacyNullToEmptyString" }};
    const text: types.IDLType = .{ .type = "DOMString" };
    try testing.expectEqual(@as(?[]const u8, null), setterRefusal(.{ .name = "a", .idlType = text }));
    try testing.expectEqual(@as(?[]const u8, null), setterRefusal(.{ .name = "a", .idlType = text, .extAttrs = &reactions }));
    try testing.expect(setterRefusal(.{ .name = "a", .idlType = text, .readonly = true }) != null);
    try testing.expect(setterRefusal(.{ .name = "a", .idlType = text, .static = true }) != null);
    // Its null is no String: the generic callback's.
    try testing.expectEqual(@as(?[]const u8, null), setterRefusal(.{ .name = "a", .idlType = text, .extAttrs = &null_to_empty }));
    try testing.expectEqual(@as(?[]const u8, null), setterRefusal(.{ .name = "a", .idlType = .{ .type = "DOMString", .nullable = true } }));
    try testing.expect(setterRefusal(.{ .name = "a", .idlType = .{ .type = "USVString" } }) != null);
    try testing.expectEqual(@as(?[]const u8, null), setterRefusal(.{ .name = "a", .idlType = .{ .type = "boolean" } }));
    // `hidden`: a boolean is what most of its writes are.
    try testing.expectEqual(@as(?[]const u8, null), setterRefusal(.{ .name = "a", .idlType = .{ .type = "BooleanOrUnrestrictedDoubleOrDOMString", .nullable = true } }));
    try testing.expect(setterRefusal(.{ .name = "a", .idlType = .{ .type = "NodeOrString" } }) != null);
    const list = [_]Entry{ .{ .definer = "Box", .member = "id" }, .{ .definer = "Box", .member = "title", .setter = true } };
    try testing.expect(has(&list, "Box", "id") and !hasSetter(&list, "Box", "id"));
    try testing.expect(!has(&list, "Box", "title") and hasSetter(&list, "Box", "title"));
    // A setter's entry is of an attribute.
    const attributes = [_]types.Attribute{.{ .name = "title", .idlType = text, .readonly = true }};
    try testing.expectError(error.DirectMember, check("Box", &attributes, &.{}, &list, Typed{ .answer = "runtime.DOMString" }));
    const ops = [_]types.Operation{.{ .name = "title", .idlType = .{ .type = "undefined" } }};
    try testing.expectError(error.DirectMember, check("Box", &.{}, &ops, &list, Typed{ .answer = "runtime.DOMString" }));
}

test "an operation that makes an object is a direct member of its own kind: a [NewObject] for one text or for nothing, whatever is optional" {
    var made = [_]types.ExtendedAttribute{ .{ .name = "CEReactions" }, .{ .name = "NewObject" } };
    const name: types.Argument = .{ .name = "localName", .idlType = .{ .type = "DOMString" } };
    const options: types.Argument = .{ .name = "options", .idlType = .{ .type = "ElementCreationOptions" }, .optional = true };
    var name_and_options = [_]types.Argument{ name, options };
    var two_names = [_]types.Argument{ name, name };
    var maybe_name = [_]types.Argument{options};
    const element: types.IDLType = .{ .type = "Element" };
    const op: types.Operation = .{ .name = "make", .idlType = element, .extAttrs = &made, .arguments = &name_and_options };
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(op, 1));
    try testing.expect(makerRefusal(op, 2) != null);
    // It is no direct member of the other kind, nor is one of that kind a maker.
    try testing.expect(operationRefusal(op, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .arguments = &name_and_options }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = &two_names }, 1) != null);
    var number = [_]types.Argument{.{ .name = "n", .idlType = .{ .type = "unsigned long" } }};
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = &number }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = element, .extAttrs = &made, .arguments = &maybe_name }, 1) != null);
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "o", .idlType = .{ .type = "Range" }, .extAttrs = &made }, 1));
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = .{ .type = "Element", .nullable = true }, .extAttrs = &made, .arguments = &name_and_options }, 1) != null);
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = .{ .type = "DOMQuad" }, .extAttrs = &made }, 1) != null);
    // A rect, and a list of them, of which CSSOM View's IDL does not say [NewObject].
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "o", .idlType = .{ .type = "DOMRect" }, .extAttrs = &made }, 1));
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = .{ .type = "DOMRect" } }, 1) != null);
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "o", .idlType = .{ .type = "DOMRectList" } }, 1));
    // What is told of an element, which its member is given as a node, with options or without.
    var target = [_]types.Argument{ .{ .name = "target", .idlType = .{ .type = "Element" } }, options };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .arguments = &target }, 1));
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .arguments = target[0..1] }, 1));
    target[0].idlType.nullable = true;
    try testing.expect(operationRefusal(.{ .name = "o", .idlType = .{ .type = "undefined" }, .arguments = &target }, 1) != null);
    try check("Box", &.{}, &.{op}, &.{.{ .definer = "Box", .member = "make", .makes = true }}, Typed{ .answer = "" });
}

test "an operation that makes a walker is a direct member: after a node, with an optional number and what a call may leave out" {
    var made = [_]types.ExtendedAttribute{.{ .name = "NewObject" }};
    const root: types.Argument = .{ .name = "root", .idlType = .{ .type = "Node" } };
    const shows: types.Argument = .{ .name = "whatToShow", .idlType = .{ .type = "unsigned long" }, .optional = true };
    const filter: types.Argument = .{ .name = "filter", .idlType = .{ .type = "NodeFilter", .nullable = true }, .optional = true };
    var whole = [_]types.Argument{ root, shows, filter };
    for ([_][]const u8{ "TreeWalker", "NodeIterator" }) |name| {
        const walker: types.IDLType = .{ .type = name };
        const op: types.Operation = .{ .name = "walk", .idlType = walker, .extAttrs = &made, .arguments = &whole };
        try testing.expectEqual(@as(?[]const u8, null), makerRefusal(op, 1));
        try testing.expect(makerRefusal(op, 2) != null);
        try check("Box", &.{}, &.{op}, &.{.{ .definer = "Box", .member = "walk", .makes = true }}, Typed{ .answer = "" });
        var no_number = [_]types.Argument{ root, filter };
        var required = [_]types.Argument{ root, .{ .name = "n", .idlType = .{ .type = "unsigned long" } } };
        var signed = [_]types.Argument{ root, .{ .name = "n", .idlType = .{ .type = "long" }, .optional = true } };
        var maybe_node = [_]types.Argument{ .{ .name = "root", .idlType = .{ .type = "Node", .nullable = true } }, shows, filter };
        var more = [_]types.Argument{ root, shows, .{ .name = "f", .idlType = .{ .type = "NodeFilter" } } };
        for ([_][]types.Argument{ &no_number, &required, &signed, &maybe_node, &more, whole[0..1], whole[1..] }) |arguments|
            try testing.expect(makerRefusal(.{ .name = "walk", .idlType = walker, .extAttrs = &made, .arguments = arguments }, 1) != null);
    }
    // A node is no walker: it takes no number.
    try testing.expect(makerRefusal(.{ .name = "o", .idlType = .{ .type = "Node" }, .extAttrs = &made, .arguments = &whole }, 1) != null);
}

test "an operation that evaluates an expression is a direct member: after a text and a node, with what a call may leave out" {
    const text: types.Argument = .{ .name = "expression", .idlType = .{ .type = "DOMString" } };
    const node: types.Argument = .{ .name = "contextNode", .idlType = .{ .type = "Node" } };
    const resolver: types.Argument = .{ .name = "resolver", .idlType = .{ .type = "XPathNSResolver", .nullable = true }, .optional = true };
    const kind: types.Argument = .{ .name = "type", .idlType = .{ .type = "unsigned short" }, .optional = true };
    var whole = [_]types.Argument{ text, node, resolver, kind };
    // (No [NewObject]: the IDL lets it answer with the result that it is given, which nobody does.)
    const result: types.IDLType = .{ .type = "XPathResult" };
    try testing.expectEqual(@as(?[]const u8, null), makerRefusal(.{ .name = "evaluate", .idlType = result, .arguments = &whole }, 1));
    var number = [_]types.Argument{ text, .{ .name = "n", .idlType = .{ .type = "unsigned long" } } };
    var maybe_node = [_]types.Argument{ text, .{ .name = "contextNode", .idlType = .{ .type = "Node", .nullable = true } } };
    var any_number = [_]types.Argument{ text, node, .{ .name = "more", .idlType = .{ .type = "Node" }, .variadic = true, .optional = true } };
    for ([_][]types.Argument{ &number, &maybe_node, &any_number, whole[0..0] }) |arguments| try testing.expect(makerRefusal(.{ .name = "evaluate", .idlType = result, .arguments = arguments }, 1) != null);
}

test "an entry is checked against its definer's own member, and one that names none is no error" {
    const attributes = [_]types.Attribute{
        .{ .name = "nodeType", .idlType = .{ .type = "unsigned short" }, .readonly = true },
        .{ .name = "firstElementChild", .idlType = .{ .type = "Element" }, .readonly = true, .mixin = "ParentNode" },
    };
    const list = [_]Entry{.{ .definer = "Box", .member = "nodeType" }};
    try check("Box", &attributes, &.{}, &list, Typed{ .answer = "u16" });
    try testing.expectError(error.DirectMember, check("Box", &attributes, &.{}, &list, Typed{ .answer = "EventHandler" }));
    try check("Box", &attributes, &.{}, &.{.{ .definer = "Box", .member = "missing" }}, Typed{ .answer = "u16" });
    // A mixin's member is listed under the mixin, and checked there.
    try check("Box", &attributes, &.{}, &.{.{ .definer = "Box", .member = "firstElementChild" }}, Typed{ .answer = "EventHandler" });
    // Another definer's entries are not this one's.
    try check("Box", &attributes, &.{}, &.{.{ .definer = "Other", .member = "missing" }}, Typed{ .answer = "u16" });
}

test "a constructor is direct when its one argument is a callback function it is listed with" {
    var callback = [_]types.Argument{.{ .name = "callback", .idlType = .{ .type = "MutationCallback" } }};
    var other = [_]types.Argument{.{ .name = "callback", .idlType = .{ .type = "ReportingObserverCallback" } }};
    var more = [_]types.Argument{ callback[0], .{ .name = "init", .idlType = .{ .type = "BoxInit" }, .optional = true } };
    var maybe = [_]types.Argument{.{ .name = "callback", .idlType = .{ .type = "MutationCallback" }, .optional = true }};
    try testing.expectEqual(@as(?[]const u8, null), constructorRefusal(&.{.{ .arguments = &callback }}));
    try testing.expect(constructorRefusal(&.{.{ .arguments = &other }}) != null);
    try testing.expect(constructorRefusal(&.{.{ .arguments = &more }}) != null);
    try testing.expect(constructorRefusal(&.{.{ .arguments = &maybe }}) != null);
}

test "an operation is direct that takes a node and an options object it is listed with" {
    var observe = [_]types.Argument{ .{ .name = "target", .idlType = .{ .type = "Node" } }, .{ .name = "options", .idlType = .{ .type = "MutationObserverInit" }, .optional = true } };
    const op: types.Operation = .{ .name = "observe", .idlType = .{ .type = "undefined" }, .arguments = &observe };
    try testing.expectEqual(@as(?[]const u8, null), operationRefusal(op, 1));
    try testing.expect(operationRefusal(op, 2) != null);
    observe[1].optional = false;
    try testing.expect(operationRefusal(op, 1) != null);
    observe[1].optional = true;
    observe[0].idlType.nullable = true;
    try testing.expect(operationRefusal(op, 1) != null);
    observe[0].idlType.nullable = false;
    observe[1].idlType.type = "GetRootNodeOptions";
    try testing.expect(operationRefusal(op, 1) != null);
}

test "a static operation is direct that makes an object of a list of its like" {
    var item: types.IDLType = .{ .type = "Box" };
    var signals = [_]types.Argument{.{ .name = "boxes", .idlType = .{ .type = "sequence", .sequence = &item } }};
    var op: types.Operation = .{ .name = "any", .idlType = .{ .type = "Box" }, .arguments = &signals, .static = true };
    try testing.expectEqual(@as(?[]const u8, null), staticRefusal(op, 1));
    try testing.expect(staticRefusal(op, 2) != null);
    op.static = false;
    try testing.expect(staticRefusal(op, 1) != null);
    op.static = true;
    op.idlType.type = "Lid";
    try testing.expect(staticRefusal(op, 1) != null);
    op.idlType.type = "Box";
    signals[0].optional = true;
    try testing.expect(staticRefusal(op, 1) != null);
    signals[0] = .{ .name = "box", .idlType = .{ .type = "Box" } };
    try testing.expect(staticRefusal(op, 1) != null);
}

test "a constructor is direct when its first argument is a string and it asks for no other" {
    var name = [_]types.Argument{ .{ .name = "type", .idlType = .{ .type = "DOMString" } }, .{ .name = "init", .idlType = .{ .type = "BoxInit" }, .optional = true } };
    var maybe = [_]types.Argument{.{ .name = "type", .idlType = .{ .type = "DOMString" }, .optional = true }};
    var two = [_]types.Argument{ .{ .name = "a", .idlType = .{ .type = "DOMString" } }, .{ .name = "b", .idlType = .{ .type = "DOMString" } } };
    var number = [_]types.Argument{.{ .name = "x", .idlType = .{ .type = "long" } }};
    var html = [_]types.ExtendedAttribute{.{ .name = "HTMLConstructor" }};
    const good: types.Constructor = .{ .arguments = &name };
    try testing.expectEqual(@as(?[]const u8, null), constructorRefusal(&.{good}));
    try testing.expect(constructorRefusal(&.{}) != null);
    try testing.expect(constructorRefusal(&.{ good, good }) != null);
    try testing.expect(constructorRefusal(&.{.{}}) != null);
    try testing.expectEqual(@as(?[]const u8, null), constructorRefusal(&.{.{ .arguments = &maybe }}));
    try testing.expect(constructorRefusal(&.{.{ .arguments = &number }}) != null);
    try testing.expect(constructorRefusal(&.{.{ .arguments = &two }}) != null);
    two[1].optional = true;
    try testing.expectEqual(@as(?[]const u8, null), constructorRefusal(&.{.{ .arguments = &two }}));
    two[0].optional = true;
    try testing.expectEqual(@as(?[]const u8, null), constructorRefusal(&.{.{ .arguments = &two }}));
    try testing.expect(constructorRefusal(&.{.{ .arguments = &name, .extAttrs = &html }}) != null);
    try testing.expect(hasConstructor(&constructors, "Event") and hasConstructor(&constructors, "CustomEvent") and !hasConstructor(&constructors, "Node"));
}

test "a constructor is answered from plain arguments when it is the interface's one, and not HTML's" {
    var arguments = [_]types.Argument{ .{ .name = "type", .idlType = .{ .type = "DOMString" } }, .{ .name = "init", .idlType = .{ .type = "EventInit" }, .optional = true } };
    var html = [_]types.ExtendedAttribute{.{ .name = "HTMLConstructor" }};
    try testing.expectEqual(@as(?[]const u8, null), plainConstructorRefusal(&.{.{}}));
    try testing.expectEqual(@as(?[]const u8, null), plainConstructorRefusal(&.{.{ .arguments = &arguments }}));
    try testing.expect(plainConstructorRefusal(&.{}) != null);
    try testing.expect(plainConstructorRefusal(&.{ .{}, .{} }) != null);
    try testing.expect(plainConstructorRefusal(&.{.{ .extAttrs = &html }}) != null);
    // Of one with no state there is nothing to give its constructor, or to write.
    var given = [_]types.Argument{.{ .name = "x", .idlType = .{ .type = "long" }, .optional = true }};
    try testing.expectEqual(@as(?[]const u8, null), statelessRefusal(&.{.{}}, &.{.{ .name = "encoding", .idlType = .{ .type = "DOMString" }, .readonly = true }}, false));
    try testing.expect(statelessRefusal(&.{.{ .arguments = &given }}, &.{}, false) != null);
    try testing.expect(statelessRefusal(&.{.{}}, &.{.{ .name = "x", .idlType = .{ .type = "long" }, .readonly = false }}, false) != null);
    try testing.expect(statelessRefusal(&.{.{}}, &.{}, true) != null);
    // Numbers alone, and what each is when it is not given.
    var numbers = [_]types.Argument{ .{ .name = "x", .idlType = .{ .type = "unrestricted double" }, .optional = true, .default = .{ .integer = 0 } }, .{ .name = "w", .idlType = .{ .type = "unrestricted double" }, .optional = true, .default = .{ .integer = 1 } } };
    const alone: OfNumbers = .{ .interface = "Point" };
    try testing.expectEqual(@as(?[]const u8, null), numbersRefusal(&.{.{ .arguments = &numbers }}, alone));
    try testing.expect(numbersRefusal(&.{.{}}, alone) != null);
    try testing.expect(numbersRefusal(&.{.{ .arguments = &given }}, alone) != null);
    numbers[1].default = .{ .float = 0.5 };
    try testing.expect(numbersRefusal(&.{.{ .arguments = &numbers }}, alone) != null);
    // Or others than it is given, which are made of the one thing that it takes.
    const others: OfNumbers = .{ .interface = "Matrix", .numbers = &matrix_numbers };
    try testing.expectEqual(@as(?[]const u8, null), numbersRefusal(&.{.{ .arguments = &given }}, others));
    try testing.expect(numbersRefusal(&.{.{ .arguments = &numbers }}, others) != null);
    try testing.expect(numbersRefusal(&.{.{ .arguments = &given }}, .{ .interface = "Matrix", .numbers = &matrix_beside }) != null);
    // One in both lists is asked for its `direct_constructor` first, which has to take less then: Event's takes all there is.
    try testing.expect(!hasConstructor(&plain_constructors, "Event") and !hasConstructor(&plain_constructors, "CustomEvent"));
}
