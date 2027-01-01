//! The [SameObject] children a generated cache is the ONE owner of - the
//! impl makes the child on each cache miss and keeps nothing - and those
//! that HOLD THEIR OWNER: a live collection (lane keptchild1, queue 116 /
//! GitHub #77 and #83; rulings keptchild1-1, -5, -6) and an SVG element's
//! reflecting objects (`owner_holders`, GitHub #282). And the [SameObject]
//! values that need no cache at all: a node its object holds (`held_nodes`),
//! and an object that its owner's model names (`of_models`).
//!
//! A generated [SameObject] getter draws the edge that keeps its child FIRST
//! and names it in its cache only once it is drawn
//! (dom.same_object_cache.made). The edge can fail: the child's wrap ran out
//! of memory (ruling traceerr1-4). The child then goes back by what it is to
//! its owner, and IDL cannot say that, so it is declared here:
//!
//! - an entry: the impl made it for this miss (`made_by` says where) - a
//!   failed keep frees it whole, or nothing ever would
//!   (same_object_cache.Made.per_miss);
//! - no entry, the default: the impl keeps it itself (DOMQuad's points,
//!   Document.plugins, which is embeds' object) and is named in `impl_kept`,
//!   or the generation fails - a failed keep leaves it
//!   to the impl, uncached (Made.impl_keeps). Freeing such a child would
//!   free it under its impl, so the default is the safe answer (AGENTS.md,
//!   "a safe-to-dispose gate is an allowlist"; [ruling leak2-5]'s rule).
//!
//! THE RULE FOR A NEW [SameObject] MEMBER (lane keptchild1; [ruling
//! keptchild1-9]): an impl getter behind a generated cache either
//! - makes the child per call and keeps NO copy - then declare it here, with
//!   which impl makes it; or
//! - keeps a copy, and then it must also FREE that copy: its owner's teardown
//!   frees an unwrapped one (runtime.gc.releaseOwned, KeptChild.releaseOwned,
//!   rare_data.keptRelease), or it draws its own edge before it names the
//!   child (engine.traceChildChecked, same_object_cache.keepCollection) and
//!   frees what it made when that fails.
//! A copy only its getter reads is a second cache: drop it and declare the
//! child here. Six such copies (a/area relList, iframe sandbox,
//! Window.cookieStore and screen, ServiceWorkerGlobalScope.cookieStore) kept
//! a child whose first wrap failed until the Browser ended; the audit of
//! every generated cache that found them is lane keptchild1's.
//!
//! A reflected token list with no impl getter of its own (dom.reflection's
//! getTokenList makes one per call) is made per miss by construction:
//! codegen declares it so itself, no entry needed.
//!
//! `holds_owner` marks a child that holds its owner - a live collection
//! rooted at it (dom.node_holds.MemberHold) - which the owner keeps as
//! WebKit keeps one (same_object_cache.keepCollection): weakly, its cache
//! read through the child's generation (`cached_<name>_generation`,
//! same_object_cache.liveChild) when it is in the generated State, as every
//! platform object cached there is; the rare-data ones clear themselves
//! (same_object_cache.collectionFreed).
//!
//! Codegen refuses an entry that names one of its definer's own attributes
//! that is not a regular [SameObject] attribute returning a platform object
//! (`check`): a spec update that retypes a member, or drops its
//! [SameObject], fails the generation loudly. An entry whose definer has no
//! such attribute at all - a member a spec update renames or removes, or a
//! codegen test fixture's small Element or Document - matches no getter, so
//! that getter takes the safe default (impl_keeps) and the regenerated
//! output shows the change.

const std = @import("std");
const types = @import("types.zig");

pub const Entry = struct {
    /// The interface or mixin that declares the attribute: an includer's
    /// generated getter finds it by its mixin.
    definer: []const u8,
    attribute: []const u8,
    /// The child holds its owner: a live collection rooted at it. The
    /// objects of an interface in `owner_holders` need no word here.
    holds_owner: bool = false,
    /// Which impl makes the child on each call: the evidence.
    made_by: []const u8,
};

