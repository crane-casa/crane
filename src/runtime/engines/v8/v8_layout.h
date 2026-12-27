// The V8 constants v8_layout.zig reads a binding call with (lane bind621, GitHub #621).
//
// ONE list, read twice. v8_wrapper.cpp includes this file and checks every value against V8's own headers with a
// static_assert, so a V8 whose layout moved does not compile; v8_layout.zig embeds this file and takes the values from
// it at comptime, so the Zig side has no copy of a number to keep in step. A static_assert holds a number, not its
// meaning: v8_layout.zig says, read by read, which header function it repeats, and in every build with Debug modules -
// the unit tests, the bug-finding WPT run - it compares each answer with that function's own.
//
//   CRANE_V8_FRAME(name, value, constant)     a constant of FunctionCallbackInfo's private frame enum
//                                             (v8-function-callback.h, "Frame block")
//   CRANE_V8_PROPERTY(name, value, constant)  a constant of PropertyCallbackInfo's private index list (the same header)
//   CRANE_V8_LAYOUT(name, value, expression)  any other constant expression over V8's public headers
//
// One entry a line; `value` is a decimal or 0x integer.

// v8-version.h: which V8 the rest of this file is of. Two facts that no header has are read of that one alone
// (young_objects.zig `read_from`).
CRANE_V8_LAYOUT(v8_version, 0x100000008d0020, (uint64_t{V8_MAJOR_VERSION} << 48) | (uint64_t{V8_MINOR_VERSION} << 32) | (uint64_t{V8_BUILD_NUMBER} << 16) | V8_PATCH_LEVEL)

// v8-function-callback.h, FunctionCallbackInfo<T>: indexes into values_, eight bytes each.
CRANE_V8_FRAME(new_target_index, -1, kNewTargetIndex)
CRANE_V8_FRAME(argc_index, 0, kArgcIndex)
CRANE_V8_FRAME(frame_type_index, 2, kFrameTypeIndex)
CRANE_V8_FRAME(isolate_index, 5, kIsolateIndex)
CRANE_V8_FRAME(return_value_index, 6, kReturnValueIndex)
CRANE_V8_FRAME(context_index, 7, kContextIndex)
CRANE_V8_FRAME(receiver_index, 9, kReceiverIndex)
CRANE_V8_FRAME(first_argument_index, 10, kFirstJSArgumentIndex)

// v8-function-callback.h, PropertyCallbackInfo<T>: indexes into args_, eight bytes each.
CRANE_V8_PROPERTY(property_holder_index, 8, kHolderIndex)
CRANE_V8_PROPERTY(property_isolate_index, 5, kIsolateIndex)
CRANE_V8_PROPERTY(property_return_value_index, 6, kReturnValueIndex)

// v8-internal.h, Internals: "IsolateData layout guarantees", byte offsets from the Isolate.
CRANE_V8_LAYOUT(isolate_embedder_data_offset, 0x2b0, internal::Internals::kIsolateEmbedderDataOffset)
CRANE_V8_LAYOUT(isolate_embedder_data_slots, 4, internal::Internals::kNumIsolateDataSlots)
CRANE_V8_LAYOUT(isolate_catch_scope_slot, 3, kBindingCatchScopeSlot)
// What is left of the block that V8 makes its young objects in: three words, the block's start, where the next object goes, and
// the end (V8's src/heap/linear-allocation-area.h, which no public header repeats). Compiled code makes an object by moving the
// second. Every build with Debug modules compares each object made so with the API's own words about it (young_nodes.zig).
CRANE_V8_LAYOUT(isolate_young_area_offset, 0xc8, internal::Internals::kNewAllocationInfoOffset)
CRANE_V8_LAYOUT(isolate_cpp_heap_pointer_table_offset, 0x2f8, internal::Internals::kIsolateCppHeapPointerTableOffset + internal::Internals::kExternalEntityTableBasePointerOffset)
CRANE_V8_LAYOUT(isolate_roots_offset, 0x3a0, internal::Internals::kIsolateRootsOffset)

// v8-internal.h, Internals: the roots the API names.
CRANE_V8_LAYOUT(undefined_root_index, 0, internal::Internals::kUndefinedValueRootIndex)
CRANE_V8_LAYOUT(null_root_index, 2, internal::Internals::kNullValueRootIndex)
CRANE_V8_LAYOUT(true_root_index, 3, internal::Internals::kTrueValueRootIndex)
CRANE_V8_LAYOUT(false_root_index, 4, internal::Internals::kFalseValueRootIndex)
CRANE_V8_LAYOUT(empty_string_root_index, 5, internal::Internals::kEmptyStringRootIndex)

