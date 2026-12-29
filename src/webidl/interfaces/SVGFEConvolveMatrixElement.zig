//! Generated from: filter-effects.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const SVGFEConvolveMatrixElementImpl = @import("impls").SVGFEConvolveMatrixElement;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const SVGElement = @import("interfaces").SVGElement;
const SVGFilterPrimitiveStandardAttributes = @import("mixins").SVGFilterPrimitiveStandardAttributes;
const DOMStringMap = @import("interfaces").DOMStringMap;
const CSSOMString = @import("typedefs").CSSOMString;
const HTMLCollection = @import("interfaces").HTMLCollection;
const SVGAnimatedBoolean = @import("interfaces").SVGAnimatedBoolean;
const ViewTransitionUpdateCallbackOrStartViewTransitionOptions = @import("typedefs").ViewTransitionUpdateCallbackOrStartViewTransitionOptions;
const GeometryNode = @import("typedefs").GeometryNode;
const NamedNodeMap = @import("interfaces").NamedNodeMap;
const DOMPointInit = @import("dictionaries").DOMPointInit;
const USVString = @import("typedefs").USVString;
const Element = @import("interfaces").Element;
const CheckVisibilityOptions = @import("dictionaries").CheckVisibilityOptions;
const BoxQuadOptions = @import("dictionaries").BoxQuadOptions;
const FocusableAreasOption = @import("dictionaries").FocusableAreasOption;
const EventListenerOptionsOrBoolean = @import("typedefs").EventListenerOptionsOrBoolean;
const TrustedHTMLOrDOMString = @import("typedefs").TrustedHTMLOrDOMString;
const EventListener = @import("interfaces").EventListener;
const CSSStyleProperties = @import("interfaces").CSSStyleProperties;
const WritableStream = @import("interfaces").WritableStream;
const CSSPseudoElement = @import("interfaces").CSSPseudoElement;
const SetHTMLOptions = @import("dictionaries").SetHTMLOptions;
const SVGAnimatedInteger = @import("interfaces").SVGAnimatedInteger;
const Node = @import("interfaces").Node;
const CustomElementRegistry = @import("interfaces").CustomElementRegistry;
const Range = @import("interfaces").Range;
const Animation = @import("interfaces").Animation;
const Event = @import("interfaces").Event;
const FocusOptions = @import("dictionaries").FocusOptions;
const TrustedTypeOrDOMString = @import("typedefs").TrustedTypeOrDOMString;
const DOMRectList = @import("interfaces").DOMRectList;
const DOMString = @import("typedefs").DOMString;
const Document = @import("interfaces").Document;
const ObservableEventListenerOptions = @import("dictionaries").ObservableEventListenerOptions;
const SVGAnimatedNumber = @import("interfaces").SVGAnimatedNumber;
const GetHTMLOptions = @import("dictionaries").GetHTMLOptions;
const ScrollToOptions = @import("dictionaries").ScrollToOptions;
const DOMRectReadOnly = @import("interfaces").DOMRectReadOnly;
const DOMQuad = @import("interfaces").DOMQuad;
const HTMLSlotElement = @import("interfaces").HTMLSlotElement;
const SetHTMLUnsafeOptionsOrTrustedHTMLParserOptions = @import("typedefs").SetHTMLUnsafeOptionsOrTrustedHTMLParserOptions;
const OnErrorEventHandler = @import("typedefs").OnErrorEventHandler;
const SVGAnimatedEnumeration = @import("interfaces").SVGAnimatedEnumeration;
const StylePropertyMapReadOnly = @import("interfaces").StylePropertyMapReadOnly;
const DOMTokenList = @import("interfaces").DOMTokenList;
const ScrollResult = @import("dictionaries").ScrollResult;
const DOMRect = @import("interfaces").DOMRect;
const ViewTransition = @import("interfaces").ViewTransition;
const SpatialNavigationSearchOptions = @import("dictionaries").SpatialNavigationSearchOptions;
const GetAnimationsOptions = @import("dictionaries").GetAnimationsOptions;
const SVGAnimatedString = @import("interfaces").SVGAnimatedString;
const EventHandler = @import("typedefs").EventHandler;
const ConvertCoordinateOptions = @import("dictionaries").ConvertCoordinateOptions;
const SVGAnimatedLength = @import("interfaces").SVGAnimatedLength;
const UnrestrictedDoubleOrKeyframeAnimationOptions = @import("typedefs").UnrestrictedDoubleOrKeyframeAnimationOptions;
const SpatialNavigationDirection = @import("enums").SpatialNavigationDirection;
const StylePropertyMap = @import("interfaces").StylePropertyMap;
const ShadowRoot = @import("interfaces").ShadowRoot;
const Attr = @import("interfaces").Attr;
const TrustedHTML = @import("interfaces").TrustedHTML;
const DOMQuadInit = @import("dictionaries").DOMQuadInit;
const NodeList = @import("interfaces").NodeList;
const FullscreenOptions = @import("dictionaries").FullscreenOptions;
const AriaNotificationOptions = @import("dictionaries").AriaNotificationOptions;
const Observable = @import("interfaces").Observable;
const DOMPoint = @import("interfaces").DOMPoint;
const BooleanOrScrollIntoViewOptions = @import("typedefs").BooleanOrScrollIntoViewOptions;
const PointerLockOptions = @import("dictionaries").PointerLockOptions;
const SVGAnimatedNumberList = @import("interfaces").SVGAnimatedNumberList;
const GetRootNodeOptions = @import("dictionaries").GetRootNodeOptions;
const ShadowRootInit = @import("dictionaries").ShadowRootInit;
const SVGSVGElement = @import("interfaces").SVGSVGElement;
const AddEventListenerOptionsOrBoolean = @import("typedefs").AddEventListenerOptionsOrBoolean;