pub const entries = [_]Entry{
    .{ .definer = "Element", .attribute = "classList", .made_by = "impls/Element.zig get_classList: a new DOMTokenList (interfaces.DOMTokenList.init)" },
    .{ .definer = "Element", .attribute = "part", .made_by = "impls/Element.zig get_part: a new DOMTokenList (interfaces.DOMTokenList.init)" },
    .{ .definer = "ParentNode", .attribute = "children", .holds_owner = true, .made_by = "impls/ParentNode.zig get_children: a new HTMLCollection made live over the node's children (dom.live_collections.elementChildren)" },
    .{ .definer = "HTMLOrSVGOrMathMLElement", .attribute = "dataset", .made_by = "impls/HTMLOrSVGOrMathMLElement.zig get_dataset: a new DOMStringMap (interfaces.DOMStringMap.initWith)" },
    .{ .definer = "ElementCSSInlineStyle", .attribute = "attributeStyleMap", .made_by = "impls/ElementCSSInlineStyle.zig get_attributeStyleMap: a new StylePropertyMap (dom.style.typed_om.inlineMap)" },
    .{ .definer = "ElementCSSInlineStyle", .attribute = "style", .made_by = "impls/ElementCSSInlineStyle.zig get_style: a new CSSStyleProperties for an SVG or MathML element (an HTML element's is impl-kept: writer.zig impl_kept_same_object, no generated cache)" },
    .{ .definer = "SVGElement", .attribute = "className", .made_by = "impls/SVGElement.zig get_className: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith)" },
    .{ .definer = "Node", .attribute = "childNodes", .holds_owner = true, .made_by = "impls/Node.zig get_childNodes: a new NodeList made live over the node's children (dom.node_lists.childNodes)" },
    .{ .definer = "Document", .attribute = "implementation", .made_by = "impls/Document.zig get_implementation: a new DOMImplementation (interfaces.DOMImplementation.initWith; the impl keeps no copy since lane keptchild1)" },
    .{ .definer = "Document", .attribute = "fragmentDirective", .made_by = "impls/Document.zig get_fragmentDirective: a new FragmentDirective (interfaces.FragmentDirective.init)" },
    .{ .definer = "Document", .attribute = "applets", .made_by = "impls/Document.zig get_applets: a new, empty HTMLCollection (no root: it holds nothing)" },
    .{ .definer = "Document", .attribute = "anchors", .holds_owner = true, .made_by = "impls/Document.zig get_anchors: documentCollection, a new HTMLCollection live over the document" },
    .{ .definer = "Document", .attribute = "embeds", .holds_owner = true, .made_by = "impls/Document.zig get_embeds: documentCollection, a new HTMLCollection live over the document (plugins returns this object: no entry, impl_keeps)" },
    .{ .definer = "Document", .attribute = "forms", .holds_owner = true, .made_by = "impls/Document.zig get_forms: documentCollection, a new HTMLCollection live over the document" },
    .{ .definer = "Document", .attribute = "images", .holds_owner = true, .made_by = "impls/Document.zig get_images: documentCollection, a new HTMLCollection live over the document" },
    .{ .definer = "Document", .attribute = "links", .holds_owner = true, .made_by = "impls/Document.zig get_links: documentCollection, a new HTMLCollection live over the document" },
    .{ .definer = "Document", .attribute = "scripts", .holds_owner = true, .made_by = "impls/Document.zig get_scripts: documentCollection, a new HTMLCollection live over the document" },
    .{ .definer = "Document", .attribute = "all", .holds_owner = true, .made_by = "impls/Document.zig get_all: a new HTMLAllCollection that holds the document (interfaces.HTMLAllCollection.initWith)" },
    .{ .definer = "HTMLMapElement", .attribute = "areas", .holds_owner = true, .made_by = "impls/HTMLMapElement.zig get_areas: dom.live_collections.newCollection, a new HTMLCollection live over the map" },
    .{ .definer = "HTMLDataListElement", .attribute = "options", .holds_owner = true, .made_by = "impls/HTMLDataListElement.zig get_options: dom.live_collections.newCollection, a new HTMLCollection live over the datalist" },
    // Second caches dropped (lane keptchild1): each impl kept a copy only its
    // getter read, and freed it never.
    .{ .definer = "HTMLAnchorElement", .attribute = "relList", .made_by = "impls/HTMLAnchorElement.zig get_relList: a new DOMTokenList associated with rel (dom.token_lists.associate)" },
    .{ .definer = "HTMLAreaElement", .attribute = "relList", .made_by = "impls/HTMLAreaElement.zig get_relList: a new DOMTokenList associated with rel" },
    .{ .definer = "HTMLIFrameElement", .attribute = "sandbox", .made_by = "impls/HTMLIFrameElement.zig get_sandbox: a new DOMTokenList associated with sandbox" },
    .{ .definer = "Window", .attribute = "cookieStore", .made_by = "impls/Window.zig get_cookieStore: a new CookieStore (its destructor unlistens its own jar listener)" },
    .{ .definer = "Window", .attribute = "screen", .made_by = "impls/Window.zig get_screen: a new Screen (no state of its own)" },
    .{ .definer = "ServiceWorkerGlobalScope", .attribute = "cookieStore", .made_by = "impls/ServiceWorkerGlobalScope.zig get_cookieStore: a new CookieStore" },
    // Made per call, never declared before (lane keptchild1's audit): a failed
    // keep left each to nobody. Each destructor frees only its own state.
    .{ .definer = "BaseAudioContext", .attribute = "audioWorklet", .made_by = "impls/BaseAudioContext.zig get_audioWorklet: a new AudioWorklet; Worklet's deinit destroys its own record" },
    // Nobody had said so (GitHub #2514): a failed keep left each to nobody.
    .{ .definer = "CSSFunctionDeclarations", .attribute = "style", .made_by = "impls/CSSFunctionDeclarations.zig get_style: a new CSSFunctionDescriptors (keepFrom wraps it)" },
    .{ .definer = "Window", .attribute = "visualViewport", .made_by = "impls/Window.zig get_visualViewport: a new VisualViewport" },
    .{ .definer = "Navigator", .attribute = "clipboard", .made_by = "impls/Navigator.zig get_clipboard: a new Clipboard" },
    .{ .definer = "CSSFontFaceRule", .attribute = "style", .made_by = "impls/CSSFontFaceRule.zig get_style: a new descriptors declaration; CSSStyleDeclaration's deinit unrefs only the rule it ref'd" },
    .{ .definer = "CSSKeyframeRule", .attribute = "style", .made_by = "impls/CSSKeyframeRule.zig get_style: a new declaration (dom.style.objects.keepFrom wraps it)" },
    .{ .definer = "CSSMarginRule", .attribute = "style", .made_by = "impls/CSSMarginRule.zig get_style: a new declaration (keepFrom wraps it)" },
    .{ .definer = "CSSNestedDeclarations", .attribute = "style", .made_by = "impls/CSSNestedDeclarations.zig get_style: a new CSSStyleProperties" },
    .{ .definer = "CSSPageRule", .attribute = "style", .made_by = "impls/CSSPageRule.zig get_style: a new declaration (keepFrom wraps it)" },
    .{ .definer = "CSSPositionTryRule", .attribute = "style", .made_by = "impls/CSSPositionTryRule.zig get_style: a new declaration (keepFrom wraps it)" },
    .{ .definer = "CSSStyleRule", .attribute = "styleMap", .made_by = "dom/style/typed_om.zig ruleMap: a new StylePropertyMap; its deinit drops its own edge and ref" },
    .{ .definer = "CSSImportRule", .attribute = "media", .made_by = "impls/CSSImportRule.zig get_media: a new MediaList; MediaList's deinit unrefs only its own hold" },
    .{ .definer = "CSSMediaRule", .attribute = "media", .made_by = "impls/CSSMediaRule.zig get_media: a new MediaList" },
    .{ .definer = "StyleSheet", .attribute = "media", .made_by = "impls/StyleSheet.zig get_media: a new MediaList (an import's returns the rule cache's object, already wrapped: releaseFreshResult leaves it)" },
    .{ .definer = "CSSGroupingRule", .attribute = "cssRules", .made_by = "dom/style/objects.zig ruleListObject: a new CSSRuleList; its deinit unrefs only its own ref" },
    .{ .definer = "MutationRecord", .attribute = "addedNodes", .made_by = "impls/MutationRecord.zig makeList: a new static NodeList with its own counted holds" },
    .{ .definer = "MutationRecord", .attribute = "removedNodes", .made_by = "impls/MutationRecord.zig makeList: a new static NodeList with its own counted holds" },
    .{ .definer = "Gamepad", .attribute = "vibrationActuator", .made_by = "impls/Gamepad.zig get_vibrationActuator: a new GamepadHapticActuator; its deinit frees its own slots" },
    .{ .definer = "Navigator", .attribute = "credentials", .made_by = "impls/Navigator.zig get_credentials: a new CredentialsContainer (no state)" },
    .{ .definer = "Navigator", .attribute = "geolocation", .made_by = "impls/Navigator.zig get_geolocation: a new Geolocation; its deinit removes only entries keyed by itself" },
    .{ .definer = "Navigator", .attribute = "keyboard", .made_by = "impls/Navigator.zig get_keyboard: a new Keyboard; its deinit frees its own lock state" },
    .{ .definer = "Navigator", .attribute = "permissions", .made_by = "impls/Navigator.zig get_permissions: a new Permissions (no state)" },
    .{ .definer = "Navigator", .attribute = "serviceWorker", .made_by = "impls/Navigator.zig get_serviceWorker: a new ServiceWorkerContainer (a generation-checked registry entry only)" },
    .{ .definer = "Navigator", .attribute = "userActivation", .made_by = "impls/Navigator.zig get_userActivation: a new UserActivation (no-op deinit)" },
    .{ .definer = "NavigatorPlugins", .attribute = "mimeTypes", .made_by = "impls/NavigatorPlugins.zig get_mimeTypes: a new MimeTypeArray; its deinit forgets only its own item edges" },
    .{ .definer = "NavigatorPlugins", .attribute = "plugins", .made_by = "impls/NavigatorPlugins.zig get_plugins: a new PluginArray; its deinit forgets only its own plugin edges" },
    .{ .definer = "NavigatorStorage", .attribute = "storage", .made_by = "impls/NavigatorStorage.zig get_storage: a new StorageManager; its deinit frees its own origin copy" },
    .{ .definer = "WorkerNavigator", .attribute = "permissions", .made_by = "impls/WorkerNavigator.zig get_permissions: a new Permissions (no state)" },
    .{ .definer = "WorkerNavigator", .attribute = "serviceWorker", .made_by = "impls/WorkerNavigator.zig get_serviceWorker: a new ServiceWorkerContainer (a generation-checked registry entry only)" },
    .{ .definer = "Performance", .attribute = "navigation", .made_by = "impls/Performance.zig get_navigation: a new PerformanceNavigation (no-op deinit)" },
    .{ .definer = "Performance", .attribute = "timing", .made_by = "impls/Performance.zig get_timing: a new PerformanceTiming (no-op deinit)" },
    .{ .definer = "PublicKeyCredential", .attribute = "response", .made_by = "impls/PublicKeyCredential.zig get_response: a new authenticator response; every slice duplicated and freed by its own deinit" },
    .{ .definer = "Request", .attribute = "headers", .made_by = "impls/Request.zig get_headers: a new Headers over the request's list by reference; Headers' deinit never frees the list, releases its own edge to the Request, and clears the request's cache only when it names itself" },
    .{ .definer = "Response", .attribute = "headers", .made_by = "impls/Response.zig get_headers: a new Headers over the response's list by reference (as Request.headers)" },
    .{ .definer = "SVGAElement", .attribute = "target", .made_by = "impls/SVGAElement.zig get_target: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith; lane smil2, ruling smil2-7)" },
    .{ .definer = "SVGURIReference", .attribute = "href", .made_by = "impls/SVGURIReference.zig get_href: a new SVGAnimatedString; its deinit releases its own element hold and strings" },
    .{ .definer = "Screen", .attribute = "orientation", .made_by = "impls/Screen.zig get_orientation: a new ScreenOrientation (a generation-checked, pruned registry entry; no-op deinit)" },
    .{ .definer = "ServiceWorkerGlobalScope", .attribute = "clients", .made_by = "impls/ServiceWorkerGlobalScope.zig get_clients: a new Clients (no state)" },
    .{ .definer = "ServiceWorkerRegistration", .attribute = "cookies", .made_by = "impls/ServiceWorkerRegistration.zig get_cookies: a new CookieStoreManager; its deinit frees its own scope copy" },
    .{ .definer = "ServiceWorkerRegistration", .attribute = "navigationPreload", .made_by = "impls/ServiceWorkerRegistration.zig get_navigationPreload: a new NavigationPreloadManager; its deinit frees its own block" },
    .{ .definer = "ViewTransition", .attribute = "types", .made_by = "impls/ViewTransition.zig get_types: a new ViewTransitionTypeSet; its deinit frees its own set" },
    .{ .definer = "Window", .attribute = "external", .made_by = "impls/Window.zig get_external: a new External (no-op deinit)" },
    // SVGAnimatedEnumeration (lane svgenum1; rulings svgenum1-1, -2: the
    // Filter Effects and CSS Masking ones are [SameObject] through
    // specs/supplementary/svg-animated-enumeration-same-object.idl).
    .{ .definer = "SVGTextPathElement", .attribute = "method", .made_by = "impls/SVGTextPathElement.zig get_method: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextPathElement", .attribute = "spacing", .made_by = "impls/SVGTextPathElement.zig get_spacing: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextPathElement", .attribute = "side", .made_by = "impls/SVGTextPathElement.zig get_side: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextContentElement", .attribute = "lengthAdjust", .made_by = "impls/SVGTextContentElement.zig get_lengthAdjust: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMarkerElement", .attribute = "markerUnits", .made_by = "impls/SVGMarkerElement.zig get_markerUnits: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMarkerElement", .attribute = "orientType", .made_by = "impls/SVGMarkerElement.zig get_orientType: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGGradientElement", .attribute = "gradientUnits", .made_by = "impls/SVGGradientElement.zig get_gradientUnits: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGGradientElement", .attribute = "spreadMethod", .made_by = "impls/SVGGradientElement.zig get_spreadMethod: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGPatternElement", .attribute = "patternUnits", .made_by = "impls/SVGPatternElement.zig get_patternUnits: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGPatternElement", .attribute = "patternContentUnits", .made_by = "impls/SVGPatternElement.zig get_patternContentUnits: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterElement", .attribute = "filterUnits", .made_by = "impls/SVGFilterElement.zig get_filterUnits: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterElement", .attribute = "primitiveUnits", .made_by = "impls/SVGFilterElement.zig get_primitiveUnits: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEBlendElement", .attribute = "mode", .made_by = "impls/SVGFEBlendElement.zig get_mode: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEColorMatrixElement", .attribute = "type", .made_by = "impls/SVGFEColorMatrixElement.zig get_type: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGComponentTransferFunctionElement", .attribute = "type", .made_by = "impls/SVGComponentTransferFunctionElement.zig get_type: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFECompositeElement", .attribute = "operator", .made_by = "impls/SVGFECompositeElement.zig get_operator: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "edgeMode", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_edgeMode: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDisplacementMapElement", .attribute = "xChannelSelector", .made_by = "impls/SVGFEDisplacementMapElement.zig get_xChannelSelector: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDisplacementMapElement", .attribute = "yChannelSelector", .made_by = "impls/SVGFEDisplacementMapElement.zig get_yChannelSelector: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEGaussianBlurElement", .attribute = "edgeMode", .made_by = "impls/SVGFEGaussianBlurElement.zig get_edgeMode: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEMorphologyElement", .attribute = "operator", .made_by = "impls/SVGFEMorphologyElement.zig get_operator: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFETurbulenceElement", .attribute = "stitchTiles", .made_by = "impls/SVGFETurbulenceElement.zig get_stitchTiles: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFETurbulenceElement", .attribute = "type", .made_by = "impls/SVGFETurbulenceElement.zig get_type: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGClipPathElement", .attribute = "clipPathUnits", .made_by = "impls/SVGClipPathElement.zig get_clipPathUnits: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMaskElement", .attribute = "maskUnits", .made_by = "impls/SVGMaskElement.zig get_maskUnits: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMaskElement", .attribute = "maskContentUnits", .made_by = "impls/SVGMaskElement.zig get_maskContentUnits: a new SVGAnimatedEnumeration (interfaces.SVGAnimatedEnumeration.initWith); its deinit releases its own element hold" },
    // The scalar typed reflections (lane svgtyped1, batch A; ruling svgtyped1-1):
    // each impl makes its reflecting object per call through
    // interfaces.<type>.initWith and keeps no copy; each deinit releases
    // only its own element hold.
    .{ .definer = "SVGGeometryElement", .attribute = "pathLength", .made_by = "impls/SVGGeometryElement.zig get_pathLength: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGStopElement", .attribute = "offset", .made_by = "impls/SVGStopElement.zig get_offset: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMarkerElement", .attribute = "orientAngle", .made_by = "impls/SVGMarkerElement.zig get_orientAngle: a new SVGAnimatedAngle (interfaces.SVGAnimatedAngle.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFitToViewBox", .attribute = "viewBox", .made_by = "impls/SVGFitToViewBox.zig get_viewBox: a new SVGAnimatedRect (interfaces.SVGAnimatedRect.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFitToViewBox", .attribute = "preserveAspectRatio", .made_by = "impls/SVGFitToViewBox.zig get_preserveAspectRatio: a new SVGAnimatedPreserveAspectRatio (interfaces.SVGAnimatedPreserveAspectRatio.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGImageElement", .attribute = "preserveAspectRatio", .made_by = "impls/SVGImageElement.zig get_preserveAspectRatio: a new SVGAnimatedPreserveAspectRatio (interfaces.SVGAnimatedPreserveAspectRatio.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGComponentTransferFunctionElement", .attribute = "slope", .made_by = "impls/SVGComponentTransferFunctionElement.zig get_slope: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGComponentTransferFunctionElement", .attribute = "intercept", .made_by = "impls/SVGComponentTransferFunctionElement.zig get_intercept: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGComponentTransferFunctionElement", .attribute = "amplitude", .made_by = "impls/SVGComponentTransferFunctionElement.zig get_amplitude: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGComponentTransferFunctionElement", .attribute = "exponent", .made_by = "impls/SVGComponentTransferFunctionElement.zig get_exponent: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGComponentTransferFunctionElement", .attribute = "offset", .made_by = "impls/SVGComponentTransferFunctionElement.zig get_offset: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEBlendElement", .attribute = "in1", .made_by = "impls/SVGFEBlendElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEBlendElement", .attribute = "in2", .made_by = "impls/SVGFEBlendElement.zig get_in2: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEColorMatrixElement", .attribute = "in1", .made_by = "impls/SVGFEColorMatrixElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEComponentTransferElement", .attribute = "in1", .made_by = "impls/SVGFEComponentTransferElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFECompositeElement", .attribute = "in1", .made_by = "impls/SVGFECompositeElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFECompositeElement", .attribute = "in2", .made_by = "impls/SVGFECompositeElement.zig get_in2: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFECompositeElement", .attribute = "k1", .made_by = "impls/SVGFECompositeElement.zig get_k1: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFECompositeElement", .attribute = "k2", .made_by = "impls/SVGFECompositeElement.zig get_k2: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFECompositeElement", .attribute = "k3", .made_by = "impls/SVGFECompositeElement.zig get_k3: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFECompositeElement", .attribute = "k4", .made_by = "impls/SVGFECompositeElement.zig get_k4: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "in1", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "orderX", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_orderX: a new SVGAnimatedInteger (interfaces.SVGAnimatedInteger.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "orderY", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_orderY: a new SVGAnimatedInteger (interfaces.SVGAnimatedInteger.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "divisor", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_divisor: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "bias", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_bias: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "targetX", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_targetX: a new SVGAnimatedInteger (interfaces.SVGAnimatedInteger.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "targetY", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_targetY: a new SVGAnimatedInteger (interfaces.SVGAnimatedInteger.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "kernelUnitLengthX", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_kernelUnitLengthX: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "kernelUnitLengthY", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_kernelUnitLengthY: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "preserveAlpha", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_preserveAlpha: a new SVGAnimatedBoolean (interfaces.SVGAnimatedBoolean.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDiffuseLightingElement", .attribute = "in1", .made_by = "impls/SVGFEDiffuseLightingElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDiffuseLightingElement", .attribute = "surfaceScale", .made_by = "impls/SVGFEDiffuseLightingElement.zig get_surfaceScale: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDiffuseLightingElement", .attribute = "diffuseConstant", .made_by = "impls/SVGFEDiffuseLightingElement.zig get_diffuseConstant: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDiffuseLightingElement", .attribute = "kernelUnitLengthX", .made_by = "impls/SVGFEDiffuseLightingElement.zig get_kernelUnitLengthX: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDiffuseLightingElement", .attribute = "kernelUnitLengthY", .made_by = "impls/SVGFEDiffuseLightingElement.zig get_kernelUnitLengthY: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDistantLightElement", .attribute = "azimuth", .made_by = "impls/SVGFEDistantLightElement.zig get_azimuth: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDistantLightElement", .attribute = "elevation", .made_by = "impls/SVGFEDistantLightElement.zig get_elevation: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEPointLightElement", .attribute = "x", .made_by = "impls/SVGFEPointLightElement.zig get_x: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEPointLightElement", .attribute = "y", .made_by = "impls/SVGFEPointLightElement.zig get_y: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEPointLightElement", .attribute = "z", .made_by = "impls/SVGFEPointLightElement.zig get_z: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpotLightElement", .attribute = "x", .made_by = "impls/SVGFESpotLightElement.zig get_x: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpotLightElement", .attribute = "y", .made_by = "impls/SVGFESpotLightElement.zig get_y: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpotLightElement", .attribute = "z", .made_by = "impls/SVGFESpotLightElement.zig get_z: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpotLightElement", .attribute = "pointsAtX", .made_by = "impls/SVGFESpotLightElement.zig get_pointsAtX: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpotLightElement", .attribute = "pointsAtY", .made_by = "impls/SVGFESpotLightElement.zig get_pointsAtY: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpotLightElement", .attribute = "pointsAtZ", .made_by = "impls/SVGFESpotLightElement.zig get_pointsAtZ: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpotLightElement", .attribute = "specularExponent", .made_by = "impls/SVGFESpotLightElement.zig get_specularExponent: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpotLightElement", .attribute = "limitingConeAngle", .made_by = "impls/SVGFESpotLightElement.zig get_limitingConeAngle: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDisplacementMapElement", .attribute = "in1", .made_by = "impls/SVGFEDisplacementMapElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDisplacementMapElement", .attribute = "in2", .made_by = "impls/SVGFEDisplacementMapElement.zig get_in2: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDisplacementMapElement", .attribute = "scale", .made_by = "impls/SVGFEDisplacementMapElement.zig get_scale: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDropShadowElement", .attribute = "in1", .made_by = "impls/SVGFEDropShadowElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDropShadowElement", .attribute = "dx", .made_by = "impls/SVGFEDropShadowElement.zig get_dx: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDropShadowElement", .attribute = "dy", .made_by = "impls/SVGFEDropShadowElement.zig get_dy: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDropShadowElement", .attribute = "stdDeviationX", .made_by = "impls/SVGFEDropShadowElement.zig get_stdDeviationX: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEDropShadowElement", .attribute = "stdDeviationY", .made_by = "impls/SVGFEDropShadowElement.zig get_stdDeviationY: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEGaussianBlurElement", .attribute = "in1", .made_by = "impls/SVGFEGaussianBlurElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEGaussianBlurElement", .attribute = "stdDeviationX", .made_by = "impls/SVGFEGaussianBlurElement.zig get_stdDeviationX: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEGaussianBlurElement", .attribute = "stdDeviationY", .made_by = "impls/SVGFEGaussianBlurElement.zig get_stdDeviationY: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEImageElement", .attribute = "preserveAspectRatio", .made_by = "impls/SVGFEImageElement.zig get_preserveAspectRatio: a new SVGAnimatedPreserveAspectRatio (interfaces.SVGAnimatedPreserveAspectRatio.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEMergeNodeElement", .attribute = "in1", .made_by = "impls/SVGFEMergeNodeElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEMorphologyElement", .attribute = "in1", .made_by = "impls/SVGFEMorphologyElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEMorphologyElement", .attribute = "radiusX", .made_by = "impls/SVGFEMorphologyElement.zig get_radiusX: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEMorphologyElement", .attribute = "radiusY", .made_by = "impls/SVGFEMorphologyElement.zig get_radiusY: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEOffsetElement", .attribute = "in1", .made_by = "impls/SVGFEOffsetElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEOffsetElement", .attribute = "dx", .made_by = "impls/SVGFEOffsetElement.zig get_dx: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEOffsetElement", .attribute = "dy", .made_by = "impls/SVGFEOffsetElement.zig get_dy: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpecularLightingElement", .attribute = "in1", .made_by = "impls/SVGFESpecularLightingElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpecularLightingElement", .attribute = "surfaceScale", .made_by = "impls/SVGFESpecularLightingElement.zig get_surfaceScale: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpecularLightingElement", .attribute = "specularConstant", .made_by = "impls/SVGFESpecularLightingElement.zig get_specularConstant: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpecularLightingElement", .attribute = "specularExponent", .made_by = "impls/SVGFESpecularLightingElement.zig get_specularExponent: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpecularLightingElement", .attribute = "kernelUnitLengthX", .made_by = "impls/SVGFESpecularLightingElement.zig get_kernelUnitLengthX: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFESpecularLightingElement", .attribute = "kernelUnitLengthY", .made_by = "impls/SVGFESpecularLightingElement.zig get_kernelUnitLengthY: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFETileElement", .attribute = "in1", .made_by = "impls/SVGFETileElement.zig get_in1: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFETurbulenceElement", .attribute = "baseFrequencyX", .made_by = "impls/SVGFETurbulenceElement.zig get_baseFrequencyX: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFETurbulenceElement", .attribute = "baseFrequencyY", .made_by = "impls/SVGFETurbulenceElement.zig get_baseFrequencyY: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFETurbulenceElement", .attribute = "numOctaves", .made_by = "impls/SVGFETurbulenceElement.zig get_numOctaves: a new SVGAnimatedInteger (interfaces.SVGAnimatedInteger.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFETurbulenceElement", .attribute = "seed", .made_by = "impls/SVGFETurbulenceElement.zig get_seed: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterPrimitiveStandardAttributes", .attribute = "result", .made_by = "impls/SVGFilterPrimitiveStandardAttributes.zig get_result: a new SVGAnimatedString (interfaces.SVGAnimatedString.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGPathElement", .attribute = "pathLength", .made_by = "impls/SVGPathElement.zig get_pathLength: a new SVGAnimatedNumber (interfaces.SVGAnimatedNumber.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedAngle", .attribute = "baseVal", .made_by = "impls/SVGAnimatedAngle.zig get_baseVal: a new SVGAngle reflecting the element (interfaces.SVGAngle.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedAngle", .attribute = "animVal", .made_by = "impls/SVGAnimatedAngle.zig get_animVal: a new SVGAngle reflecting the element (interfaces.SVGAngle.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedRect", .attribute = "baseVal", .made_by = "impls/SVGAnimatedRect.zig get_baseVal: a new SVGRect reflecting the element (interfaces.SVGRect.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedRect", .attribute = "animVal", .made_by = "impls/SVGAnimatedRect.zig get_animVal: a new SVGRect reflecting the element (interfaces.SVGRect.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedPreserveAspectRatio", .attribute = "baseVal", .made_by = "impls/SVGAnimatedPreserveAspectRatio.zig get_baseVal: a new SVGPreserveAspectRatio reflecting the element (interfaces.SVGPreserveAspectRatio.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedPreserveAspectRatio", .attribute = "animVal", .made_by = "impls/SVGAnimatedPreserveAspectRatio.zig get_animVal: a new SVGPreserveAspectRatio reflecting the element (interfaces.SVGPreserveAspectRatio.initWith); its deinit releases its own element hold" },
    // The lengths and the number and length lists (lane svgtyped1, batch B):
    // each impl makes its reflecting object per call and keeps no copy.
    .{ .definer = "SVGSVGElement", .attribute = "x", .made_by = "impls/SVGSVGElement.zig get_x: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGSVGElement", .attribute = "y", .made_by = "impls/SVGSVGElement.zig get_y: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGSVGElement", .attribute = "width", .made_by = "impls/SVGSVGElement.zig get_width: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGSVGElement", .attribute = "height", .made_by = "impls/SVGSVGElement.zig get_height: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGUseElement", .attribute = "x", .made_by = "impls/SVGUseElement.zig get_x: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGUseElement", .attribute = "y", .made_by = "impls/SVGUseElement.zig get_y: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGUseElement", .attribute = "width", .made_by = "impls/SVGUseElement.zig get_width: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGUseElement", .attribute = "height", .made_by = "impls/SVGUseElement.zig get_height: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGImageElement", .attribute = "x", .made_by = "impls/SVGImageElement.zig get_x: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGImageElement", .attribute = "y", .made_by = "impls/SVGImageElement.zig get_y: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGImageElement", .attribute = "width", .made_by = "impls/SVGImageElement.zig get_width: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGImageElement", .attribute = "height", .made_by = "impls/SVGImageElement.zig get_height: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGForeignObjectElement", .attribute = "x", .made_by = "impls/SVGForeignObjectElement.zig get_x: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGForeignObjectElement", .attribute = "y", .made_by = "impls/SVGForeignObjectElement.zig get_y: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGForeignObjectElement", .attribute = "width", .made_by = "impls/SVGForeignObjectElement.zig get_width: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGForeignObjectElement", .attribute = "height", .made_by = "impls/SVGForeignObjectElement.zig get_height: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGPatternElement", .attribute = "x", .made_by = "impls/SVGPatternElement.zig get_x: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGPatternElement", .attribute = "y", .made_by = "impls/SVGPatternElement.zig get_y: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGPatternElement", .attribute = "width", .made_by = "impls/SVGPatternElement.zig get_width: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGPatternElement", .attribute = "height", .made_by = "impls/SVGPatternElement.zig get_height: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRectElement", .attribute = "x", .made_by = "impls/SVGRectElement.zig get_x: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRectElement", .attribute = "y", .made_by = "impls/SVGRectElement.zig get_y: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRectElement", .attribute = "width", .made_by = "impls/SVGRectElement.zig get_width: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRectElement", .attribute = "height", .made_by = "impls/SVGRectElement.zig get_height: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRectElement", .attribute = "rx", .made_by = "impls/SVGRectElement.zig get_rx: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRectElement", .attribute = "ry", .made_by = "impls/SVGRectElement.zig get_ry: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGCircleElement", .attribute = "cx", .made_by = "impls/SVGCircleElement.zig get_cx: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGCircleElement", .attribute = "cy", .made_by = "impls/SVGCircleElement.zig get_cy: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGCircleElement", .attribute = "r", .made_by = "impls/SVGCircleElement.zig get_r: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGEllipseElement", .attribute = "cx", .made_by = "impls/SVGEllipseElement.zig get_cx: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGEllipseElement", .attribute = "cy", .made_by = "impls/SVGEllipseElement.zig get_cy: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGEllipseElement", .attribute = "rx", .made_by = "impls/SVGEllipseElement.zig get_rx: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGEllipseElement", .attribute = "ry", .made_by = "impls/SVGEllipseElement.zig get_ry: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGLineElement", .attribute = "x1", .made_by = "impls/SVGLineElement.zig get_x1: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGLineElement", .attribute = "y1", .made_by = "impls/SVGLineElement.zig get_y1: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGLineElement", .attribute = "x2", .made_by = "impls/SVGLineElement.zig get_x2: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGLineElement", .attribute = "y2", .made_by = "impls/SVGLineElement.zig get_y2: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGLinearGradientElement", .attribute = "x1", .made_by = "impls/SVGLinearGradientElement.zig get_x1: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGLinearGradientElement", .attribute = "y1", .made_by = "impls/SVGLinearGradientElement.zig get_y1: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGLinearGradientElement", .attribute = "x2", .made_by = "impls/SVGLinearGradientElement.zig get_x2: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGLinearGradientElement", .attribute = "y2", .made_by = "impls/SVGLinearGradientElement.zig get_y2: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRadialGradientElement", .attribute = "cx", .made_by = "impls/SVGRadialGradientElement.zig get_cx: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRadialGradientElement", .attribute = "cy", .made_by = "impls/SVGRadialGradientElement.zig get_cy: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRadialGradientElement", .attribute = "r", .made_by = "impls/SVGRadialGradientElement.zig get_r: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRadialGradientElement", .attribute = "fx", .made_by = "impls/SVGRadialGradientElement.zig get_fx: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRadialGradientElement", .attribute = "fy", .made_by = "impls/SVGRadialGradientElement.zig get_fy: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGRadialGradientElement", .attribute = "fr", .made_by = "impls/SVGRadialGradientElement.zig get_fr: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMarkerElement", .attribute = "refX", .made_by = "impls/SVGMarkerElement.zig get_refX: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMarkerElement", .attribute = "refY", .made_by = "impls/SVGMarkerElement.zig get_refY: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMarkerElement", .attribute = "markerWidth", .made_by = "impls/SVGMarkerElement.zig get_markerWidth: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMarkerElement", .attribute = "markerHeight", .made_by = "impls/SVGMarkerElement.zig get_markerHeight: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextContentElement", .attribute = "textLength", .made_by = "impls/SVGTextContentElement.zig get_textLength: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextPathElement", .attribute = "startOffset", .made_by = "impls/SVGTextPathElement.zig get_startOffset: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterElement", .attribute = "x", .made_by = "impls/SVGFilterElement.zig get_x: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterElement", .attribute = "y", .made_by = "impls/SVGFilterElement.zig get_y: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterElement", .attribute = "width", .made_by = "impls/SVGFilterElement.zig get_width: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterElement", .attribute = "height", .made_by = "impls/SVGFilterElement.zig get_height: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterPrimitiveStandardAttributes", .attribute = "x", .made_by = "impls/SVGFilterPrimitiveStandardAttributes.zig get_x: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterPrimitiveStandardAttributes", .attribute = "y", .made_by = "impls/SVGFilterPrimitiveStandardAttributes.zig get_y: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterPrimitiveStandardAttributes", .attribute = "width", .made_by = "impls/SVGFilterPrimitiveStandardAttributes.zig get_width: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFilterPrimitiveStandardAttributes", .attribute = "height", .made_by = "impls/SVGFilterPrimitiveStandardAttributes.zig get_height: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMaskElement", .attribute = "x", .made_by = "impls/SVGMaskElement.zig get_x: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMaskElement", .attribute = "y", .made_by = "impls/SVGMaskElement.zig get_y: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMaskElement", .attribute = "width", .made_by = "impls/SVGMaskElement.zig get_width: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGMaskElement", .attribute = "height", .made_by = "impls/SVGMaskElement.zig get_height: a new SVGAnimatedLength (interfaces.SVGAnimatedLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEColorMatrixElement", .attribute = "values", .made_by = "impls/SVGFEColorMatrixElement.zig get_values: a new SVGAnimatedNumberList (interfaces.SVGAnimatedNumberList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGComponentTransferFunctionElement", .attribute = "tableValues", .made_by = "impls/SVGComponentTransferFunctionElement.zig get_tableValues: a new SVGAnimatedNumberList (interfaces.SVGAnimatedNumberList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGFEConvolveMatrixElement", .attribute = "kernelMatrix", .made_by = "impls/SVGFEConvolveMatrixElement.zig get_kernelMatrix: a new SVGAnimatedNumberList (interfaces.SVGAnimatedNumberList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextPositioningElement", .attribute = "x", .made_by = "impls/SVGTextPositioningElement.zig get_x: a new SVGAnimatedLengthList (interfaces.SVGAnimatedLengthList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextPositioningElement", .attribute = "y", .made_by = "impls/SVGTextPositioningElement.zig get_y: a new SVGAnimatedLengthList (interfaces.SVGAnimatedLengthList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextPositioningElement", .attribute = "dx", .made_by = "impls/SVGTextPositioningElement.zig get_dx: a new SVGAnimatedLengthList (interfaces.SVGAnimatedLengthList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextPositioningElement", .attribute = "dy", .made_by = "impls/SVGTextPositioningElement.zig get_dy: a new SVGAnimatedLengthList (interfaces.SVGAnimatedLengthList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGTextPositioningElement", .attribute = "rotate", .made_by = "impls/SVGTextPositioningElement.zig get_rotate: a new SVGAnimatedNumberList (interfaces.SVGAnimatedNumberList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedLength", .attribute = "baseVal", .made_by = "impls/SVGAnimatedLength.zig get_baseVal: a new SVGLength reflecting the element (interfaces.SVGLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedLength", .attribute = "animVal", .made_by = "impls/SVGAnimatedLength.zig get_animVal: a new SVGLength reflecting the element (interfaces.SVGLength.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedLengthList", .attribute = "baseVal", .made_by = "impls/SVGAnimatedLengthList.zig get_baseVal: a new SVGLengthList reflecting the element (interfaces.SVGLengthList.initWith); its deinit releases its own element hold and detaches its live items" },
    .{ .definer = "SVGAnimatedLengthList", .attribute = "animVal", .made_by = "impls/SVGAnimatedLengthList.zig get_animVal: a new SVGLengthList reflecting the element (interfaces.SVGLengthList.initWith); its deinit releases its own element hold and detaches its live items" },
    .{ .definer = "SVGAnimatedNumberList", .attribute = "baseVal", .made_by = "impls/SVGAnimatedNumberList.zig get_baseVal: a new SVGNumberList reflecting the element (interfaces.SVGNumberList.initWith); its deinit releases its own element hold and detaches its live items" },
    .{ .definer = "SVGAnimatedNumberList", .attribute = "animVal", .made_by = "impls/SVGAnimatedNumberList.zig get_animVal: a new SVGNumberList reflecting the element (interfaces.SVGNumberList.initWith); its deinit releases its own element hold and detaches its live items" },
    // The transform, point and string lists, an SVGTransform's matrix object
    // and currentTranslate (lane svgtyped1, batch C): each impl makes its
    // object per call and keeps no copy.
    .{ .definer = "SVGGraphicsElement", .attribute = "transform", .made_by = "impls/SVGGraphicsElement.zig get_transform: a new SVGAnimatedTransformList (interfaces.SVGAnimatedTransformList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGClipPathElement", .attribute = "transform", .made_by = "impls/SVGClipPathElement.zig get_transform: a new SVGAnimatedTransformList (interfaces.SVGAnimatedTransformList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGGradientElement", .attribute = "gradientTransform", .made_by = "impls/SVGGradientElement.zig get_gradientTransform: a new SVGAnimatedTransformList (interfaces.SVGAnimatedTransformList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGPatternElement", .attribute = "patternTransform", .made_by = "impls/SVGPatternElement.zig get_patternTransform: a new SVGAnimatedTransformList (interfaces.SVGAnimatedTransformList.initWith); its deinit releases its own element hold" },
    .{ .definer = "SVGAnimatedTransformList", .attribute = "baseVal", .made_by = "impls/SVGAnimatedTransformList.zig get_baseVal: a new SVGTransformList reflecting the element (interfaces.SVGTransformList.initWith); its deinit releases its own element hold and detaches its live items" },
    .{ .definer = "SVGAnimatedTransformList", .attribute = "animVal", .made_by = "impls/SVGAnimatedTransformList.zig get_animVal: a new SVGTransformList reflecting the element (interfaces.SVGTransformList.initWith); its deinit releases its own element hold and detaches its live items" },
    .{ .definer = "SVGTransform", .attribute = "matrix", .made_by = "impls/SVGTransform.zig get_matrix: a new SVGMatrix reflecting the transform (interfaces.SVGMatrix.initWith); its deinit forgets its own edge to the transform" },
    .{ .definer = "SVGAnimatedPoints", .attribute = "points", .made_by = "impls/SVGAnimatedPoints.zig get_points: a new SVGPointList reflecting the element (interfaces.SVGPointList.initWith); its deinit releases its own element hold and detaches its live items" },
    .{ .definer = "SVGAnimatedPoints", .attribute = "animatedPoints", .made_by = "impls/SVGAnimatedPoints.zig get_animatedPoints: a new SVGPointList reflecting the element (interfaces.SVGPointList.initWith); its deinit releases its own element hold and detaches its live items" },
    .{ .definer = "SVGTests", .attribute = "requiredExtensions", .made_by = "impls/SVGTests.zig get_requiredExtensions: a new SVGStringList reflecting the element (interfaces.SVGStringList.initWith); its deinit releases its own element hold and its strings" },
    .{ .definer = "SVGTests", .attribute = "systemLanguage", .made_by = "impls/SVGTests.zig get_systemLanguage: a new SVGStringList reflecting the element (interfaces.SVGStringList.initWith); its deinit releases its own element hold and its strings" },
    .{ .definer = "SVGSVGElement", .attribute = "currentTranslate", .made_by = "impls/SVGSVGElement.zig get_currentTranslate: a new SVGPoint representing the element's current translation (interfaces.SVGPoint.initWith); its deinit releases its own element hold" },
};