// v8-internal.h: tagged values. A heap object's address has the low bit set; a Smi is its value shifted.
CRANE_V8_LAYOUT(heap_object_tag, 1, internal::kHeapObjectTag)
CRANE_V8_LAYOUT(heap_object_tag_mask, 3, internal::kHeapObjectTagMask)
CRANE_V8_LAYOUT(smi_shift, 1, internal::kSmiTagSize + internal::kSmiShiftSize)
CRANE_V8_LAYOUT(smi_tag, 0, internal::kSmiTag)
CRANE_V8_LAYOUT(smi_value_bits, 31, internal::kSmiValueSize)
CRANE_V8_LAYOUT(tagged_field_size, 4, internal::kApiTaggedSize)
CRANE_V8_LAYOUT(cage_base_alignment, 0x100000000, internal::kPtrComprCageBaseAlignment)

// v8-internal.h, Internals: an object's map, and the map's instance type.
CRANE_V8_LAYOUT(object_map_offset, 0, internal::Internals::kHeapObjectMapOffset)
CRANE_V8_LAYOUT(map_instance_type_offset, 8, internal::Internals::kMapInstanceTypeOffset)
CRANE_V8_LAYOUT(js_special_api_object_type, 0x410, internal::Internals::kJSSpecialApiObjectType)
CRANE_V8_LAYOUT(first_js_api_object_type, 0x422, internal::Internals::kFirstJSApiObjectType)
CRANE_V8_LAYOUT(last_js_api_object_type, 0x80a, internal::Internals::kLastJSApiObjectType)

// v8-internal.h, Internals: a String. Its instance type says how its characters are kept; the header names the two external
// representations and the encoding's bit, and a sequential String's - the characters in the object itself - is the
// encoding alone. An external String keeps its resource right after the header every String has: the map, the hash and
// the length; a sequential one keeps its characters there.
CRANE_V8_LAYOUT(first_nonstring_type, 0x80, internal::Internals::kFirstNonstringType)
CRANE_V8_LAYOUT(string_representation_mask, 0x0f, internal::Internals::kStringRepresentationAndEncodingMask)
CRANE_V8_LAYOUT(string_sequential_one_byte, 0x08, internal::Internals::kStringEncodingMask)
CRANE_V8_LAYOUT(string_length_offset, 8, internal::Internals::kStringResourceOffset - internal::kApiInt32Size)
CRANE_V8_LAYOUT(string_characters_offset, 12, internal::Internals::kStringResourceOffset)

// A String that is two others, one behind the other, until somebody reads it flat: what `'row ' + i` makes from 13
// characters on (V8's ConsString, src/objects/string.h). Its representation is 1 beside the encoding's bit, which no public
// header names, and the two stand where a sequential String has its characters. Every build with Debug modules compares the
// text read from the two with the API's own (string_caches.zig, compareArgument).
CRANE_V8_LAYOUT(string_pair_one_byte, 0x09, internal::Internals::kStringEncodingMask | 1)
CRANE_V8_LAYOUT(string_pair_first_offset, 12, internal::Internals::kStringResourceOffset)
CRANE_V8_LAYOUT(string_pair_second_offset, 16, internal::Internals::kStringResourceOffset + internal::kApiTaggedSize)

// v8-fast-api-calls.h, FastApiCallbackOptions: what V8's optimized code hands a fast call beside its arguments.
CRANE_V8_LAYOUT(fast_options_isolate_offset, 0, offsetof(FastApiCallbackOptions, isolate))

// v8-internal.h, Internals: the frame of a construct call.
CRANE_V8_LAYOUT(construct_frame_type, 19, internal::Internals::kFrameTypeApiConstructExit)

// v8-exception.h: a TryCatch, which catch_scope.zig keeps in a binding call's frame.
CRANE_V8_LAYOUT(try_catch_size, 48, sizeof(TryCatch))
CRANE_V8_LAYOUT(try_catch_alignment, 8, alignof(TryCatch))

// v8-sandbox.h, ReadCppHeapPointerField, and v8-internal.h: the pointer Object::Wrap gives an API object.
CRANE_V8_LAYOUT(object_cpp_heap_pointer_offset, 12, internal::Internals::kJSObjectHeaderSize)
CRANE_V8_LAYOUT(cpp_heap_pointer_index_shift, 6, internal::kExternalPointerIndexShift)
CRANE_V8_LAYOUT(cpp_heap_pointer_tag_shift, 1, internal::kCppHeapPointerTagShift)
CRANE_V8_LAYOUT(cpp_heap_pointer_payload_shift, 16, internal::kCppHeapPointerPayloadShift)
CRANE_V8_LAYOUT(cpp_heap_pointer_handle_size, 4, sizeof(internal::CppHeapPointerHandle))