pub const SVGFEConvolveMatrixElement = struct {
    pub const Meta = struct {
        pub const name = "SVGFEConvolveMatrixElement";
        pub const is_mixin = false;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = SVGElement.State;
        pub const ParentInterface = SVGElement;
        pub const MixinTypes = &.{
            SVGFilterPrimitiveStandardAttributes,
        };
        pub const extended_attributes = .{
            .{ .name = "Exposed", .value = .{ .identifier = "Window" } },
        };

        /// Global contexts where this interface is exposed
        pub const exposed_in = .{ .Window = true };

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("SVGFEConvolveMatrixElement", implemented, .{
            .{ "in1", "get_in1", null },
            .{ "orderX", "get_orderX", null },
            .{ "orderY", "get_orderY", null },
            .{ "kernelMatrix", "get_kernelMatrix", null },
            .{ "divisor", "get_divisor", null },
            .{ "bias", "get_bias", null },
            .{ "targetX", "get_targetX", null },
            .{ "targetY", "get_targetY", null },
            .{ "edgeMode", "get_edgeMode", null },
            .{ "kernelUnitLengthX", "get_kernelUnitLengthX", null },
            .{ "kernelUnitLengthY", "get_kernelUnitLengthY", null },
            .{ "preserveAlpha", "get_preserveAlpha", null },
            .{ "x", "get_x", null },
            .{ "y", "get_y", null },
            .{ "width", "get_width", null },
            .{ "height", "get_height", null },
            .{ "result", "get_result", null },
        });

        /// [SameObject] attributes whose child the owner keeps (in its State, its rare
        /// data or its impl): the binding ties the child's wrapper to the owner's.
        pub const same_object_attributes = .{
            "in1",
            "orderX",
            "orderY",
            "kernelMatrix",
            "divisor",
            "bias",
            "targetX",
            "targetY",
            "edgeMode",
            "kernelUnitLengthX",
            "kernelUnitLengthY",
            "preserveAlpha",
            "x",
            "y",
            "width",
            "height",
            "result",
        };

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{});

        /// Constants binding hints for V8Interface (JS name, getter fn name)
        pub const constants = .{
            .{ "SVG_EDGEMODE_UNKNOWN", "get_SVG_EDGEMODE_UNKNOWN" },
            .{ "SVG_EDGEMODE_DUPLICATE", "get_SVG_EDGEMODE_DUPLICATE" },
            .{ "SVG_EDGEMODE_WRAP", "get_SVG_EDGEMODE_WRAP" },
            .{ "SVG_EDGEMODE_NONE", "get_SVG_EDGEMODE_NONE" },
        };

        /// Methods defined/overridden by this interface
        pub const own_methods = .{};

        /// Methods inherited from parent/mixins (rely on V8 prototype chain)
        pub const inherited_methods = .{
            "addEventListener",
            "removeEventListener",
            "dispatchEvent",
            "when",
            "getRootNode",
            "hasChildNodes",
            "normalize",
            "cloneNode",
            "isEqualNode",
            "isSameNode",
            "compareDocumentPosition",
            "contains",
            "lookupPrefix",
            "lookupNamespaceURI",
            "isDefaultNamespace",
            "insertBefore",
            "appendChild",
            "replaceChild",
            "removeChild",
            "hasAttributes",
            "getAttributeNames",
            "getAttribute",
            "getAttributeNS",
            "setAttribute",
            "setAttributeNS",
            "removeAttribute",
            "removeAttributeNS",
            "toggleAttribute",
            "hasAttribute",
            "hasAttributeNS",
            "getAttributeNode",
            "getAttributeNodeNS",
            "setAttributeNode",
            "setAttributeNodeNS",
            "removeAttributeNode",
            "attachShadow",
            "closest",
            "matches",
            "webkitMatchesSelector",
            "getElementsByTagName",
            "getElementsByTagNameNS",
            "getElementsByClassName",
            "insertAdjacentElement",
            "insertAdjacentText",
            "getSpatialNavigationContainer",
            "focusableAreas",
            "spatialNavigationSearch",
            "pseudo",
            "computedStyleMap",
            "startViewTransition",
            "getClientRects",
            "getBoundingClientRect",
            "checkVisibility",
            "scrollIntoView",
            "scroll",
            "scroll",
            "scrollTo",
            "scrollTo",
            "scrollBy",
            "scrollBy",
            "webkitRequestFullscreen",
            "webkitRequestFullScreen",
            "requestFullscreen",
            "streamHTML",
            "streamAppendHTML",
            "streamPrependHTML",
            "streamHTMLUnsafe",
            "streamAppendHTMLUnsafe",
            "streamPrependHTMLUnsafe",
            "setHTML",
            "appendHTML",
            "prependHTML",
            "setHTMLUnsafe",
            "appendHTMLUnsafe",
            "prependHTMLUnsafe",
            "getHTML",
            "insertAdjacentHTML",
            "setPointerCapture",
            "releasePointerCapture",
            "hasPointerCapture",
            "requestPointerLock",
            "scrollIntoViewIfNeeded",
            "getRegionFlowRanges",
            "getBoxQuads",
            "convertQuadFromNode",
            "convertRectFromNode",
            "convertPointFromNode",
            "prepend",
            "append",
            "replaceChildren",
            "moveBefore",
            "querySelector",
            "querySelectorAll",
            "streamBeforeHTML",
            "streamAfterHTML",
            "streamReplaceWithHTML",
            "streamBeforeHTMLUnsafe",
            "streamAfterHTMLUnsafe",
            "streamReplaceWithHTMLUnsafe",
            "beforeHTML",
            "afterHTML",
            "replaceWithHTML",
            "beforeHTMLUnsafe",
            "afterHTMLUnsafe",
            "replaceWithHTMLUnsafe",
            "before",
            "after",
            "replaceWith",
            "remove",
            "ariaNotify",
            "animate",
            "getAnimations",
            "focus",
            "blur",
        };

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("SVGFEConvolveMatrixElement", implemented, .{
            .{ "in1", "get_in1", null },
            .{ "orderX", "get_orderX", null },
            .{ "orderY", "get_orderY", null },
            .{ "kernelMatrix", "get_kernelMatrix", null },
            .{ "divisor", "get_divisor", null },
            .{ "bias", "get_bias", null },
            .{ "targetX", "get_targetX", null },
            .{ "targetY", "get_targetY", null },
            .{ "edgeMode", "get_edgeMode", null },
            .{ "kernelUnitLengthX", "get_kernelUnitLengthX", null },
            .{ "kernelUnitLengthY", "get_kernelUnitLengthY", null },
            .{ "preserveAlpha", "get_preserveAlpha", null },
            .{ "x", "get_x", null },
            .{ "y", "get_y", null },
            .{ "width", "get_width", null },
            .{ "height", "get_height", null },
            .{ "result", "get_result", null },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("SVGFEConvolveMatrixElement", implemented, .{});

        pub const has_constructor = false;
    };

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            cached_in1: ?*runtime.Instance = null,
            cached_in1_generation: u64 = 0,
            cached_orderX: ?*runtime.Instance = null,
            cached_orderX_generation: u64 = 0,
            cached_orderY: ?*runtime.Instance = null,
            cached_orderY_generation: u64 = 0,
            cached_kernelMatrix: ?*runtime.Instance = null,
            cached_kernelMatrix_generation: u64 = 0,
            cached_divisor: ?*runtime.Instance = null,
            cached_divisor_generation: u64 = 0,
            cached_bias: ?*runtime.Instance = null,
            cached_bias_generation: u64 = 0,
            cached_targetX: ?*runtime.Instance = null,
            cached_targetX_generation: u64 = 0,
            cached_targetY: ?*runtime.Instance = null,
            cached_targetY_generation: u64 = 0,
            cached_edgeMode: ?*runtime.Instance = null,
            cached_edgeMode_generation: u64 = 0,
            cached_kernelUnitLengthX: ?*runtime.Instance = null,
            cached_kernelUnitLengthX_generation: u64 = 0,
            cached_kernelUnitLengthY: ?*runtime.Instance = null,
            cached_kernelUnitLengthY_generation: u64 = 0,
            cached_preserveAlpha: ?*runtime.Instance = null,
            cached_preserveAlpha_generation: u64 = 0,
            cached_x: ?*runtime.Instance = null,
            cached_x_generation: u64 = 0,
            cached_y: ?*runtime.Instance = null,
            cached_y_generation: u64 = 0,
            cached_width: ?*runtime.Instance = null,
            cached_width_generation: u64 = 0,
            cached_height: ?*runtime.Instance = null,
            cached_height_generation: u64 = 0,
            cached_result: ?*runtime.Instance = null,
            cached_result_generation: u64 = 0,
            _internal: ?*SVGFEConvolveMatrixElementImpl.InternalState = null,
        },
    );

    // ========================================
    // Constants (static getters)
    // ========================================

    /// WebIDL constant: const unsigned short SVG_EDGEMODE_UNKNOWN = 0;
    pub fn get_SVG_EDGEMODE_UNKNOWN() u16 {
        return 0;
    }

    /// WebIDL constant: const unsigned short SVG_EDGEMODE_DUPLICATE = 1;
    pub fn get_SVG_EDGEMODE_DUPLICATE() u16 {
        return 1;
    }

    /// WebIDL constant: const unsigned short SVG_EDGEMODE_WRAP = 2;
    pub fn get_SVG_EDGEMODE_WRAP() u16 {
        return 2;
    }

    /// WebIDL constant: const unsigned short SVG_EDGEMODE_NONE = 3;
    pub fn get_SVG_EDGEMODE_NONE() u16 {
        return 3;
    }

    const delegates = .{
        .get_SVG_EDGEMODE_DUPLICATE = &get_SVG_EDGEMODE_DUPLICATE,
        .get_SVG_EDGEMODE_NONE = &get_SVG_EDGEMODE_NONE,
        .get_SVG_EDGEMODE_UNKNOWN = &get_SVG_EDGEMODE_UNKNOWN,
        .get_SVG_EDGEMODE_WRAP = &get_SVG_EDGEMODE_WRAP,
        .get_bias = if (implemented.get_bias) &get_bias else null,
        .get_divisor = if (implemented.get_divisor) &get_divisor else null,
        .get_edgeMode = if (implemented.get_edgeMode) &get_edgeMode else null,
        .get_height = if (implemented.get_height) &get_height else null,
        .get_in1 = if (implemented.get_in1) &get_in1 else null,
        .get_kernelMatrix = if (implemented.get_kernelMatrix) &get_kernelMatrix else null,
        .get_kernelUnitLengthX = if (implemented.get_kernelUnitLengthX) &get_kernelUnitLengthX else null,
        .get_kernelUnitLengthY = if (implemented.get_kernelUnitLengthY) &get_kernelUnitLengthY else null,
        .get_orderX = if (implemented.get_orderX) &get_orderX else null,
        .get_orderY = if (implemented.get_orderY) &get_orderY else null,
        .get_preserveAlpha = if (implemented.get_preserveAlpha) &get_preserveAlpha else null,
        .get_result = if (implemented.get_result) &get_result else null,
        .get_targetX = if (implemented.get_targetX) &get_targetX else null,
        .get_targetY = if (implemented.get_targetY) &get_targetY else null,
        .get_width = if (implemented.get_width) &get_width else null,
        .get_x = if (implemented.get_x) &get_x else null,
        .get_y = if (implemented.get_y) &get_y else null,

        .deinit = &deinit,
    };
    pub const vtable = runtime.buildVTable(&delegates, Meta.name, State);

    /// Make a new instance: the construction chain, this interface's State
    /// and vtable.
    pub fn init(allocator: std.mem.Allocator, ctx: runtime.Context) !*runtime.Instance {
        return initChain(allocator, State, &vtable, ctx, .{});
    }

    /// Make a new instance with construction arguments: facts given at
    /// construction, as a C++ constructor's parameters. Each field of `args`
    /// must be taken by an impl on the chain (its `construction_args`).
    pub fn initWith(allocator: std.mem.Allocator, ctx: runtime.Context, args: anytype) !*runtime.Instance {
        inline for (@typeInfo(@TypeOf(args)).@"struct".field_names) |field_name| {
            if (comptime !takesConstructionArg(field_name)) @compileError("SVGFEConvolveMatrixElement has no construction argument '" ++ field_name ++ "'");
        }
        return initChain(allocator, State, &vtable, ctx, args);
    }

    /// The construction chain for a descendant's State and vtable, for an
    /// impl that still chains by hand.
    pub fn initWithState(
        allocator: std.mem.Allocator,
        comptime StateType: type,
        vtable_ptr: *const runtime.VTable,
        ctx: runtime.Context,
    ) !*runtime.Instance {
        return initChain(allocator, StateType, vtable_ptr, ctx, .{});
    }

    /// The construction chain: the parent interface's, then the impl's own
    /// steps (`initOwn`), whose failure unwinds the parent's part and frees
    /// the slot. An impl that still defines `init` chains by hand.
    pub inline fn initChain(
        allocator: std.mem.Allocator,
        comptime StateType: type,
        vtable_ptr: *const runtime.VTable,
        ctx: runtime.Context,
        args: anytype,
    ) !*runtime.Instance {
        if (comptime @hasDecl(SVGFEConvolveMatrixElementImpl, "init") and @hasDecl(SVGFEConvolveMatrixElementImpl, "initOwn")) @compileError("SVGFEConvolveMatrixElementImpl defines both init and initOwn");
        if (comptime @hasDecl(SVGFEConvolveMatrixElementImpl, "init")) return SVGFEConvolveMatrixElementImpl.init(allocator, StateType, vtable_ptr, ctx);
        const instance = try Meta.ParentInterface.initChain(allocator, StateType, vtable_ptr, ctx, args);
        if (comptime @hasDecl(SVGFEConvolveMatrixElementImpl, "initOwn")) {
            errdefer {
                Meta.ParentInterface.deinitChain(instance);
                runtime.gc.releaseStorage(instance);
            }
            try SVGFEConvolveMatrixElementImpl.initOwn(instance, allocator, StateType, args);
        }
        return instance;
    }

    /// Whether an impl on the construction chain takes the construction
    /// argument `name`. A level that chains by hand passes nothing on.
    pub fn takesConstructionArg(comptime name: []const u8) bool {
        if (comptime @hasDecl(SVGFEConvolveMatrixElementImpl, "init")) return false;
        if (comptime @hasDecl(SVGFEConvolveMatrixElementImpl, "construction_args")) {
            inline for (SVGFEConvolveMatrixElementImpl.construction_args) |arg| {
                if (comptime std.mem.eql(u8, arg, name)) return true;
            }
        }
        return Meta.ParentInterface.takesConstructionArg(name);
    }

    /// The vtable's destructor: the destruction chain.
    pub fn deinit(instance: *runtime.Instance) void {
        deinitChain(instance);
    }

    /// The destruction chain: the impl's own part (`deinitOwn`), then the
    /// parent interface's - construction in reverse. An impl that still
    /// defines `deinit` chains by hand.
    pub inline fn deinitChain(instance: *runtime.Instance) void {
        if (comptime @hasDecl(SVGFEConvolveMatrixElementImpl, "deinit") and @hasDecl(SVGFEConvolveMatrixElementImpl, "deinitOwn")) @compileError("SVGFEConvolveMatrixElementImpl defines both deinit and deinitOwn");
        @import("dom").same_object_cache.end(State, instance);
        if (comptime @hasDecl(SVGFEConvolveMatrixElementImpl, "deinit")) return SVGFEConvolveMatrixElementImpl.deinit(instance);
        if (comptime @hasDecl(SVGFEConvolveMatrixElementImpl, "deinitOwn")) SVGFEConvolveMatrixElementImpl.deinitOwn(instance);
        Meta.ParentInterface.deinitChain(instance);
    }

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "SVGFEConvolveMatrixElement")) {
            if (comptime @hasDecl(impls.SVGFEConvolveMatrixElement, "installHooks")) impls.SVGFEConvolveMatrixElement.installHooks();
        }
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_in1(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_in1 orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_in1_generation)) cached else null;
    }

    pub fn get_in1(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_in1) @compileError("SVGFEConvolveMatrixElementImpl declares no get_in1: SVGFEConvolveMatrixElement.in1 is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_in1(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_in1(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "in1", .per_miss);
        state.own.cached_in1 = value;
        state.own.cached_in1_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_orderX(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_orderX orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_orderX_generation)) cached else null;
    }

    pub fn get_orderX(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_orderX) @compileError("SVGFEConvolveMatrixElementImpl declares no get_orderX: SVGFEConvolveMatrixElement.orderX is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_orderX(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_orderX(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "orderX", .per_miss);
        state.own.cached_orderX = value;
        state.own.cached_orderX_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_orderY(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_orderY orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_orderY_generation)) cached else null;
    }

    pub fn get_orderY(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_orderY) @compileError("SVGFEConvolveMatrixElementImpl declares no get_orderY: SVGFEConvolveMatrixElement.orderY is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_orderY(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_orderY(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "orderY", .per_miss);
        state.own.cached_orderY = value;
        state.own.cached_orderY_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_kernelMatrix(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_kernelMatrix orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_kernelMatrix_generation)) cached else null;
    }

    pub fn get_kernelMatrix(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_kernelMatrix) @compileError("SVGFEConvolveMatrixElementImpl declares no get_kernelMatrix: SVGFEConvolveMatrixElement.kernelMatrix is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_kernelMatrix(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_kernelMatrix(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "kernelMatrix", .per_miss);
        state.own.cached_kernelMatrix = value;
        state.own.cached_kernelMatrix_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_divisor(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_divisor orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_divisor_generation)) cached else null;
    }

    pub fn get_divisor(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_divisor) @compileError("SVGFEConvolveMatrixElementImpl declares no get_divisor: SVGFEConvolveMatrixElement.divisor is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_divisor(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_divisor(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "divisor", .per_miss);
        state.own.cached_divisor = value;
        state.own.cached_divisor_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_bias(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_bias orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_bias_generation)) cached else null;
    }

    pub fn get_bias(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_bias) @compileError("SVGFEConvolveMatrixElementImpl declares no get_bias: SVGFEConvolveMatrixElement.bias is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_bias(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_bias(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "bias", .per_miss);
        state.own.cached_bias = value;
        state.own.cached_bias_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_targetX(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_targetX orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_targetX_generation)) cached else null;
    }

    pub fn get_targetX(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_targetX) @compileError("SVGFEConvolveMatrixElementImpl declares no get_targetX: SVGFEConvolveMatrixElement.targetX is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_targetX(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_targetX(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "targetX", .per_miss);
        state.own.cached_targetX = value;
        state.own.cached_targetX_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_targetY(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_targetY orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_targetY_generation)) cached else null;
    }

    pub fn get_targetY(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_targetY) @compileError("SVGFEConvolveMatrixElementImpl declares no get_targetY: SVGFEConvolveMatrixElement.targetY is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_targetY(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_targetY(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "targetY", .per_miss);
        state.own.cached_targetY = value;
        state.own.cached_targetY_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_edgeMode(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_edgeMode orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_edgeMode_generation)) cached else null;
    }

    pub fn get_edgeMode(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_edgeMode) @compileError("SVGFEConvolveMatrixElementImpl declares no get_edgeMode: SVGFEConvolveMatrixElement.edgeMode is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_edgeMode(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_edgeMode(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "edgeMode", .per_miss);
        state.own.cached_edgeMode = value;
        state.own.cached_edgeMode_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_kernelUnitLengthX(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_kernelUnitLengthX orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_kernelUnitLengthX_generation)) cached else null;
    }

    pub fn get_kernelUnitLengthX(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_kernelUnitLengthX) @compileError("SVGFEConvolveMatrixElementImpl declares no get_kernelUnitLengthX: SVGFEConvolveMatrixElement.kernelUnitLengthX is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_kernelUnitLengthX(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_kernelUnitLengthX(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "kernelUnitLengthX", .per_miss);
        state.own.cached_kernelUnitLengthX = value;
        state.own.cached_kernelUnitLengthX_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_kernelUnitLengthY(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_kernelUnitLengthY orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_kernelUnitLengthY_generation)) cached else null;
    }

    pub fn get_kernelUnitLengthY(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_kernelUnitLengthY) @compileError("SVGFEConvolveMatrixElementImpl declares no get_kernelUnitLengthY: SVGFEConvolveMatrixElement.kernelUnitLengthY is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_kernelUnitLengthY(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_kernelUnitLengthY(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "kernelUnitLengthY", .per_miss);
        state.own.cached_kernelUnitLengthY = value;
        state.own.cached_kernelUnitLengthY_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_preserveAlpha(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_preserveAlpha orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_preserveAlpha_generation)) cached else null;
    }

    pub fn get_preserveAlpha(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_preserveAlpha) @compileError("SVGFEConvolveMatrixElementImpl declares no get_preserveAlpha: SVGFEConvolveMatrixElement.preserveAlpha is not implemented");
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_preserveAlpha(state)) |cached| return cached;
        const value = try SVGFEConvolveMatrixElementImpl.get_preserveAlpha(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "preserveAlpha", .per_miss);
        state.own.cached_preserveAlpha = value;
        state.own.cached_preserveAlpha_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_x(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_x orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_x_generation)) cached else null;
    }

    pub fn get_x(instance: *runtime.Instance) anyerror!*runtime.Instance {
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_x(state)) |cached| return cached;
        const value = try mixins.SVGFilterPrimitiveStandardAttributes.get_x(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "x", .per_miss);
        state.own.cached_x = value;
        state.own.cached_x_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_y(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_y orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_y_generation)) cached else null;
    }

    pub fn get_y(instance: *runtime.Instance) anyerror!*runtime.Instance {
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_y(state)) |cached| return cached;
        const value = try mixins.SVGFilterPrimitiveStandardAttributes.get_y(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "y", .per_miss);
        state.own.cached_y = value;
        state.own.cached_y_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_width(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_width orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_width_generation)) cached else null;
    }

    pub fn get_width(instance: *runtime.Instance) anyerror!*runtime.Instance {
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_width(state)) |cached| return cached;
        const value = try mixins.SVGFilterPrimitiveStandardAttributes.get_width(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "width", .per_miss);
        state.own.cached_width = value;
        state.own.cached_width_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_height(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_height orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_height_generation)) cached else null;
    }

    pub fn get_height(instance: *runtime.Instance) anyerror!*runtime.Instance {
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_height(state)) |cached| return cached;
        const value = try mixins.SVGFilterPrimitiveStandardAttributes.get_height(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "height", .per_miss);
        state.own.cached_height = value;
        state.own.cached_height_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// Extended attributes: [SameObject]
    pub inline fn kept_result(state: *const State) ?*runtime.Instance {
        const cached = state.own.cached_result orelse return null;
        return if (@import("dom").same_object_cache.liveChild(cached, state.own.cached_result_generation)) cached else null;
    }

    pub fn get_result(instance: *runtime.Instance) anyerror!*runtime.Instance {
        const state = instance.getState(State);
        // [SameObject] - Return cached instance
        if (kept_result(state)) |cached| return cached;
        const value = try mixins.SVGFilterPrimitiveStandardAttributes.get_result(instance);
        try @import("dom").same_object_cache.madeHolder(instance, value, "result", .per_miss);
        state.own.cached_result = value;
        state.own.cached_result_generation = runtime.SlabAllocator.generationOf(value);
        return value;
    }

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_in1 = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_in1"),
        .get_orderX = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_orderX"),
        .get_orderY = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_orderY"),
        .get_kernelMatrix = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_kernelMatrix"),
        .get_divisor = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_divisor"),
        .get_bias = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_bias"),
        .get_targetX = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_targetX"),
        .get_targetY = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_targetY"),
        .get_edgeMode = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_edgeMode"),
        .get_kernelUnitLengthX = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_kernelUnitLengthX"),
        .get_kernelUnitLengthY = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_kernelUnitLengthY"),
        .get_preserveAlpha = @hasDecl(SVGFEConvolveMatrixElementImpl, "get_preserveAlpha"),
        .get_x = mixins.SVGFilterPrimitiveStandardAttributes.implemented.get_x,
        .get_y = mixins.SVGFilterPrimitiveStandardAttributes.implemented.get_y,
        .get_width = mixins.SVGFilterPrimitiveStandardAttributes.implemented.get_width,
        .get_height = mixins.SVGFilterPrimitiveStandardAttributes.implemented.get_height,
        .get_result = mixins.SVGFilterPrimitiveStandardAttributes.implemented.get_result,
    };
};