/// A [SameObject] attribute whose value is a NODE the object holds itself, by
/// a counted hold its `traceHeldNodes` names to the collector
/// (dom.node_holds; GitHub #785). The getter answers what the object holds,
/// and nothing more is kept for it: no generated cache, no edge, no tie of the
/// two wrappers. A node has one wrapper, which lasts for as long as anything
/// holds the node for script, so every read answers the same object. Blink's
/// MutationRecord::target() and NodeIteratorBase::root() answer their traced
/// member the same way, and WebKit's their Ref.
///
/// It was cached and tied like any other child: a page's one read of
/// `record.target` wrote a private property on each of the two wrappers, and
/// the one on the node's kept the last record read, with every node that one
/// had removed, for as long as the page kept the element (GitHub #804).
pub const HeldNode = struct {
    interface: []const u8,
    attribute: []const u8,
    /// Where the object holds the node: the evidence.
    held_by: []const u8,
};

/// The [SameObject] attributes of interfaces that are no nodes whose object and whose owner keep each other by an internal field of each one's
/// wrapper (dom.same_object_cache.madeInFields), where any other pair is tied by private properties: the ones a page reads on an object it
/// just made. The two interfaces' impls say that their wrappers have the fields (`traced_fields` on their InternalState).
pub const InFields = struct {
    definer: []const u8,
    attribute: []const u8,
    /// The place in the owner's wrapper, and in the object's.
    owner: u8 = 0,
    object: u8 = 0,
};