// v8-internal.h, Internals: an API object's internal fields (Object::GetInternalField), and the first byte of its map's
// sizes, before the instance type: how many words its objects take. No header names that byte; every build with Debug
// modules compares what is read of it with Object::InternalFieldCount (v8_Debug_HeldSlot; held_objects.zig).
CRANE_V8_LAYOUT(map_object_words_offset, 4, internal::Internals::kMapInstanceTypeOffset - internal::kApiInt32Size)
CRANE_V8_LAYOUT(internal_fields_offset, 16, internal::Internals::kJSAPIObjectWithEmbedderSlotsHeaderSize)
CRANE_V8_LAYOUT(internal_field_size, 8, internal::Internals::kEmbedderDataSlotSize)

// v8-internal.h, Internals: an Array whose items are all there, each a tagged word of one block (V8's PACKED_ELEMENTS, the
// kind of the Array that v8::Array::New makes of the items it is given). The block is the last word of the header every
// object has, the length the first after it; the block's own header is its map and its size. No public header names the
// first two; every build with Debug modules compares the length and each item with the API's own (v8_Debug_ArrayItem).
CRANE_V8_LAYOUT(object_elements_offset, 8, internal::Internals::kJSObjectHeaderSize - internal::kApiTaggedSize)
CRANE_V8_LAYOUT(array_length_offset, 12, internal::Internals::kJSObjectHeaderSize)
CRANE_V8_LAYOUT(elements_header_size, 8, internal::Internals::kFixedArrayHeaderSize)

// v8_wrapper.cpp's own: which internal field of an iterator object is which (IteratorField).
CRANE_V8_LAYOUT(iterator_target_field, 0, kIteratorTarget)
CRANE_V8_LAYOUT(iterator_place_field, 1, kIteratorPlace)

// v8_wrapper.cpp's own: the fields of an observable array's handler - its list where it is an Array, its number, its Proxy, and the
// values of a list that there is room for (ObservableArrayField).
CRANE_V8_LAYOUT(observable_array_list_field, 0, kObservableArrayList)
CRANE_V8_LAYOUT(observable_array_number_field, 1, kObservableArrayNumber)
CRANE_V8_LAYOUT(observable_array_proxy_field, 2, kObservableArrayProxy)
CRANE_V8_LAYOUT(observable_array_first_item_field, 3, kObservableArrayFirstItem)
CRANE_V8_LAYOUT(observable_array_room, 5, kObservableArrayRoom)
CRANE_V8_LAYOUT(observable_array_field_count, 8, kObservableArrayFieldCount)

// v8_wrapper.cpp's own: a node wrapper's anchor (NodeAnchor), the tag it is wrapped with, and its slot field.
CRANE_V8_LAYOUT(node_anchor_tag, 2, crane_tags::kNodeAnchor)
CRANE_V8_LAYOUT(node_anchor_slot_offset, 8, kNodeAnchorSlotOffset)
CRANE_V8_LAYOUT(node_anchor_object_offset, 16, kNodeAnchorObjectOffset)
CRANE_V8_LAYOUT(node_anchor_entry_bit, 1, NodeAnchor::kEntryBit)

// v8_wrapper.cpp's own: any other platform object's wrapper's anchor (PlatformAnchor) - the tags it is wrapped with and its
// link, and the link's bit that says it is the wrapper cache's record of the wrapper
// (CraneWrapperCell, wrapper_cache.zig `Cell`), which names the instance.
CRANE_V8_LAYOUT(platform_anchor_first_tag, 0x80, static_cast<uint16_t>(crane_tags::kPlatformObjectAnchorRange.first))
CRANE_V8_LAYOUT(platform_anchor_last_tag, 0x81, static_cast<uint16_t>(crane_tags::kPlatformObjectAnchorRange.last))
CRANE_V8_LAYOUT(platform_anchor_link_offset, 8, kPlatformAnchorLinkOffset)
CRANE_V8_LAYOUT(platform_link_main_record_bit, 1, PlatformAnchor::kMainCellBit)
CRANE_V8_LAYOUT(platform_link_world_record_bit, 2, PlatformAnchor::kWorldCellBit)
CRANE_V8_LAYOUT(wrapper_record_instance_offset, 8, offsetof(CraneWrapperCell, instance))
