//! Generated from: html.idl
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const std = @import("std");
const runtime = @import("runtime");
const webidl = @import("webidl");
const HTMLInputElementImpl = @import("impls").HTMLInputElement;
const mixins = @import("mixins");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const HTMLElement = @import("interfaces").HTMLElement;
const PopoverTargetAttributes = @import("mixins").PopoverTargetAttributes;
const DOMStringMap = @import("interfaces").DOMStringMap;
const CSSOMString = @import("typedefs").CSSOMString;
const HTMLCollection = @import("interfaces").HTMLCollection;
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
const BooleanOrUnrestrictedDoubleOrDOMString = @import("typedefs").BooleanOrUnrestrictedDoubleOrDOMString;
const CSSStyleProperties = @import("interfaces").CSSStyleProperties;
const WritableStream = @import("interfaces").WritableStream;
const CSSPseudoElement = @import("interfaces").CSSPseudoElement;
const ShowPopoverOptions = @import("dictionaries").ShowPopoverOptions;
const SetHTMLOptions = @import("dictionaries").SetHTMLOptions;
const FileList = @import("interfaces").FileList;
const Node = @import("interfaces").Node;
const CustomElementRegistry = @import("interfaces").CustomElementRegistry;
const Range = @import("interfaces").Range;
const Animation = @import("interfaces").Animation;
const Event = @import("interfaces").Event;
const FocusOptions = @import("dictionaries").FocusOptions;
const TogglePopoverOptionsOrBoolean = @import("typedefs").TogglePopoverOptionsOrBoolean;
const TrustedTypeOrDOMString = @import("typedefs").TrustedTypeOrDOMString;
const ValidityState = @import("interfaces").ValidityState;
const DOMRectList = @import("interfaces").DOMRectList;
const DOMString = @import("typedefs").DOMString;
const Document = @import("interfaces").Document;
const ObservableEventListenerOptions = @import("dictionaries").ObservableEventListenerOptions;
const GetHTMLOptions = @import("dictionaries").GetHTMLOptions;
const OnErrorEventHandler = @import("typedefs").OnErrorEventHandler;
const ScrollToOptions = @import("dictionaries").ScrollToOptions;
const DOMRectReadOnly = @import("interfaces").DOMRectReadOnly;
const DOMQuad = @import("interfaces").DOMQuad;
const HTMLSlotElement = @import("interfaces").HTMLSlotElement;
const SelectionMode = @import("enums").SelectionMode;
const SetHTMLUnsafeOptionsOrTrustedHTMLParserOptions = @import("typedefs").SetHTMLUnsafeOptionsOrTrustedHTMLParserOptions;
const StylePropertyMapReadOnly = @import("interfaces").StylePropertyMapReadOnly;
const ScrollResult = @import("dictionaries").ScrollResult;
const DOMTokenList = @import("interfaces").DOMTokenList;
const EditContext = @import("interfaces").EditContext;
const DOMRect = @import("interfaces").DOMRect;
const ElementInternals = @import("interfaces").ElementInternals;
const ViewTransition = @import("interfaces").ViewTransition;
const HTMLFormElement = @import("interfaces").HTMLFormElement;
const SpatialNavigationSearchOptions = @import("dictionaries").SpatialNavigationSearchOptions;
const GetAnimationsOptions = @import("dictionaries").GetAnimationsOptions;
const EventHandler = @import("typedefs").EventHandler;
const ConvertCoordinateOptions = @import("dictionaries").ConvertCoordinateOptions;
const UnrestrictedDoubleOrKeyframeAnimationOptions = @import("typedefs").UnrestrictedDoubleOrKeyframeAnimationOptions;
const SpatialNavigationDirection = @import("enums").SpatialNavigationDirection;
const StylePropertyMap = @import("interfaces").StylePropertyMap;
const ShadowRoot = @import("interfaces").ShadowRoot;
const Attr = @import("interfaces").Attr;
const TrustedHTML = @import("interfaces").TrustedHTML;
const NodeList = @import("interfaces").NodeList;
const DOMQuadInit = @import("dictionaries").DOMQuadInit;
const FullscreenOptions = @import("dictionaries").FullscreenOptions;
const AriaNotificationOptions = @import("dictionaries").AriaNotificationOptions;
const Observable = @import("interfaces").Observable;
const DOMPoint = @import("interfaces").DOMPoint;
const HTMLDataListElement = @import("interfaces").HTMLDataListElement;
const BooleanOrScrollIntoViewOptions = @import("typedefs").BooleanOrScrollIntoViewOptions;
const PointerLockOptions = @import("dictionaries").PointerLockOptions;
const GetRootNodeOptions = @import("dictionaries").GetRootNodeOptions;
const ShadowRootInit = @import("dictionaries").ShadowRootInit;
const FileSystemEntry = @import("interfaces").FileSystemEntry;
const AddEventListenerOptionsOrBoolean = @import("typedefs").AddEventListenerOptionsOrBoolean;