pub const in_fields = [_]InFields{
    .{ .definer = "Request", .attribute = "headers" },
    .{ .definer = "Response", .attribute = "headers" },
    .{ .definer = "URL", .attribute = "searchParams" },
};

/// The fields of `definer`'s `attribute`, or null.
pub fn inFieldsOf(definer: []const u8, attribute: []const u8) ?InFields {
    for (in_fields) |entry| if (std.mem.eql(u8, entry.definer, definer) and std.mem.eql(u8, entry.attribute, attribute)) return entry;
    return null;
}

pub const held_nodes = [_]HeldNode{
    .{ .interface = "MutationRecord", .attribute = "target", .held_by = "impls/MutationRecord.zig InternalState: the hold of its target" },
    .{ .interface = "NodeIterator", .attribute = "root", .held_by = "impls/NodeIterator.zig InternalState.root_hold" },
    .{ .interface = "TreeWalker", .attribute = "root", .held_by = "impls/TreeWalker.zig InternalState.root_hold" },
};

/// A [SameObject] member whose object its impl keeps, and where it does.
pub const ImplKept = struct {
    /// As `Entry.definer`.
    definer: []const u8,
    attribute: []const u8,
    /// What keeps the object, and frees it: the evidence.
    kept_by: []const u8,
};

/// The [SameObject] members with a generated cache whose object is not that cache's alone. Each member that has steps is here or among
/// `entries`, or the generation fails (`requireWord`): one that is in neither leaks its object when the first wrap of it runs out of memory,
/// and nothing else shows it. An event's members need no word (`givenToItsEvent`).
pub const impl_kept = [_]ImplKept{
    .{ .definer = "CSSImportRule", .attribute = "styleSheet", .kept_by = "dom/style/objects.zig sheetObject: the sheet's record names it" },
    .{ .definer = "DOMQuad", .attribute = "p1", .kept_by = "impls/DOMQuad.zig: its constructor's point" },
    .{ .definer = "DOMQuad", .attribute = "p2", .kept_by = "as p1" },
    .{ .definer = "DOMQuad", .attribute = "p3", .kept_by = "as p1" },
    .{ .definer = "DOMQuad", .attribute = "p4", .kept_by = "as p1" },
    .{ .definer = "DataTransfer", .attribute = "items", .kept_by = "impls/DataTransfer.zig InternalState.items, by its own edge" },
    .{ .definer = "DataTransfer", .attribute = "files", .kept_by = "impls/DataTransfer.zig InternalState.files, by its own edge" },
    .{ .definer = "Document", .attribute = "plugins", .kept_by = "the object that embeds answers, which has an entry" },
    .{ .definer = "DocumentOrShadowRoot", .attribute = "styleSheets", .kept_by = "impls/Document.zig InternalState.style_sheets_kept; a shadow root's: dom/shadow_hosts.zig styleSheetsOf" },
    .{ .definer = "ElementInternals", .attribute = "states", .kept_by = "impls/ElementInternals.zig InternalState.states, by its own edge" },
    .{ .definer = "HTMLFieldSetElement", .attribute = "validity", .kept_by = "forms' ValidityState of the element, by its own edge" },
    .{ .definer = "HTMLMediaElement", .attribute = "audioTracks", .kept_by = "impls/HTMLMediaElement.zig keptList" },
    .{ .definer = "HTMLMediaElement", .attribute = "videoTracks", .kept_by = "impls/HTMLMediaElement.zig keptList" },
    .{ .definer = "HTMLMediaElement", .attribute = "textTracks", .kept_by = "impls/HTMLMediaElement.zig keptList" },
    .{ .definer = "IDBCursor", .attribute = "request", .kept_by = "the request that made the cursor" },
    .{ .definer = "IDBIndex", .attribute = "objectStore", .kept_by = "the store that the index was asked of" },
    .{ .definer = "IDBObjectStore", .attribute = "transaction", .kept_by = "the transaction that the store was asked of" },
    .{ .definer = "IDBTransaction", .attribute = "db", .kept_by = "the connection that made the transaction" },
    .{ .definer = "Performance", .attribute = "eventCounts", .kept_by = "dom/event_timing.zig eventCountsOf: the timeline's, by its own edge" },
    .{ .definer = "ServiceWorkerGlobalScope", .attribute = "registration", .kept_by = "service_worker/realm.zig: the environment's registration objects" },
    .{ .definer = "ServiceWorkerGlobalScope", .attribute = "serviceWorker", .kept_by = "service_worker/realm.zig: the environment's worker objects" },
    .{ .definer = "URL", .attribute = "searchParams", .kept_by = "impls/URL.zig InternalState.query_params_instance, which the URL's end frees" },
    .{ .definer = "WindowOrWorkerGlobalScope", .attribute = "indexedDB", .kept_by = "dom/global_settings.zig Objects, which the global's end frees" },
    .{ .definer = "WindowOrWorkerGlobalScope", .attribute = "caches", .kept_by = "as indexedDB" },
    .{ .definer = "WindowOrWorkerGlobalScope", .attribute = "crypto", .kept_by = "as indexedDB" },
    .{ .definer = "XMLHttpRequest", .attribute = "upload", .kept_by = "impls/XMLHttpRequest.zig InternalState.upload_edge" },
    .{ .definer = "Bluetooth", .attribute = "referringDevice", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRFrame", .attribute = "body", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRGPUSubImage", .attribute = "depthStencilTexture", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRGPUSubImage", .attribute = "motionVectorTexture", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRInputSource", .attribute = "gripSpace", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRInputSource", .attribute = "gamepad", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRInputSource", .attribute = "hand", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRPose", .attribute = "linearVelocity", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRPose", .attribute = "angularVelocity", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRView", .attribute = "camera", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRWebGLLayer", .attribute = "framebuffer", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRWebGLSubImage", .attribute = "depthStencilTexture", .kept_by = "no object yet: the getter answers null" },
    .{ .definer = "XRWebGLSubImage", .attribute = "motionVectorTexture", .kept_by = "no object yet: the getter answers null" },
};

/// Whether `definer` is an event, whose members are what the dictionary of its constructor gave it: script or the sender of the event made
/// them, and its impl holds them.
fn givenToItsEvent(definer: []const u8) bool {
    return std.mem.endsWith(u8, definer, "Event");
}

/// Whether somebody has said whose the object of `definer`'s [SameObject] `attribute` is.
pub fn hasWord(definer: []const u8, attribute: []const u8) bool {
    if (lookup(definer, attribute) != null or needsNoCache(definer, attribute) or givenToItsEvent(definer)) return true;
    for (impl_kept) |kept| if (std.mem.eql(u8, kept.definer, definer) and std.mem.eql(u8, kept.attribute, attribute)) return true;
    return false;
}

/// Refuses a [SameObject] member that has steps and a generated cache, and of which nobody has said whose its object is.
pub fn requireWord(definer: []const u8, attribute: []const u8) CheckError!void {
    if (hasWord(definer, attribute)) return;
    std.debug.print(
        \\  error: {s}.{s} is [SameObject] and has its steps, and src/webidl/codegen/same_object_children.zig does not say whose its object is.
        \\  Where its impl makes the object on each call and keeps nothing, it goes into `entries`; where the impl keeps it, into `impl_kept`.
        \\
    , .{ definer, attribute });
    return error.SameObjectChild;
}

/// The [SameObject] attributes whose object the thing that their owner is a view of names, for as long as the object lives, and keeps for
/// script by a walk of its own (GitHub #621): the object is one whoever asks, and which other object asks. As of a held node, nothing more is
/// kept for it: no generated cache, no edge, no tie of the two wrappers.
pub const of_models = [_]HeldNode{
    .{ .interface = "CSSStyleSheet", .attribute = "cssRules", .held_by = "dom/style/objects.zig: the sheet names it (SheetRecord.list), and it lives together with the sheet's other objects" },
    .{ .interface = "CSSStyleSheet", .attribute = "rules", .held_by = "dom/style/objects.zig: the same list" },
    .{ .interface = "CSSStyleRule", .attribute = "style", .held_by = "dom/style/objects.zig: the rule names it (Rule.style_object), and it lives together with the objects of its sheet (traceSheet)" },
};

/// Whether `interface`'s `attribute` answers a node the object holds, or an object that a model names: codegen caches neither.
pub fn needsNoCache(interface: []const u8, attribute: []const u8) bool {
    for (held_nodes ++ of_models) |held| {
        if (std.mem.eql(u8, held.interface, interface) and std.mem.eql(u8, held.attribute, attribute)) return true;
    }
    return false;
}

/// The interfaces whose every object a [SameObject] attribute answers holds
/// the element that it reflects (dom.node_holds.MemberHold; its impl's
/// `InternalState.element`, `translate_of` or `core`): an SVGAnimated* object,
/// its baseVal and animVal, and the lists of an SVG element. Such a child is
/// kept as a live collection is: an edge from an owner with no wrapper holds
/// the child strongly until the owner has one, and the child kept the owner
/// from ever ending, with its whole document (GitHub #282; script wraps the
/// owner first, so only a native read made that cycle). By the interface, not
/// by the attribute: a new attribute of one of them is right by itself.
pub const owner_holders = [_][]const u8{
    "SVGAnimatedAngle",
    "SVGAnimatedBoolean",
    "SVGAnimatedEnumeration",
    "SVGAnimatedInteger",
    "SVGAnimatedLength",
    "SVGAnimatedLengthList",
    "SVGAnimatedNumber",
    "SVGAnimatedNumberList",
    "SVGAnimatedPreserveAspectRatio",
    "SVGAnimatedRect",
    "SVGAnimatedString",
    "SVGAnimatedTransformList",
    "SVGAngle",
    "SVGLength",
    "SVGLengthList",
    "SVGNumberList",
    "SVGPoint",
    "SVGPointList",
    "SVGPreserveAspectRatio",
    "SVGRect",
    "SVGStringList",
    "SVGTransformList",
};

/// Whether the child that `definer`'s [SameObject] `attribute`, of the
/// interface `child`, answers holds its owner.
pub fn holdsOwner(definer: []const u8, attribute: []const u8, child: []const u8) bool {
    if (lookup(definer, attribute)) |entry| if (entry.holds_owner) return true;
    for (owner_holders) |holder| if (std.mem.eql(u8, holder, child)) return true;
    return false;
}

/// The entry for `definer`'s `attribute`, or null (the default: the impl
/// may keep the child itself).
pub fn lookup(definer: []const u8, attribute: []const u8) ?Entry {
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.definer, definer) and std.mem.eql(u8, entry.attribute, attribute)) return entry;
    }
    return null;
}

pub const CheckError = error{SameObjectChild};

/// Why `attr` cannot be an entry, or null when it can: a regular (not
/// static) [SameObject] attribute whose getter returns a platform object
/// (`return_type`, writer.getterReturnType's answer).
pub fn refusal(attr: types.Attribute, return_type: []const u8) ?[]const u8 {
    if (attr.static) return "it is static";
    const same_object = for (attr.extAttrs) |ext| {
        if (std.mem.eql(u8, ext.name, "SameObject")) break true;
    } else false;
    if (!same_object) return "it is not [SameObject]";
    if (!std.mem.eql(u8, return_type, "*runtime.Instance")) return "its getter does not return a platform object";
    return null;
}

/// The entries `definer` declares, checked against its own attributes: an
/// entry naming one of them must be one `refusal` allows; one naming none
/// matches no getter (the default applies). `types_of` answers an
/// attribute's getter return type.
pub fn check(definer: []const u8, own_attributes: []const types.Attribute, list: []const Entry, types_of: anytype) CheckError!void {
    for (list) |entry| {
        if (!std.mem.eql(u8, entry.definer, definer)) continue;
        const attr = for (own_attributes) |a| {
            if (std.mem.eql(u8, a.name, entry.attribute)) break a;
        } else continue;
        if (refusal(attr, types_of.returnType(attr))) |why| {
            std.debug.print("codegen: same_object_children.zig: {s}.{s} cannot be declared made per miss: {s}\n", .{ entry.definer, entry.attribute, why });
            return error.SameObjectChild;
        }
    }
}