pub const HTMLInputElement = struct {
    pub const Meta = struct {
        pub const name = "HTMLInputElement";
        pub const is_mixin = false;
        pub const is_callback_interface = false;
        pub const spec_url: ?[]const u8 = null;
        pub const BaseType = HTMLElement.State;
        pub const ParentInterface = HTMLElement;
        pub const MixinTypes = &.{
            PopoverTargetAttributes,
        };
        pub const extended_attributes = .{
            .{ .name = "Exposed", .value = .{ .identifier = "Window" } },
        };

        /// Global contexts where this interface is exposed
        pub const exposed_in = .{ .Window = true };

        /// Property binding hints for V8Interface (JS name, getter fn name, setter fn name or null) - ONLY own properties,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const properties = webidl.exposure.attributes("HTMLInputElement", implemented, .{
            .{ "accept", "get_accept", "set_accept" },
            .{ "alpha", "get_alpha", "set_alpha" },
            .{ "alt", "get_alt", "set_alt" },
            .{ "autocomplete", "get_autocomplete", "set_autocomplete" },
            .{ "defaultChecked", "get_defaultChecked", "set_defaultChecked" },
            .{ "checked", "get_checked", "set_checked" },
            .{ "colorSpace", "get_colorSpace", "set_colorSpace" },
            .{ "dirName", "get_dirName", "set_dirName" },
            .{ "disabled", "get_disabled", "set_disabled" },
            .{ "form", "get_form", null },
            .{ "files", "get_files", "set_files" },
            .{ "formAction", "get_formAction", "set_formAction" },
            .{ "formEnctype", "get_formEnctype", "set_formEnctype" },
            .{ "formMethod", "get_formMethod", "set_formMethod" },
            .{ "formNoValidate", "get_formNoValidate", "set_formNoValidate" },
            .{ "formTarget", "get_formTarget", "set_formTarget" },
            .{ "height", "get_height", "set_height" },
            .{ "indeterminate", "get_indeterminate", "set_indeterminate" },
            .{ "list", "get_list", null },
            .{ "max", "get_max", "set_max" },
            .{ "maxLength", "get_maxLength", "set_maxLength" },
            .{ "min", "get_min", "set_min" },
            .{ "minLength", "get_minLength", "set_minLength" },
            .{ "multiple", "get_multiple", "set_multiple" },
            .{ "name", "get_name", "set_name" },
            .{ "pattern", "get_pattern", "set_pattern" },
            .{ "placeholder", "get_placeholder", "set_placeholder" },
            .{ "readOnly", "get_readOnly", "set_readOnly" },
            .{ "required", "get_required", "set_required" },
            .{ "size", "get_size", "set_size" },
            .{ "src", "get_src", "set_src" },
            .{ "step", "get_step", "set_step" },
            .{ "type", "get_type", "set_type" },
            .{ "defaultValue", "get_defaultValue", "set_defaultValue" },
            .{ "value", "get_value", "set_value" },
            .{ "valueAsDate", "get_valueAsDate", "set_valueAsDate" },
            .{ "valueAsNumber", "get_valueAsNumber", "set_valueAsNumber" },
            .{ "width", "get_width", "set_width" },
            .{ "willValidate", "get_willValidate", null },
            .{ "validity", "get_validity", null },
            .{ "validationMessage", "get_validationMessage", null },
            .{ "labels", "get_labels", null },
            .{ "selectionStart", "get_selectionStart", "set_selectionStart" },
            .{ "selectionEnd", "get_selectionEnd", "set_selectionEnd" },
            .{ "selectionDirection", "get_selectionDirection", "set_selectionDirection" },
            .{ "webkitdirectory", "get_webkitdirectory", "set_webkitdirectory" },
            .{ "webkitEntries", "get_webkitEntries", null },
            .{ "capture", "get_capture", "set_capture" },
            .{ "align", "get_align", "set_align" },
            .{ "useMap", "get_useMap", "set_useMap" },
            .{ "hspace", "get_hspace", "set_hspace" },
            .{ "vspace", "get_vspace", "set_vspace" },
            .{ "popoverTargetElement", "get_popoverTargetElement", "set_popoverTargetElement" },
            .{ "popoverTargetAction", "get_popoverTargetAction", "set_popoverTargetAction" },
        });

        /// FrozenArray<T> attributes: their getters return the array as a JSValue, and
        /// the binding gives each isolated world a frozen array of its own.
        pub const frozen_array_attributes = .{
            "webkitEntries",
        };

        /// Method binding hints for V8Interface (JS name, Zig function name, arity) - ONLY own instance methods,
        /// and only those implemented (GH #216: webidl.exposure)
        pub const methods = webidl.exposure.operations(implemented, .{
            .{ "stepUp", "call_stepUp", 0 },
            .{ "stepDown", "call_stepDown", 0 },
            .{ "checkValidity", "call_checkValidity", 0 },
            .{ "reportValidity", "call_reportValidity", 0 },
            .{ "setCustomValidity", "call_setCustomValidity", 1 },
            .{ "select", "call_select", 0 },
            .{ "setRangeText", "call_setRangeText", 1 },
            .{ "setSelectionRange", "call_setSelectionRange", 2 },
            .{ "showPicker", "call_showPicker", 0 },
        });

        /// Methods defined/overridden by this interface
        pub const own_methods = .{
            "stepUp",
            "stepDown",
            "checkValidity",
            "reportValidity",
            "setCustomValidity",
            "select",
            "setRangeText",
            "setSelectionRange",
            "showPicker",
        };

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
            "click",
            "attachInternals",
            "showPopover",
            "hidePopover",
            "togglePopover",
            "scrollParent",
            "focus",
            "blur",
        };

        /// Properties to define eagerly (frequently accessed) - ONLY own properties
        pub const eager_properties = webidl.exposure.attributes("HTMLInputElement", implemented, .{
            .{ "accept", "get_accept", "set_accept" },
            .{ "alpha", "get_alpha", "set_alpha" },
            .{ "alt", "get_alt", "set_alt" },
            .{ "autocomplete", "get_autocomplete", "set_autocomplete" },
            .{ "defaultChecked", "get_defaultChecked", "set_defaultChecked" },
            .{ "checked", "get_checked", "set_checked" },
            .{ "colorSpace", "get_colorSpace", "set_colorSpace" },
            .{ "dirName", "get_dirName", "set_dirName" },
            .{ "disabled", "get_disabled", "set_disabled" },
            .{ "form", "get_form", null },
            .{ "files", "get_files", "set_files" },
            .{ "formAction", "get_formAction", "set_formAction" },
            .{ "formEnctype", "get_formEnctype", "set_formEnctype" },
            .{ "formMethod", "get_formMethod", "set_formMethod" },
            .{ "formNoValidate", "get_formNoValidate", "set_formNoValidate" },
            .{ "formTarget", "get_formTarget", "set_formTarget" },
            .{ "height", "get_height", "set_height" },
            .{ "indeterminate", "get_indeterminate", "set_indeterminate" },
            .{ "list", "get_list", null },
            .{ "max", "get_max", "set_max" },
            .{ "maxLength", "get_maxLength", "set_maxLength" },
            .{ "min", "get_min", "set_min" },
            .{ "minLength", "get_minLength", "set_minLength" },
            .{ "multiple", "get_multiple", "set_multiple" },
            .{ "name", "get_name", "set_name" },
            .{ "pattern", "get_pattern", "set_pattern" },
            .{ "placeholder", "get_placeholder", "set_placeholder" },
            .{ "readOnly", "get_readOnly", "set_readOnly" },
            .{ "required", "get_required", "set_required" },
            .{ "size", "get_size", "set_size" },
            .{ "src", "get_src", "set_src" },
            .{ "step", "get_step", "set_step" },
            .{ "type", "get_type", "set_type" },
            .{ "defaultValue", "get_defaultValue", "set_defaultValue" },
            .{ "value", "get_value", "set_value" },
            .{ "valueAsDate", "get_valueAsDate", "set_valueAsDate" },
            .{ "valueAsNumber", "get_valueAsNumber", "set_valueAsNumber" },
            .{ "width", "get_width", "set_width" },
            .{ "willValidate", "get_willValidate", null },
            .{ "validity", "get_validity", null },
            .{ "validationMessage", "get_validationMessage", null },
            .{ "labels", "get_labels", null },
            .{ "selectionStart", "get_selectionStart", "set_selectionStart" },
            .{ "selectionEnd", "get_selectionEnd", "set_selectionEnd" },
            .{ "selectionDirection", "get_selectionDirection", "set_selectionDirection" },
            .{ "webkitdirectory", "get_webkitdirectory", "set_webkitdirectory" },
            .{ "webkitEntries", "get_webkitEntries", null },
            .{ "capture", "get_capture", "set_capture" },
            .{ "align", "get_align", "set_align" },
            .{ "useMap", "get_useMap", "set_useMap" },
            .{ "hspace", "get_hspace", "set_hspace" },
            .{ "vspace", "get_vspace", "set_vspace" },
            .{ "popoverTargetElement", "get_popoverTargetElement", "set_popoverTargetElement" },
            .{ "popoverTargetAction", "get_popoverTargetAction", "set_popoverTargetAction" },
        });

        /// Properties to define lazily (rarely accessed) - ONLY own properties
        pub const lazy_properties = webidl.exposure.attributes("HTMLInputElement", implemented, .{});

        pub const has_constructor = implemented.call_constructor;
    };

    /// HTML 3.2.3 [HTMLConstructor]: the constructor's steps are HTML's "HTML
    /// element constructors" - the binding runs them with
    /// engine.HostHooks.htmlConstructor.
    pub const html_constructor = true;

    pub const State = runtime.FlattenedState(
        Meta.BaseType,
        Meta.MixinTypes,
        struct {
            _internal: ?*HTMLInputElementImpl.InternalState = null,
        },
    );

    const delegates = .{
        .get_accept = if (implemented.get_accept) &get_accept else null,
        .get_align = if (implemented.get_align) &get_align else null,
        .get_alpha = if (implemented.get_alpha) &get_alpha else null,
        .get_alt = if (implemented.get_alt) &get_alt else null,
        .get_autocomplete = if (implemented.get_autocomplete) &get_autocomplete else null,
        .get_capture = if (implemented.get_capture) &get_capture else null,
        .get_checked = if (implemented.get_checked) &get_checked else null,
        .get_colorSpace = if (implemented.get_colorSpace) &get_colorSpace else null,
        .get_defaultChecked = if (implemented.get_defaultChecked) &get_defaultChecked else null,
        .get_defaultValue = if (implemented.get_defaultValue) &get_defaultValue else null,
        .get_dirName = if (implemented.get_dirName) &get_dirName else null,
        .get_disabled = if (implemented.get_disabled) &get_disabled else null,
        .get_files = if (implemented.get_files) &get_files else null,
        .get_form = if (implemented.get_form) &get_form else null,
        .get_formAction = if (implemented.get_formAction) &get_formAction else null,
        .get_formEnctype = if (implemented.get_formEnctype) &get_formEnctype else null,
        .get_formMethod = if (implemented.get_formMethod) &get_formMethod else null,
        .get_formNoValidate = if (implemented.get_formNoValidate) &get_formNoValidate else null,
        .get_formTarget = if (implemented.get_formTarget) &get_formTarget else null,
        .get_height = if (implemented.get_height) &get_height else null,
        .get_hspace = if (implemented.get_hspace) &get_hspace else null,
        .get_indeterminate = if (implemented.get_indeterminate) &get_indeterminate else null,
        .get_labels = if (implemented.get_labels) &get_labels else null,
        .get_list = if (implemented.get_list) &get_list else null,
        .get_max = if (implemented.get_max) &get_max else null,
        .get_maxLength = if (implemented.get_maxLength) &get_maxLength else null,
        .get_min = if (implemented.get_min) &get_min else null,
        .get_minLength = if (implemented.get_minLength) &get_minLength else null,
        .get_multiple = if (implemented.get_multiple) &get_multiple else null,
        .get_name = if (implemented.get_name) &get_name else null,
        .get_pattern = if (implemented.get_pattern) &get_pattern else null,
        .get_placeholder = if (implemented.get_placeholder) &get_placeholder else null,
        .get_popoverTargetAction = if (implemented.get_popoverTargetAction) &get_popoverTargetAction else null,
        .get_popoverTargetElement = if (implemented.get_popoverTargetElement) &get_popoverTargetElement else null,
        .get_readOnly = if (implemented.get_readOnly) &get_readOnly else null,
        .get_required = if (implemented.get_required) &get_required else null,
        .get_selectionDirection = if (implemented.get_selectionDirection) &get_selectionDirection else null,
        .get_selectionEnd = if (implemented.get_selectionEnd) &get_selectionEnd else null,
        .get_selectionStart = if (implemented.get_selectionStart) &get_selectionStart else null,
        .get_size = if (implemented.get_size) &get_size else null,
        .get_src = if (implemented.get_src) &get_src else null,
        .get_step = if (implemented.get_step) &get_step else null,
        .get_type = if (implemented.get_type) &get_type else null,
        .get_useMap = if (implemented.get_useMap) &get_useMap else null,
        .get_validationMessage = if (implemented.get_validationMessage) &get_validationMessage else null,
        .get_validity = if (implemented.get_validity) &get_validity else null,
        .get_value = if (implemented.get_value) &get_value else null,
        .get_valueAsDate = if (implemented.get_valueAsDate) &get_valueAsDate else null,
        .get_valueAsNumber = if (implemented.get_valueAsNumber) &get_valueAsNumber else null,
        .get_vspace = if (implemented.get_vspace) &get_vspace else null,
        .get_webkitEntries = if (implemented.get_webkitEntries) &get_webkitEntries else null,
        .get_webkitdirectory = if (implemented.get_webkitdirectory) &get_webkitdirectory else null,
        .get_width = if (implemented.get_width) &get_width else null,
        .get_willValidate = if (implemented.get_willValidate) &get_willValidate else null,

        .set_accept = if (implemented.set_accept) &set_accept else null,
        .set_align = if (implemented.set_align) &set_align else null,
        .set_alpha = if (implemented.set_alpha) &set_alpha else null,
        .set_alt = if (implemented.set_alt) &set_alt else null,
        .set_autocomplete = if (implemented.set_autocomplete) &set_autocomplete else null,
        .set_capture = if (implemented.set_capture) &set_capture else null,
        .set_checked = if (implemented.set_checked) &set_checked else null,
        .set_colorSpace = if (implemented.set_colorSpace) &set_colorSpace else null,
        .set_defaultChecked = if (implemented.set_defaultChecked) &set_defaultChecked else null,
        .set_defaultValue = if (implemented.set_defaultValue) &set_defaultValue else null,
        .set_dirName = if (implemented.set_dirName) &set_dirName else null,
        .set_disabled = if (implemented.set_disabled) &set_disabled else null,
        .set_files = if (implemented.set_files) &set_files else null,
        .set_formAction = if (implemented.set_formAction) &set_formAction else null,
        .set_formEnctype = if (implemented.set_formEnctype) &set_formEnctype else null,
        .set_formMethod = if (implemented.set_formMethod) &set_formMethod else null,
        .set_formNoValidate = if (implemented.set_formNoValidate) &set_formNoValidate else null,
        .set_formTarget = if (implemented.set_formTarget) &set_formTarget else null,
        .set_height = if (implemented.set_height) &set_height else null,
        .set_hspace = if (implemented.set_hspace) &set_hspace else null,
        .set_indeterminate = if (implemented.set_indeterminate) &set_indeterminate else null,
        .set_max = if (implemented.set_max) &set_max else null,
        .set_maxLength = if (implemented.set_maxLength) &set_maxLength else null,
        .set_min = if (implemented.set_min) &set_min else null,
        .set_minLength = if (implemented.set_minLength) &set_minLength else null,
        .set_multiple = if (implemented.set_multiple) &set_multiple else null,
        .set_name = if (implemented.set_name) &set_name else null,
        .set_pattern = if (implemented.set_pattern) &set_pattern else null,
        .set_placeholder = if (implemented.set_placeholder) &set_placeholder else null,
        .set_popoverTargetAction = if (implemented.set_popoverTargetAction) &set_popoverTargetAction else null,
        .set_popoverTargetElement = if (implemented.set_popoverTargetElement) &set_popoverTargetElement else null,
        .set_readOnly = if (implemented.set_readOnly) &set_readOnly else null,
        .set_required = if (implemented.set_required) &set_required else null,
        .set_selectionDirection = if (implemented.set_selectionDirection) &set_selectionDirection else null,
        .set_selectionEnd = if (implemented.set_selectionEnd) &set_selectionEnd else null,
        .set_selectionStart = if (implemented.set_selectionStart) &set_selectionStart else null,
        .set_size = if (implemented.set_size) &set_size else null,
        .set_src = if (implemented.set_src) &set_src else null,
        .set_step = if (implemented.set_step) &set_step else null,
        .set_type = if (implemented.set_type) &set_type else null,
        .set_useMap = if (implemented.set_useMap) &set_useMap else null,
        .set_value = if (implemented.set_value) &set_value else null,
        .set_valueAsDate = if (implemented.set_valueAsDate) &set_valueAsDate else null,
        .set_valueAsNumber = if (implemented.set_valueAsNumber) &set_valueAsNumber else null,
        .set_vspace = if (implemented.set_vspace) &set_vspace else null,
        .set_webkitdirectory = if (implemented.set_webkitdirectory) &set_webkitdirectory else null,
        .set_width = if (implemented.set_width) &set_width else null,

        .call_checkValidity = if (implemented.call_checkValidity) &call_checkValidity else null,
        .call_reportValidity = if (implemented.call_reportValidity) &call_reportValidity else null,
        .call_select = if (implemented.call_select) &call_select else null,
        .call_setCustomValidity = if (implemented.call_setCustomValidity) &call_setCustomValidity else null,
        .call_setRangeText = if (implemented.call_setRangeText) &call_setRangeText else null,
        .call_setSelectionRange = if (implemented.call_setSelectionRange) &call_setSelectionRange else null,
        .call_showPicker = if (implemented.call_showPicker) &call_showPicker else null,
        .call_stepDown = if (implemented.call_stepDown) &call_stepDown else null,
        .call_stepUp = if (implemented.call_stepUp) &call_stepUp else null,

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
            if (comptime !takesConstructionArg(field_name)) @compileError("HTMLInputElement has no construction argument '" ++ field_name ++ "'");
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
        if (comptime @hasDecl(HTMLInputElementImpl, "init") and @hasDecl(HTMLInputElementImpl, "initOwn")) @compileError("HTMLInputElementImpl defines both init and initOwn");
        if (comptime @hasDecl(HTMLInputElementImpl, "init")) return HTMLInputElementImpl.init(allocator, StateType, vtable_ptr, ctx);
        const instance = try Meta.ParentInterface.initChain(allocator, StateType, vtable_ptr, ctx, args);
        if (comptime @hasDecl(HTMLInputElementImpl, "initOwn")) {
            errdefer {
                Meta.ParentInterface.deinitChain(instance);
                runtime.gc.releaseStorage(instance);
            }
            try HTMLInputElementImpl.initOwn(instance, allocator, StateType, args);
        }
        return instance;
    }

    /// Whether an impl on the construction chain takes the construction
    /// argument `name`. A level that chains by hand passes nothing on.
    pub fn takesConstructionArg(comptime name: []const u8) bool {
        if (comptime @hasDecl(HTMLInputElementImpl, "init")) return false;
        if (comptime @hasDecl(HTMLInputElementImpl, "construction_args")) {
            inline for (HTMLInputElementImpl.construction_args) |arg| {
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
        if (comptime @hasDecl(HTMLInputElementImpl, "deinit") and @hasDecl(HTMLInputElementImpl, "deinitOwn")) @compileError("HTMLInputElementImpl defines both deinit and deinitOwn");
        if (comptime @hasDecl(HTMLInputElementImpl, "deinit")) return HTMLInputElementImpl.deinit(instance);
        if (comptime @hasDecl(HTMLInputElementImpl, "deinitOwn")) HTMLInputElementImpl.deinitOwn(instance);
        Meta.ParentInterface.deinitChain(instance);
    }

    /// The impl's process-wide hooks, installed once at process start
    /// (crane.Process, through the root's process_hooks).
    pub fn installHooks() void {
        const impls = @import("impls");
        if (comptime @hasDecl(impls, "HTMLInputElement")) {
            if (comptime @hasDecl(impls.HTMLInputElement, "installHooks")) impls.HTMLInputElement.installHooks();
        }
    }

    pub const constructor_required_arguments: usize = 0;

    /// WebIDL constructor
    /// Note: Uses ctx.allocator internally for all allocations to ensure
    /// consistency with deinit which uses instance.ctx.allocator
    pub fn call_constructor(ctx: runtime.Context) !*runtime.Instance {
        if (comptime !implemented.call_constructor) @compileError("HTMLInputElementImpl declares no call_constructor: HTMLInputElement's constructor is not implemented");
        if (comptime @FieldType(std.meta.ArgsTuple(@TypeOf(HTMLInputElementImpl.call_constructor)), "0") == *runtime.Instance) {
            // WebIDL 3.7.1 step 1.8: internally create a new object implementing
            // the interface. Until it is returned, the construction is its only
            // owner: a failed step frees it whole.
            const instance = try init(ctx.allocator, ctx);
            errdefer runtime.gc.releaseFailedConstruction(instance);
            // Step 1.9: perform the constructor steps with object as this.
            try HTMLInputElementImpl.call_constructor(instance);
            return instance;
        } else {
            // A factory: the impl makes the object, and frees it whole when a
            // step fails (tools/lint_constructors.zig).
            return try HTMLInputElementImpl.call_constructor(ctx);
        }
    }

    const reflection = @import("dom").reflection;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_accept(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_accept")) return try HTMLInputElementImpl.get_accept(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "accept" });
    }

    pub const direct_accept = if (@hasDecl(HTMLInputElementImpl, "direct_accept")) HTMLInputElementImpl.direct_accept else if (@hasDecl(HTMLInputElementImpl, "get_accept")) {} else reflection.Direct(runtime.DOMString, .{ .name = "accept" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_accept(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_accept")) return try HTMLInputElementImpl.set_accept(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "accept" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_alpha(instance: *runtime.Instance) anyerror!bool {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_alpha")) return try HTMLInputElementImpl.get_alpha(instance);
        return try reflection.get(bool, instance, .{ .name = "alpha" });
    }

    pub const direct_alpha = if (@hasDecl(HTMLInputElementImpl, "direct_alpha")) HTMLInputElementImpl.direct_alpha else if (@hasDecl(HTMLInputElementImpl, "get_alpha")) {} else reflection.Direct(bool, .{ .name = "alpha" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_alpha(instance: *runtime.Instance, value: bool) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_alpha")) return try HTMLInputElementImpl.set_alpha(instance, value);
        try reflection.set(bool, instance, .{ .name = "alpha" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_alt(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_alt")) return try HTMLInputElementImpl.get_alt(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "alt" });
    }

    pub const direct_alt = if (@hasDecl(HTMLInputElementImpl, "direct_alt")) HTMLInputElementImpl.direct_alt else if (@hasDecl(HTMLInputElementImpl, "get_alt")) {} else reflection.Direct(runtime.DOMString, .{ .name = "alt" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_alt(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_alt")) return try HTMLInputElementImpl.set_alt(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "alt" }, value);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn get_autocomplete(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime !implemented.get_autocomplete) @compileError("HTMLInputElementImpl declares no get_autocomplete: HTMLInputElement.autocomplete is not implemented");
        return try HTMLInputElementImpl.get_autocomplete(instance);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn set_autocomplete(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_autocomplete")) return try HTMLInputElementImpl.set_autocomplete(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "autocomplete" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect="checked"]
    pub fn get_defaultChecked(instance: *runtime.Instance) anyerror!bool {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_defaultChecked")) return try HTMLInputElementImpl.get_defaultChecked(instance);
        return try reflection.get(bool, instance, .{ .name = "checked" });
    }

    pub const direct_defaultChecked = if (@hasDecl(HTMLInputElementImpl, "direct_defaultChecked")) HTMLInputElementImpl.direct_defaultChecked else if (@hasDecl(HTMLInputElementImpl, "get_defaultChecked")) {} else reflection.Direct(bool, .{ .name = "checked" }).read;

    /// Extended attributes: [CEReactions], [Reflect="checked"]
    pub fn set_defaultChecked(instance: *runtime.Instance, value: bool) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_defaultChecked")) return try HTMLInputElementImpl.set_defaultChecked(instance, value);
        try reflection.set(bool, instance, .{ .name = "checked" }, value);
    }

    pub fn get_checked(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(HTMLInputElementImpl, "get_checked")) try HTMLInputElementImpl.get_checked(instance) else try @import("dom").direct_getter.value(bool, instance, direct_checked);
    }

    pub fn set_checked(instance: *runtime.Instance, value: bool) anyerror!void {
        if (comptime !implemented.set_checked) @compileError("HTMLInputElementImpl declares no set_checked: HTMLInputElement.checked is not implemented");
        try HTMLInputElementImpl.set_checked(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_colorSpace(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime !implemented.get_colorSpace) @compileError("HTMLInputElementImpl declares no get_colorSpace: HTMLInputElement.colorSpace is not implemented");
        return try HTMLInputElementImpl.get_colorSpace(instance);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_colorSpace(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        if (comptime !implemented.set_colorSpace) @compileError("HTMLInputElementImpl declares no set_colorSpace: HTMLInputElement.colorSpace is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HTMLInputElementImpl.set_colorSpace(instance, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_dirName(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_dirName")) return try HTMLInputElementImpl.get_dirName(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "dirname" });
    }

    pub const direct_dirName = if (@hasDecl(HTMLInputElementImpl, "direct_dirName")) HTMLInputElementImpl.direct_dirName else if (@hasDecl(HTMLInputElementImpl, "get_dirName")) {} else reflection.Direct(runtime.DOMString, .{ .name = "dirname" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_dirName(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_dirName")) return try HTMLInputElementImpl.set_dirName(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "dirname" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_disabled(instance: *runtime.Instance) anyerror!bool {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_disabled")) return try HTMLInputElementImpl.get_disabled(instance);
        return try reflection.get(bool, instance, .{ .name = "disabled" });
    }

    pub const direct_disabled = if (@hasDecl(HTMLInputElementImpl, "direct_disabled")) HTMLInputElementImpl.direct_disabled else if (@hasDecl(HTMLInputElementImpl, "get_disabled")) {} else reflection.Direct(bool, .{ .name = "disabled" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_disabled(instance: *runtime.Instance, value: bool) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_disabled")) return try HTMLInputElementImpl.set_disabled(instance, value);
        try reflection.set(bool, instance, .{ .name = "disabled" }, value);
    }

    pub fn get_form(instance: *runtime.Instance) anyerror!?*runtime.Instance {
        return if (comptime @hasDecl(HTMLInputElementImpl, "get_form")) try HTMLInputElementImpl.get_form(instance) else try @import("dom").direct_getter.value(?*runtime.Instance, instance, direct_form);
    }

    pub fn get_files(instance: *runtime.Instance) anyerror!?*runtime.Instance {
        if (comptime !implemented.get_files) @compileError("HTMLInputElementImpl declares no get_files: HTMLInputElement.files is not implemented");
        return try HTMLInputElementImpl.get_files(instance);
    }

    pub fn set_files(instance: *runtime.Instance, value: ?*runtime.Instance) anyerror!void {
        if (comptime !implemented.set_files) @compileError("HTMLInputElementImpl declares no set_files: HTMLInputElement.files is not implemented");
        try HTMLInputElementImpl.set_files(instance, value);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn get_formAction(instance: *runtime.Instance) anyerror!runtime.USVString {
        if (comptime !implemented.get_formAction) @compileError("HTMLInputElementImpl declares no get_formAction: HTMLInputElement.formAction is not implemented");
        return try HTMLInputElementImpl.get_formAction(instance);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn set_formAction(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_formAction")) return try HTMLInputElementImpl.set_formAction(instance, value);
        try reflection.set(runtime.USVString, instance, .{ .name = "formaction" }, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_formEnctype(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime !implemented.get_formEnctype) @compileError("HTMLInputElementImpl declares no get_formEnctype: HTMLInputElement.formEnctype is not implemented");
        return try HTMLInputElementImpl.get_formEnctype(instance);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_formEnctype(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        if (comptime !implemented.set_formEnctype) @compileError("HTMLInputElementImpl declares no set_formEnctype: HTMLInputElement.formEnctype is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HTMLInputElementImpl.set_formEnctype(instance, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_formMethod(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime !implemented.get_formMethod) @compileError("HTMLInputElementImpl declares no get_formMethod: HTMLInputElement.formMethod is not implemented");
        return try HTMLInputElementImpl.get_formMethod(instance);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_formMethod(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        if (comptime !implemented.set_formMethod) @compileError("HTMLInputElementImpl declares no set_formMethod: HTMLInputElement.formMethod is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HTMLInputElementImpl.set_formMethod(instance, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_formNoValidate(instance: *runtime.Instance) anyerror!bool {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_formNoValidate")) return try HTMLInputElementImpl.get_formNoValidate(instance);
        return try reflection.get(bool, instance, .{ .name = "formnovalidate" });
    }

    pub const direct_formNoValidate = if (@hasDecl(HTMLInputElementImpl, "direct_formNoValidate")) HTMLInputElementImpl.direct_formNoValidate else if (@hasDecl(HTMLInputElementImpl, "get_formNoValidate")) {} else reflection.Direct(bool, .{ .name = "formnovalidate" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_formNoValidate(instance: *runtime.Instance, value: bool) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_formNoValidate")) return try HTMLInputElementImpl.set_formNoValidate(instance, value);
        try reflection.set(bool, instance, .{ .name = "formnovalidate" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_formTarget(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_formTarget")) return try HTMLInputElementImpl.get_formTarget(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "formtarget" });
    }

    pub const direct_formTarget = if (@hasDecl(HTMLInputElementImpl, "direct_formTarget")) HTMLInputElementImpl.direct_formTarget else if (@hasDecl(HTMLInputElementImpl, "get_formTarget")) {} else reflection.Direct(runtime.DOMString, .{ .name = "formtarget" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_formTarget(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_formTarget")) return try HTMLInputElementImpl.set_formTarget(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "formtarget" }, value);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn get_height(instance: *runtime.Instance) anyerror!u32 {
        if (comptime !implemented.get_height) @compileError("HTMLInputElementImpl declares no get_height: HTMLInputElement.height is not implemented");
        return try HTMLInputElementImpl.get_height(instance);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn set_height(instance: *runtime.Instance, value: u32) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_height")) return try HTMLInputElementImpl.set_height(instance, value);
        try reflection.set(u32, instance, .{ .name = "height" }, value);
    }

    pub fn get_indeterminate(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(HTMLInputElementImpl, "get_indeterminate")) try HTMLInputElementImpl.get_indeterminate(instance) else try @import("dom").direct_getter.value(bool, instance, direct_indeterminate);
    }

    pub fn set_indeterminate(instance: *runtime.Instance, value: bool) anyerror!void {
        if (comptime !implemented.set_indeterminate) @compileError("HTMLInputElementImpl declares no set_indeterminate: HTMLInputElement.indeterminate is not implemented");
        try HTMLInputElementImpl.set_indeterminate(instance, value);
    }

    pub fn get_list(instance: *runtime.Instance) anyerror!?*runtime.Instance {
        if (comptime !implemented.get_list) @compileError("HTMLInputElementImpl declares no get_list: HTMLInputElement.list is not implemented");
        return try HTMLInputElementImpl.get_list(instance);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_max(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_max")) return try HTMLInputElementImpl.get_max(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "max" });
    }

    pub const direct_max = if (@hasDecl(HTMLInputElementImpl, "direct_max")) HTMLInputElementImpl.direct_max else if (@hasDecl(HTMLInputElementImpl, "get_max")) {} else reflection.Direct(runtime.DOMString, .{ .name = "max" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_max(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_max")) return try HTMLInputElementImpl.set_max(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "max" }, value);
    }

    /// Extended attributes: [CEReactions], [ReflectNonNegative]
    pub fn get_maxLength(instance: *runtime.Instance) anyerror!i32 {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_maxLength")) return try HTMLInputElementImpl.get_maxLength(instance);
        return try reflection.get(i32, instance, .{ .name = "maxlength", .limit = .non_negative });
    }

    pub const direct_maxLength = if (@hasDecl(HTMLInputElementImpl, "direct_maxLength")) HTMLInputElementImpl.direct_maxLength else if (@hasDecl(HTMLInputElementImpl, "get_maxLength")) {} else reflection.Direct(i32, .{ .name = "maxlength", .limit = .non_negative }).read;

    /// Extended attributes: [CEReactions], [ReflectNonNegative]
    pub fn set_maxLength(instance: *runtime.Instance, value: i32) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_maxLength")) return try HTMLInputElementImpl.set_maxLength(instance, value);
        try reflection.set(i32, instance, .{ .name = "maxlength", .limit = .non_negative }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_min(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_min")) return try HTMLInputElementImpl.get_min(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "min" });
    }

    pub const direct_min = if (@hasDecl(HTMLInputElementImpl, "direct_min")) HTMLInputElementImpl.direct_min else if (@hasDecl(HTMLInputElementImpl, "get_min")) {} else reflection.Direct(runtime.DOMString, .{ .name = "min" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_min(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_min")) return try HTMLInputElementImpl.set_min(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "min" }, value);
    }

    /// Extended attributes: [CEReactions], [ReflectNonNegative]
    pub fn get_minLength(instance: *runtime.Instance) anyerror!i32 {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_minLength")) return try HTMLInputElementImpl.get_minLength(instance);
        return try reflection.get(i32, instance, .{ .name = "minlength", .limit = .non_negative });
    }

    pub const direct_minLength = if (@hasDecl(HTMLInputElementImpl, "direct_minLength")) HTMLInputElementImpl.direct_minLength else if (@hasDecl(HTMLInputElementImpl, "get_minLength")) {} else reflection.Direct(i32, .{ .name = "minlength", .limit = .non_negative }).read;

    /// Extended attributes: [CEReactions], [ReflectNonNegative]
    pub fn set_minLength(instance: *runtime.Instance, value: i32) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_minLength")) return try HTMLInputElementImpl.set_minLength(instance, value);
        try reflection.set(i32, instance, .{ .name = "minlength", .limit = .non_negative }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_multiple(instance: *runtime.Instance) anyerror!bool {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_multiple")) return try HTMLInputElementImpl.get_multiple(instance);
        return try reflection.get(bool, instance, .{ .name = "multiple" });
    }

    pub const direct_multiple = if (@hasDecl(HTMLInputElementImpl, "direct_multiple")) HTMLInputElementImpl.direct_multiple else if (@hasDecl(HTMLInputElementImpl, "get_multiple")) {} else reflection.Direct(bool, .{ .name = "multiple" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_multiple(instance: *runtime.Instance, value: bool) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_multiple")) return try HTMLInputElementImpl.set_multiple(instance, value);
        try reflection.set(bool, instance, .{ .name = "multiple" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_name(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_name")) return try HTMLInputElementImpl.get_name(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "name" });
    }

    pub const direct_name = if (@hasDecl(HTMLInputElementImpl, "direct_name")) HTMLInputElementImpl.direct_name else if (@hasDecl(HTMLInputElementImpl, "get_name")) {} else reflection.Direct(runtime.DOMString, .{ .name = "name" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_name(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_name")) return try HTMLInputElementImpl.set_name(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "name" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_pattern(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_pattern")) return try HTMLInputElementImpl.get_pattern(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "pattern" });
    }

    pub const direct_pattern = if (@hasDecl(HTMLInputElementImpl, "direct_pattern")) HTMLInputElementImpl.direct_pattern else if (@hasDecl(HTMLInputElementImpl, "get_pattern")) {} else reflection.Direct(runtime.DOMString, .{ .name = "pattern" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_pattern(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_pattern")) return try HTMLInputElementImpl.set_pattern(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "pattern" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_placeholder(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_placeholder")) return try HTMLInputElementImpl.get_placeholder(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "placeholder" });
    }

    pub const direct_placeholder = if (@hasDecl(HTMLInputElementImpl, "direct_placeholder")) HTMLInputElementImpl.direct_placeholder else if (@hasDecl(HTMLInputElementImpl, "get_placeholder")) {} else reflection.Direct(runtime.DOMString, .{ .name = "placeholder" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_placeholder(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_placeholder")) return try HTMLInputElementImpl.set_placeholder(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "placeholder" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_readOnly(instance: *runtime.Instance) anyerror!bool {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_readOnly")) return try HTMLInputElementImpl.get_readOnly(instance);
        return try reflection.get(bool, instance, .{ .name = "readonly" });
    }

    pub const direct_readOnly = if (@hasDecl(HTMLInputElementImpl, "direct_readOnly")) HTMLInputElementImpl.direct_readOnly else if (@hasDecl(HTMLInputElementImpl, "get_readOnly")) {} else reflection.Direct(bool, .{ .name = "readonly" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_readOnly(instance: *runtime.Instance, value: bool) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_readOnly")) return try HTMLInputElementImpl.set_readOnly(instance, value);
        try reflection.set(bool, instance, .{ .name = "readonly" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_required(instance: *runtime.Instance) anyerror!bool {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_required")) return try HTMLInputElementImpl.get_required(instance);
        return try reflection.get(bool, instance, .{ .name = "required" });
    }

    pub const direct_required = if (@hasDecl(HTMLInputElementImpl, "direct_required")) HTMLInputElementImpl.direct_required else if (@hasDecl(HTMLInputElementImpl, "get_required")) {} else reflection.Direct(bool, .{ .name = "required" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_required(instance: *runtime.Instance, value: bool) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_required")) return try HTMLInputElementImpl.set_required(instance, value);
        try reflection.set(bool, instance, .{ .name = "required" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_size(instance: *runtime.Instance) anyerror!u32 {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_size")) return try HTMLInputElementImpl.get_size(instance);
        return try reflection.get(u32, instance, .{ .name = "size" });
    }

    pub const direct_size = if (@hasDecl(HTMLInputElementImpl, "direct_size")) HTMLInputElementImpl.direct_size else if (@hasDecl(HTMLInputElementImpl, "get_size")) {} else reflection.Direct(u32, .{ .name = "size" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_size(instance: *runtime.Instance, value: u32) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_size")) return try HTMLInputElementImpl.set_size(instance, value);
        try reflection.set(u32, instance, .{ .name = "size" }, value);
    }

    /// Extended attributes: [CEReactions], [ReflectURL]
    pub fn get_src(instance: *runtime.Instance) anyerror!runtime.USVString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_src")) return try HTMLInputElementImpl.get_src(instance);
        return try reflection.get(runtime.USVString, instance, .{ .name = "src", .url = true });
    }

    pub const direct_src = if (@hasDecl(HTMLInputElementImpl, "direct_src")) HTMLInputElementImpl.direct_src else if (@hasDecl(HTMLInputElementImpl, "get_src")) {} else reflection.Direct(runtime.USVString, .{ .name = "src", .url = true }).read;

    /// Extended attributes: [CEReactions], [ReflectURL]
    pub fn set_src(instance: *runtime.Instance, value: runtime.USVString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_src")) return try HTMLInputElementImpl.set_src(instance, value);
        try reflection.set(runtime.USVString, instance, .{ .name = "src", .url = true }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_step(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_step")) return try HTMLInputElementImpl.get_step(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "step" });
    }

    pub const direct_step = if (@hasDecl(HTMLInputElementImpl, "direct_step")) HTMLInputElementImpl.direct_step else if (@hasDecl(HTMLInputElementImpl, "get_step")) {} else reflection.Direct(runtime.DOMString, .{ .name = "step" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_step(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_step")) return try HTMLInputElementImpl.set_step(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "step" }, value);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_type(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(HTMLInputElementImpl, "get_type")) try HTMLInputElementImpl.get_type(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_type);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_type(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        if (comptime !implemented.set_type) @compileError("HTMLInputElementImpl declares no set_type: HTMLInputElement.type is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HTMLInputElementImpl.set_type(instance, value);
    }

    /// Extended attributes: [CEReactions], [Reflect="value"]
    pub fn get_defaultValue(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_defaultValue")) return try HTMLInputElementImpl.get_defaultValue(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "value" });
    }

    pub const direct_defaultValue = if (@hasDecl(HTMLInputElementImpl, "direct_defaultValue")) HTMLInputElementImpl.direct_defaultValue else if (@hasDecl(HTMLInputElementImpl, "get_defaultValue")) {} else reflection.Direct(runtime.DOMString, .{ .name = "value" }).read;

    /// Extended attributes: [CEReactions], [Reflect="value"]
    pub fn set_defaultValue(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_defaultValue")) return try HTMLInputElementImpl.set_defaultValue(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "value" }, value);
    }

    /// Extended attributes: [CEReactions], [LegacyNullToEmptyString]
    pub fn get_value(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(HTMLInputElementImpl, "get_value")) try HTMLInputElementImpl.get_value(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_value);
    }

    /// Extended attributes: [CEReactions], [LegacyNullToEmptyString]
    pub fn set_value(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        if (comptime !implemented.set_value) @compileError("HTMLInputElementImpl declares no set_value: HTMLInputElement.value is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HTMLInputElementImpl.set_value(instance, value);
    }

    pub fn get_valueAsDate(instance: *runtime.Instance) anyerror!?runtime.JSValue {
        if (comptime !implemented.get_valueAsDate) @compileError("HTMLInputElementImpl declares no get_valueAsDate: HTMLInputElement.valueAsDate is not implemented");
        return try HTMLInputElementImpl.get_valueAsDate(instance);
    }

    pub fn set_valueAsDate(instance: *runtime.Instance, value: ?runtime.JSValue) anyerror!void {
        if (comptime !implemented.set_valueAsDate) @compileError("HTMLInputElementImpl declares no set_valueAsDate: HTMLInputElement.valueAsDate is not implemented");
        try HTMLInputElementImpl.set_valueAsDate(instance, value);
    }

    pub fn get_valueAsNumber(instance: *runtime.Instance) anyerror!f64 {
        if (comptime !implemented.get_valueAsNumber) @compileError("HTMLInputElementImpl declares no get_valueAsNumber: HTMLInputElement.valueAsNumber is not implemented");
        return try HTMLInputElementImpl.get_valueAsNumber(instance);
    }

    pub fn set_valueAsNumber(instance: *runtime.Instance, value: f64) anyerror!void {
        if (comptime !implemented.set_valueAsNumber) @compileError("HTMLInputElementImpl declares no set_valueAsNumber: HTMLInputElement.valueAsNumber is not implemented");
        try HTMLInputElementImpl.set_valueAsNumber(instance, value);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn get_width(instance: *runtime.Instance) anyerror!u32 {
        if (comptime !implemented.get_width) @compileError("HTMLInputElementImpl declares no get_width: HTMLInputElement.width is not implemented");
        return try HTMLInputElementImpl.get_width(instance);
    }

    /// Extended attributes: [CEReactions], [ReflectSetter]
    pub fn set_width(instance: *runtime.Instance, value: u32) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_width")) return try HTMLInputElementImpl.set_width(instance, value);
        try reflection.set(u32, instance, .{ .name = "width" }, value);
    }

    pub fn get_willValidate(instance: *runtime.Instance) anyerror!bool {
        return if (comptime @hasDecl(HTMLInputElementImpl, "get_willValidate")) try HTMLInputElementImpl.get_willValidate(instance) else try @import("dom").direct_getter.value(bool, instance, direct_willValidate);
    }

    pub fn get_validity(instance: *runtime.Instance) anyerror!*runtime.Instance {
        if (comptime !implemented.get_validity) @compileError("HTMLInputElementImpl declares no get_validity: HTMLInputElement.validity is not implemented");
        return try HTMLInputElementImpl.get_validity(instance);
    }

    pub fn get_validationMessage(instance: *runtime.Instance) anyerror!runtime.DOMString {
        return if (comptime @hasDecl(HTMLInputElementImpl, "get_validationMessage")) try HTMLInputElementImpl.get_validationMessage(instance) else try @import("dom").direct_getter.value(runtime.DOMString, instance, direct_validationMessage);
    }

    pub const kept_labels = HTMLInputElementImpl.kept_labels;

    pub const kept_none_labels = HTMLInputElementImpl.kept_none_labels;

    pub fn get_labels(instance: *runtime.Instance) anyerror!?*runtime.Instance {
        if (comptime !implemented.get_labels) @compileError("HTMLInputElementImpl declares no get_labels: HTMLInputElement.labels is not implemented");
        return try HTMLInputElementImpl.get_labels(instance);
    }

    pub fn get_selectionStart(instance: *runtime.Instance) anyerror!?u32 {
        return if (comptime @hasDecl(HTMLInputElementImpl, "get_selectionStart")) try HTMLInputElementImpl.get_selectionStart(instance) else try @import("dom").direct_getter.value(?u32, instance, direct_selectionStart);
    }

    pub fn set_selectionStart(instance: *runtime.Instance, value: ?u32) anyerror!void {
        if (comptime !implemented.set_selectionStart) @compileError("HTMLInputElementImpl declares no set_selectionStart: HTMLInputElement.selectionStart is not implemented");
        try HTMLInputElementImpl.set_selectionStart(instance, value);
    }

    pub fn get_selectionEnd(instance: *runtime.Instance) anyerror!?u32 {
        return if (comptime @hasDecl(HTMLInputElementImpl, "get_selectionEnd")) try HTMLInputElementImpl.get_selectionEnd(instance) else try @import("dom").direct_getter.value(?u32, instance, direct_selectionEnd);
    }

    pub fn set_selectionEnd(instance: *runtime.Instance, value: ?u32) anyerror!void {
        if (comptime !implemented.set_selectionEnd) @compileError("HTMLInputElementImpl declares no set_selectionEnd: HTMLInputElement.selectionEnd is not implemented");
        try HTMLInputElementImpl.set_selectionEnd(instance, value);
    }

    pub fn get_selectionDirection(instance: *runtime.Instance) anyerror!?runtime.DOMString {
        if (comptime !implemented.get_selectionDirection) @compileError("HTMLInputElementImpl declares no get_selectionDirection: HTMLInputElement.selectionDirection is not implemented");
        return try HTMLInputElementImpl.get_selectionDirection(instance);
    }

    pub fn set_selectionDirection(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
        if (comptime !implemented.set_selectionDirection) @compileError("HTMLInputElementImpl declares no set_selectionDirection: HTMLInputElement.selectionDirection is not implemented");
        try HTMLInputElementImpl.set_selectionDirection(instance, value);
    }

    pub fn get_webkitdirectory(instance: *runtime.Instance) anyerror!bool {
        if (comptime !implemented.get_webkitdirectory) @compileError("HTMLInputElementImpl declares no get_webkitdirectory: HTMLInputElement.webkitdirectory is not implemented");
        return try HTMLInputElementImpl.get_webkitdirectory(instance);
    }

    pub fn set_webkitdirectory(instance: *runtime.Instance, value: bool) anyerror!void {
        if (comptime !implemented.set_webkitdirectory) @compileError("HTMLInputElementImpl declares no set_webkitdirectory: HTMLInputElement.webkitdirectory is not implemented");
        try HTMLInputElementImpl.set_webkitdirectory(instance, value);
    }

    pub fn get_webkitEntries(instance: *runtime.Instance) anyerror!runtime.JSValue {
        if (comptime !implemented.get_webkitEntries) @compileError("HTMLInputElementImpl declares no get_webkitEntries: HTMLInputElement.webkitEntries is not implemented");
        return try HTMLInputElementImpl.get_webkitEntries(instance);
    }

    /// Extended attributes: [CEReactions]
    pub fn get_capture(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime !implemented.get_capture) @compileError("HTMLInputElementImpl declares no get_capture: HTMLInputElement.capture is not implemented");
        return try HTMLInputElementImpl.get_capture(instance);
    }

    /// Extended attributes: [CEReactions]
    pub fn set_capture(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        if (comptime !implemented.set_capture) @compileError("HTMLInputElementImpl declares no set_capture: HTMLInputElement.capture is not implemented");
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        try HTMLInputElementImpl.set_capture(instance, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_align(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_align")) return try HTMLInputElementImpl.get_align(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "align" });
    }

    pub const direct_align = if (@hasDecl(HTMLInputElementImpl, "direct_align")) HTMLInputElementImpl.direct_align else if (@hasDecl(HTMLInputElementImpl, "get_align")) {} else reflection.Direct(runtime.DOMString, .{ .name = "align" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_align(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_align")) return try HTMLInputElementImpl.set_align(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "align" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_useMap(instance: *runtime.Instance) anyerror!runtime.DOMString {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_useMap")) return try HTMLInputElementImpl.get_useMap(instance);
        return try reflection.get(runtime.DOMString, instance, .{ .name = "usemap" });
    }

    pub const direct_useMap = if (@hasDecl(HTMLInputElementImpl, "direct_useMap")) HTMLInputElementImpl.direct_useMap else if (@hasDecl(HTMLInputElementImpl, "get_useMap")) {} else reflection.Direct(runtime.DOMString, .{ .name = "usemap" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_useMap(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_useMap")) return try HTMLInputElementImpl.set_useMap(instance, value);
        try reflection.set(runtime.DOMString, instance, .{ .name = "usemap" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_hspace(instance: *runtime.Instance) anyerror!u32 {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_hspace")) return try HTMLInputElementImpl.get_hspace(instance);
        return try reflection.get(u32, instance, .{ .name = "hspace" });
    }

    pub const direct_hspace = if (@hasDecl(HTMLInputElementImpl, "direct_hspace")) HTMLInputElementImpl.direct_hspace else if (@hasDecl(HTMLInputElementImpl, "get_hspace")) {} else reflection.Direct(u32, .{ .name = "hspace" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_hspace(instance: *runtime.Instance, value: u32) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_hspace")) return try HTMLInputElementImpl.set_hspace(instance, value);
        try reflection.set(u32, instance, .{ .name = "hspace" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn get_vspace(instance: *runtime.Instance) anyerror!u32 {
        if (comptime @hasDecl(HTMLInputElementImpl, "get_vspace")) return try HTMLInputElementImpl.get_vspace(instance);
        return try reflection.get(u32, instance, .{ .name = "vspace" });
    }

    pub const direct_vspace = if (@hasDecl(HTMLInputElementImpl, "direct_vspace")) HTMLInputElementImpl.direct_vspace else if (@hasDecl(HTMLInputElementImpl, "get_vspace")) {} else reflection.Direct(u32, .{ .name = "vspace" }).read;

    /// Extended attributes: [CEReactions], [Reflect]
    pub fn set_vspace(instance: *runtime.Instance, value: u32) anyerror!void {
        // [CEReactions] - Trigger Custom Element lifecycle callbacks
        const ce_scope = runtime.CEReactions.begin(instance);
        defer runtime.CEReactions.end(ce_scope);

        if (comptime @hasDecl(HTMLInputElementImpl, "set_vspace")) return try HTMLInputElementImpl.set_vspace(instance, value);
        try reflection.set(u32, instance, .{ .name = "vspace" }, value);
    }

    /// Extended attributes: [CEReactions], [Reflect="popovertarget"]
    pub const get_popoverTargetElement = mixins.PopoverTargetAttributes.get_popoverTargetElement;
    pub const set_popoverTargetElement = mixins.PopoverTargetAttributes.set_popoverTargetElement;

    /// Extended attributes: [CEReactions]
    pub const get_popoverTargetAction = mixins.PopoverTargetAttributes.get_popoverTargetAction;
    pub const set_popoverTargetAction = mixins.PopoverTargetAttributes.set_popoverTargetAction;

    pub fn call_stepDown(instance: *runtime.Instance, n: webidl.Opt(i32)) anyerror!void {
        if (comptime !implemented.call_stepDown) @compileError("HTMLInputElementImpl declares no call_stepDown: HTMLInputElement.stepDown is not implemented");

        return try HTMLInputElementImpl.call_stepDown(instance, n);
    }

    pub fn call_setCustomValidity(instance: *runtime.Instance, @"error": runtime.DOMString) anyerror!void {
        if (comptime !implemented.call_setCustomValidity) @compileError("HTMLInputElementImpl declares no call_setCustomValidity: HTMLInputElement.setCustomValidity is not implemented");

        return try HTMLInputElementImpl.call_setCustomValidity(instance, @"error");
    }

    pub fn call_reportValidity(instance: *runtime.Instance) anyerror!bool {
        if (comptime !implemented.call_reportValidity) @compileError("HTMLInputElementImpl declares no call_reportValidity: HTMLInputElement.reportValidity is not implemented");
        return try HTMLInputElementImpl.call_reportValidity(instance);
    }

    pub fn call_setSelectionRange(instance: *runtime.Instance, start: u32, end: u32, direction: webidl.Opt(runtime.DOMString)) anyerror!void {
        if (comptime !implemented.call_setSelectionRange) @compileError("HTMLInputElementImpl declares no call_setSelectionRange: HTMLInputElement.setSelectionRange is not implemented");

        return try HTMLInputElementImpl.call_setSelectionRange(instance, start, end, direction);
    }

    pub fn call_checkValidity(instance: *runtime.Instance) anyerror!bool {
        if (comptime !implemented.call_checkValidity) @compileError("HTMLInputElementImpl declares no call_checkValidity: HTMLInputElement.checkValidity is not implemented");
        return try HTMLInputElementImpl.call_checkValidity(instance);
    }

    pub fn call_setRangeText(instance: *runtime.Instance, replacement: runtime.DOMString) anyerror!void {
        if (comptime !implemented.call_setRangeText) @compileError("HTMLInputElementImpl declares no call_setRangeText: HTMLInputElement.setRangeText is not implemented");

        return try HTMLInputElementImpl.call_setRangeText(instance, replacement);
    }

    pub fn call_stepUp(instance: *runtime.Instance, n: webidl.Opt(i32)) anyerror!void {
        if (comptime !implemented.call_stepUp) @compileError("HTMLInputElementImpl declares no call_stepUp: HTMLInputElement.stepUp is not implemented");

        return try HTMLInputElementImpl.call_stepUp(instance, n);
    }

    pub fn call_select(instance: *runtime.Instance) anyerror!void {
        if (comptime !implemented.call_select) @compileError("HTMLInputElementImpl declares no call_select: HTMLInputElement.select is not implemented");
        return try HTMLInputElementImpl.call_select(instance);
    }

    pub fn call_showPicker(instance: *runtime.Instance) anyerror!void {
        if (comptime !implemented.call_showPicker) @compileError("HTMLInputElementImpl declares no call_showPicker: HTMLInputElement.showPicker is not implemented");
        return try HTMLInputElementImpl.call_showPicker(instance);
    }

    pub fn call_setRangeText__1(instance: *runtime.Instance, replacement: runtime.DOMString, start: u32, end: u32, selectionMode: webidl.Opt(SelectionMode)) anyerror!void {
        if (comptime @hasDecl(HTMLInputElementImpl, "call_setRangeText__1")) {
            return try HTMLInputElementImpl.call_setRangeText__1(instance, replacement, start, end, selectionMode);
        } else {
            return error.NotImplemented;
        }
    }

    /// WebIDL overload sets: every overload of each overloaded operation,
    /// in IDL order, for the overload resolution algorithm
    /// (webidl.overload_resolution). The binding is installed for the first
    /// overload and forwards to the one the arguments select.
    pub const overloads = .{
        .{ "setRangeText", &[_]webidl.overload_resolution.Overload{
            .{ .function = "call_setRangeText", .args = &.{.{ .kinds = &.{.string} }} },
            .{ .function = "call_setRangeText__1", .implemented = @hasDecl(HTMLInputElementImpl, "call_setRangeText__1"), .args = &.{ .{ .kinds = &.{.string} }, .{ .kinds = &.{.numeric} }, .{ .kinds = &.{.numeric} }, .{ .kinds = &.{.string}, .optionality = .optional } } },
        } },
    };

    /// Direct members (codegen direct_members.zig): each is a function of its
    /// object alone, which the binding answers a call with.
    pub const direct_checked = HTMLInputElementImpl.direct_checked;
    pub const direct_set_checked = HTMLInputElementImpl.direct_set_checked;
    pub const direct_form = HTMLInputElementImpl.direct_form;
    pub const direct_indeterminate = HTMLInputElementImpl.direct_indeterminate;
    pub const direct_type = HTMLInputElementImpl.direct_type;
    pub const direct_set_type = HTMLInputElementImpl.direct_set_type;
    pub const direct_value = HTMLInputElementImpl.direct_value;
    pub const direct_willValidate = HTMLInputElementImpl.direct_willValidate;
    pub const direct_validationMessage = HTMLInputElementImpl.direct_validationMessage;
    pub const direct_selectionStart = HTMLInputElementImpl.direct_selectionStart;
    pub const direct_selectionEnd = HTMLInputElementImpl.direct_selectionEnd;
    pub const direct_checkValidity = HTMLInputElementImpl.direct_checkValidity;

    /// The reflecting setters as direct members (codegen writer.zig
    /// writeReflectingSetters).
    pub const direct_set_accept = reflection.directSetter(runtime.DOMString, .{ .name = "accept" }, @hasDecl(HTMLInputElementImpl, "set_accept"));
    pub const direct_set_alpha = reflection.directSetter(bool, .{ .name = "alpha" }, @hasDecl(HTMLInputElementImpl, "set_alpha"));
    pub const direct_set_alt = reflection.directSetter(runtime.DOMString, .{ .name = "alt" }, @hasDecl(HTMLInputElementImpl, "set_alt"));
    pub const direct_set_autocomplete = reflection.directSetter(runtime.DOMString, .{ .name = "autocomplete" }, @hasDecl(HTMLInputElementImpl, "set_autocomplete"));
    pub const direct_set_defaultChecked = reflection.directSetter(bool, .{ .name = "checked" }, @hasDecl(HTMLInputElementImpl, "set_defaultChecked"));
    pub const direct_set_dirName = reflection.directSetter(runtime.DOMString, .{ .name = "dirname" }, @hasDecl(HTMLInputElementImpl, "set_dirName"));
    pub const direct_set_disabled = reflection.directSetter(bool, .{ .name = "disabled" }, @hasDecl(HTMLInputElementImpl, "set_disabled"));
    pub const direct_set_formAction = reflection.directSetter(runtime.USVString, .{ .name = "formaction" }, @hasDecl(HTMLInputElementImpl, "set_formAction"));
    pub const direct_set_formNoValidate = reflection.directSetter(bool, .{ .name = "formnovalidate" }, @hasDecl(HTMLInputElementImpl, "set_formNoValidate"));
    pub const direct_set_formTarget = reflection.directSetter(runtime.DOMString, .{ .name = "formtarget" }, @hasDecl(HTMLInputElementImpl, "set_formTarget"));
    pub const direct_set_height = reflection.directSetter(u32, .{ .name = "height" }, @hasDecl(HTMLInputElementImpl, "set_height"));
    pub const direct_set_max = reflection.directSetter(runtime.DOMString, .{ .name = "max" }, @hasDecl(HTMLInputElementImpl, "set_max"));
    pub const direct_set_maxLength = reflection.directSetter(i32, .{ .name = "maxlength", .limit = .non_negative }, @hasDecl(HTMLInputElementImpl, "set_maxLength"));
    pub const direct_set_min = reflection.directSetter(runtime.DOMString, .{ .name = "min" }, @hasDecl(HTMLInputElementImpl, "set_min"));
    pub const direct_set_minLength = reflection.directSetter(i32, .{ .name = "minlength", .limit = .non_negative }, @hasDecl(HTMLInputElementImpl, "set_minLength"));
    pub const direct_set_multiple = reflection.directSetter(bool, .{ .name = "multiple" }, @hasDecl(HTMLInputElementImpl, "set_multiple"));
    pub const direct_set_name = reflection.directSetter(runtime.DOMString, .{ .name = "name" }, @hasDecl(HTMLInputElementImpl, "set_name"));
    pub const direct_set_pattern = reflection.directSetter(runtime.DOMString, .{ .name = "pattern" }, @hasDecl(HTMLInputElementImpl, "set_pattern"));
    pub const direct_set_placeholder = reflection.directSetter(runtime.DOMString, .{ .name = "placeholder" }, @hasDecl(HTMLInputElementImpl, "set_placeholder"));
    pub const direct_set_readOnly = reflection.directSetter(bool, .{ .name = "readonly" }, @hasDecl(HTMLInputElementImpl, "set_readOnly"));
    pub const direct_set_required = reflection.directSetter(bool, .{ .name = "required" }, @hasDecl(HTMLInputElementImpl, "set_required"));
    pub const direct_set_size = reflection.directSetter(u32, .{ .name = "size" }, @hasDecl(HTMLInputElementImpl, "set_size"));
    pub const direct_set_src = reflection.directSetter(runtime.USVString, .{ .name = "src", .url = true }, @hasDecl(HTMLInputElementImpl, "set_src"));
    pub const direct_set_step = reflection.directSetter(runtime.DOMString, .{ .name = "step" }, @hasDecl(HTMLInputElementImpl, "set_step"));
    pub const direct_set_defaultValue = reflection.directSetter(runtime.DOMString, .{ .name = "value" }, @hasDecl(HTMLInputElementImpl, "set_defaultValue"));
    pub const direct_set_width = reflection.directSetter(u32, .{ .name = "width" }, @hasDecl(HTMLInputElementImpl, "set_width"));
    pub const direct_set_align = reflection.directSetter(runtime.DOMString, .{ .name = "align" }, @hasDecl(HTMLInputElementImpl, "set_align"));
    pub const direct_set_useMap = reflection.directSetter(runtime.DOMString, .{ .name = "usemap" }, @hasDecl(HTMLInputElementImpl, "set_useMap"));
    pub const direct_set_hspace = reflection.directSetter(u32, .{ .name = "hspace" }, @hasDecl(HTMLInputElementImpl, "set_hspace"));
    pub const direct_set_vspace = reflection.directSetter(u32, .{ .name = "vspace" }, @hasDecl(HTMLInputElementImpl, "set_vspace"));

    /// WebIDL [LegacyNullToEmptyString]: the values null converts to "" for
    /// (bit i = argument i; an attribute setter's value is bit 0).
    pub const legacy_null_to_empty = .{
        .{ "set_value", 0b1 },
    };

    /// WebIDL interface types: the interface each interface-typed argument
    /// and attribute value converts to - a TypeError unless the value implements
    /// it (function, argument index - an attribute setter's value is 0 -,
    /// interface; a nullable, sequence or record value by its elements').
    pub const interface_arguments = .{
        .{ "set_files", 0, "FileList" },
        .{ "set_popoverTargetElement", 0, "Element" },
    };

    /// HTML [CEReactions]: the functions that run a custom element reactions
    /// bracket - the binding dispatches each in a catch scope, where
    /// engine.withPendingExceptionSetAside sets aside what the member leaves
    /// pending.
    pub const ce_reactions = .{
        "set_accept",
        "set_alpha",
        "set_alt",
        "set_autocomplete",
        "set_defaultChecked",
        "set_colorSpace",
        "set_dirName",
        "set_disabled",
        "set_formAction",
        "set_formEnctype",
        "set_formMethod",
        "set_formNoValidate",
        "set_formTarget",
        "set_height",
        "set_max",
        "set_maxLength",
        "set_min",
        "set_minLength",
        "set_multiple",
        "set_name",
        "set_pattern",
        "set_placeholder",
        "set_readOnly",
        "set_required",
        "set_size",
        "set_src",
        "set_step",
        "set_type",
        "set_defaultValue",
        "set_value",
        "set_width",
        "set_capture",
        "set_align",
        "set_useMap",
        "set_hspace",
        "set_vspace",
        "set_popoverTargetElement",
        "set_popoverTargetAction",
    };

    /// GH #216 (src/webidl/AGENTS.md, "Names are the binding map"): whether
    /// each member function has steps - the impl's function, or steps this file
    /// writes itself. A member is exposed if and only if it does: the Meta
    /// tables keep only these rows (webidl.exposure).
    pub const implemented = .{
        .get_accept = true,
        .set_accept = true,
        .get_alpha = true,
        .set_alpha = true,
        .get_alt = true,
        .set_alt = true,
        .get_autocomplete = @hasDecl(HTMLInputElementImpl, "get_autocomplete"),
        .set_autocomplete = true,
        .get_defaultChecked = true,
        .set_defaultChecked = true,
        .get_checked = true,
        .set_checked = @hasDecl(HTMLInputElementImpl, "set_checked"),
        .get_colorSpace = @hasDecl(HTMLInputElementImpl, "get_colorSpace"),
        .set_colorSpace = @hasDecl(HTMLInputElementImpl, "set_colorSpace"),
        .get_dirName = true,
        .set_dirName = true,
        .get_disabled = true,
        .set_disabled = true,
        .get_form = true,
        .get_files = @hasDecl(HTMLInputElementImpl, "get_files"),
        .set_files = @hasDecl(HTMLInputElementImpl, "set_files"),
        .get_formAction = @hasDecl(HTMLInputElementImpl, "get_formAction"),
        .set_formAction = true,
        .get_formEnctype = @hasDecl(HTMLInputElementImpl, "get_formEnctype"),
        .set_formEnctype = @hasDecl(HTMLInputElementImpl, "set_formEnctype"),
        .get_formMethod = @hasDecl(HTMLInputElementImpl, "get_formMethod"),
        .set_formMethod = @hasDecl(HTMLInputElementImpl, "set_formMethod"),
        .get_formNoValidate = true,
        .set_formNoValidate = true,
        .get_formTarget = true,
        .set_formTarget = true,
        .get_height = @hasDecl(HTMLInputElementImpl, "get_height"),
        .set_height = true,
        .get_indeterminate = true,
        .set_indeterminate = @hasDecl(HTMLInputElementImpl, "set_indeterminate"),
        .get_list = @hasDecl(HTMLInputElementImpl, "get_list"),
        .get_max = true,
        .set_max = true,
        .get_maxLength = true,
        .set_maxLength = true,
        .get_min = true,
        .set_min = true,
        .get_minLength = true,
        .set_minLength = true,
        .get_multiple = true,
        .set_multiple = true,
        .get_name = true,
        .set_name = true,
        .get_pattern = true,
        .set_pattern = true,
        .get_placeholder = true,
        .set_placeholder = true,
        .get_readOnly = true,
        .set_readOnly = true,
        .get_required = true,
        .set_required = true,
        .get_size = true,
        .set_size = true,
        .get_src = true,
        .set_src = true,
        .get_step = true,
        .set_step = true,
        .get_type = true,
        .set_type = @hasDecl(HTMLInputElementImpl, "set_type"),
        .get_defaultValue = true,
        .set_defaultValue = true,
        .get_value = true,
        .set_value = @hasDecl(HTMLInputElementImpl, "set_value"),
        .get_valueAsDate = @hasDecl(HTMLInputElementImpl, "get_valueAsDate"),
        .set_valueAsDate = @hasDecl(HTMLInputElementImpl, "set_valueAsDate"),
        .get_valueAsNumber = @hasDecl(HTMLInputElementImpl, "get_valueAsNumber"),
        .set_valueAsNumber = @hasDecl(HTMLInputElementImpl, "set_valueAsNumber"),
        .get_width = @hasDecl(HTMLInputElementImpl, "get_width"),
        .set_width = true,
        .get_willValidate = true,
        .get_validity = @hasDecl(HTMLInputElementImpl, "get_validity"),
        .get_validationMessage = true,
        .get_labels = @hasDecl(HTMLInputElementImpl, "get_labels"),
        .get_selectionStart = true,
        .set_selectionStart = @hasDecl(HTMLInputElementImpl, "set_selectionStart"),
        .get_selectionEnd = true,
        .set_selectionEnd = @hasDecl(HTMLInputElementImpl, "set_selectionEnd"),
        .get_selectionDirection = @hasDecl(HTMLInputElementImpl, "get_selectionDirection"),
        .set_selectionDirection = @hasDecl(HTMLInputElementImpl, "set_selectionDirection"),
        .get_webkitdirectory = @hasDecl(HTMLInputElementImpl, "get_webkitdirectory"),
        .set_webkitdirectory = @hasDecl(HTMLInputElementImpl, "set_webkitdirectory"),
        .get_webkitEntries = false, // HTMLInputElementImpl.get_webkitEntries is a NotImplemented stub
        .get_capture = @hasDecl(HTMLInputElementImpl, "get_capture"),
        .set_capture = @hasDecl(HTMLInputElementImpl, "set_capture"),
        .get_align = true,
        .set_align = true,
        .get_useMap = true,
        .set_useMap = true,
        .get_hspace = true,
        .set_hspace = true,
        .get_vspace = true,
        .set_vspace = true,
        .get_popoverTargetElement = mixins.PopoverTargetAttributes.implemented.get_popoverTargetElement,
        .set_popoverTargetElement = mixins.PopoverTargetAttributes.implemented.set_popoverTargetElement,
        .get_popoverTargetAction = mixins.PopoverTargetAttributes.implemented.get_popoverTargetAction,
        .set_popoverTargetAction = mixins.PopoverTargetAttributes.implemented.set_popoverTargetAction,
        .call_stepDown = @hasDecl(HTMLInputElementImpl, "call_stepDown"),
        .call_setCustomValidity = @hasDecl(HTMLInputElementImpl, "call_setCustomValidity"),
        .call_reportValidity = @hasDecl(HTMLInputElementImpl, "call_reportValidity"),
        .call_setSelectionRange = @hasDecl(HTMLInputElementImpl, "call_setSelectionRange"),
        .call_checkValidity = @hasDecl(HTMLInputElementImpl, "call_checkValidity"),
        .call_setRangeText = webidl.exposure.overloadSet("HTMLInputElement", "setRangeText", .{ @hasDecl(HTMLInputElementImpl, "call_setRangeText"), @hasDecl(HTMLInputElementImpl, "call_setRangeText__1") }),
        .call_stepUp = @hasDecl(HTMLInputElementImpl, "call_stepUp"),
        .call_select = @hasDecl(HTMLInputElementImpl, "call_select"),
        .call_showPicker = @hasDecl(HTMLInputElementImpl, "call_showPicker"),
        .call_constructor = @hasDecl(HTMLInputElementImpl, "call_constructor"),
    };

    /// [SameObject] attributes whose object has no native half and is kept
    /// by the engine for the node (codegen held_results.zig): the getter, the
    /// object's interface, the word of the node's rare data that keeps it,
    /// where the getter itself keeps the object it makes, and the number of
    /// the object's kind.
    pub const kept_objects = .{
        .{ "get_labels", "NodeList", "own_list_object", "", 11 },
    };
};