/// `check` for `held_nodes` and `of_models`: an entry naming one of
/// `interface`'s own attributes names a regular [SameObject] one that returns
/// a platform object.
pub fn checkHeldNodes(interface: []const u8, own_attributes: []const types.Attribute, list: []const HeldNode, types_of: anytype) CheckError!void {
    for (list) |held| {
        if (!std.mem.eql(u8, held.interface, interface)) continue;
        const attr = for (own_attributes) |a| {
            if (std.mem.eql(u8, a.name, held.attribute)) break a;
        } else continue;
        if (refusal(attr, types_of.returnType(attr))) |why| {
            std.debug.print("codegen: same_object_children.zig: {s}.{s} cannot be declared one that needs no cache: {s}\n", .{ held.interface, held.attribute, why });
            return error.SameObjectChild;
        }
    }
}

const testing = std.testing;

const AllTyped = struct {
    answer: []const u8,

    fn returnType(self: AllTyped, attr: types.Attribute) []const u8 {
        _ = attr;
        return self.answer;
    }
};

test "an entry naming an attribute of its definer names a regular [SameObject] one that returns a platform object" {
    var same_object = [_]types.ExtendedAttribute{.{ .name = "SameObject" }};
    const attributes = [_]types.Attribute{
        .{ .name = "kept", .idlType = .{ .type = "DOMTokenList" }, .readonly = true, .extAttrs = &same_object },
        .{ .name = "plain", .idlType = .{ .type = "DOMTokenList" }, .readonly = true },
        .{ .name = "shared", .idlType = .{ .type = "DOMTokenList" }, .readonly = true, .static = true, .extAttrs = &same_object },
    };
    const instance_typed: AllTyped = .{ .answer = "*runtime.Instance" };
    try check("Box", &attributes, &.{.{ .definer = "Box", .attribute = "kept", .made_by = "x" }}, instance_typed);
    // Another definer's entries are not this one's.
    try check("Box", &attributes, &.{.{ .definer = "Other", .attribute = "missing", .made_by = "x" }}, instance_typed);
    // An attribute the definer does not have matches no getter.
    try check("Box", &attributes, &.{.{ .definer = "Box", .attribute = "missing", .made_by = "x" }}, instance_typed);
    try testing.expectError(error.SameObjectChild, check("Box", &attributes, &.{.{ .definer = "Box", .attribute = "plain", .made_by = "x" }}, instance_typed));
    try testing.expectError(error.SameObjectChild, check("Box", &attributes, &.{.{ .definer = "Box", .attribute = "shared", .made_by = "x" }}, instance_typed));
    try testing.expectError(error.SameObjectChild, check("Box", &attributes, &.{.{ .definer = "Box", .attribute = "kept", .made_by = "x" }}, AllTyped{ .answer = "runtime.DOMString" }));
}

test "a held node names a regular [SameObject] attribute that returns a platform object, once, and is no child made per miss" {
    var same_object = [_]types.ExtendedAttribute{.{ .name = "SameObject" }};
    const attributes = [_]types.Attribute{
        .{ .name = "target", .idlType = .{ .type = "Node" }, .readonly = true, .extAttrs = &same_object },
        .{ .name = "plain", .idlType = .{ .type = "Node" }, .readonly = true },
    };
    const instance_typed: AllTyped = .{ .answer = "*runtime.Instance" };
    try checkHeldNodes("Box", &attributes, &.{.{ .interface = "Box", .attribute = "target", .held_by = "x" }}, instance_typed);
    try checkHeldNodes("Box", &attributes, &.{.{ .interface = "Other", .attribute = "plain", .held_by = "x" }}, instance_typed);
    try testing.expectError(error.SameObjectChild, checkHeldNodes("Box", &attributes, &.{.{ .interface = "Box", .attribute = "plain", .held_by = "x" }}, instance_typed));
    try testing.expectError(error.SameObjectChild, checkHeldNodes("Box", &attributes, &.{.{ .interface = "Box", .attribute = "target", .held_by = "x" }}, AllTyped{ .answer = "runtime.DOMString" }));

    try testing.expect(needsNoCache("MutationRecord", "target"));
    try testing.expect(needsNoCache("CSSStyleRule", "style"));
    try testing.expect(!needsNoCache("CSSStyleRule", "styleMap"));
    try testing.expect(!needsNoCache("MutationRecord", "addedNodes"));
    try testing.expect(!needsNoCache("Range", "root"));
    const both = held_nodes ++ of_models;
    for (both, 0..) |held, i| {
        try testing.expect(held.held_by.len > 0);
        try testing.expect(lookup(held.interface, held.attribute) == null);
        for (both[i + 1 ..]) |other| {
            try testing.expect(!(std.mem.eql(u8, held.interface, other.interface) and std.mem.eql(u8, held.attribute, other.attribute)));
        }
    }
}

test "a live collection and an SVG element's reflecting object hold their owner, and no other child is said to" {
    try testing.expect(holdsOwner("Document", "forms", "HTMLCollection"));
    try testing.expect(holdsOwner("SVGRectElement", "x", "SVGAnimatedLength"));
    try testing.expect(holdsOwner("SVGAnimatedLength", "baseVal", "SVGLength"));
    // One that no entry names.
    try testing.expect(holdsOwner("SVGNewElement", "extent", "SVGAnimatedLength"));
    // No root, and no element.
    try testing.expect(!holdsOwner("Document", "applets", "HTMLCollection"));
    try testing.expect(!holdsOwner("Element", "classList", "DOMTokenList"));
    // It names its transform to the collector, and holds nothing.
    try testing.expect(!holdsOwner("SVGTransform", "matrix", "SVGMatrix"));
    for (owner_holders, 0..) |holder, i| for (owner_holders[i + 1 ..]) |other| try testing.expect(!std.mem.eql(u8, holder, other));
}

test "every entry names its definer and attribute, says which impl makes it, and is listed once" {
    for (entries, 0..) |entry, i| {
        try testing.expect(entry.definer.len > 0);
        try testing.expect(entry.attribute.len > 0);
        try testing.expect(entry.made_by.len > 0);
        for (entries[i + 1 ..]) |other| {
            try testing.expect(!(std.mem.eql(u8, entry.definer, other.definer) and std.mem.eql(u8, entry.attribute, other.attribute)));
        }
    }
    // Document.plugins returns embeds' object: never made per miss.
    try testing.expect(lookup("Document", "plugins") == null);
    try testing.expect(lookup("Document", "embeds") != null);
}

test "a [SameObject] member with steps says whose its object is, once, and where" {
    try requireWord("Navigator", "clipboard");
    try requireWord("Document", "plugins");
    try requireWord("MutationRecord", "target");
    try requireWord("XRSessionEvent", "session");
    try testing.expect(!hasWord("Window", "anewmember"));
    for (impl_kept, 0..) |kept, i| {
        try testing.expect(kept.kept_by.len > 0);
        try testing.expect(lookup(kept.definer, kept.attribute) == null);
        for (impl_kept[i + 1 ..]) |other| {
            try testing.expect(!(std.mem.eql(u8, kept.definer, other.definer) and std.mem.eql(u8, kept.attribute, other.attribute)));
        }
    }
}
