//! A binding call's own words, read where V8 put them: what the adapter calls (lane bind621, GitHub #621).
//!
//! v8_layout_reads.zig has each read and says which function of V8's headers it repeats; v8_layout.h has the constants.

const reads_mod = @import("v8_layout_reads.zig");

pub const Tagged = reads_mod.Tagged;
pub const compared = reads_mod.compared;
pub const NodeSlot = reads_mod.NodeSlot;
pub const NodeArgument = reads_mod.NodeArgument;
pub const Nullish = reads_mod.Nullish;
pub const ReturnKind = reads_mod.ReturnKind;
pub const Moved = reads_mod.Moved;
pub const catch_scope_slot = reads_mod.catch_scope_slot;
pub const iterator_target_field = reads_mod.iterator_target_field;
pub const iterator_place_field = reads_mod.iterator_place_field;

/// The reads with one constant out of place, for bind621_layout_test.zig. Only a build that compares has any use for them.
pub fn MovedReads(comptime moved: Moved) type {
    if (!compared) @compileError("only a build with Debug modules compares the reads");
    return reads_mod.Reads(moved);
}

const reads = reads_mod.Reads(null);
pub const isolateOf = reads.isolateOf;
pub const argumentCount = reads.argumentCount;
pub const runsInContext = reads.runsInContext;
pub const isolateData = reads.isolateData;
pub const setIsolateData = reads.setIsolateData;
pub const receiverAddress = reads.receiverAddress;
pub const contextAddress = reads.contextAddress;
pub const argumentAddress = reads.argumentAddress;
pub const constructed = reads.constructed;
pub const newTargetIs = reads.newTargetIs;
pub const mapOf = reads.mapOf;
pub const sameMap = reads.sameMap;
pub const receiverNodeSlot = reads.receiverNodeSlot;
pub const receiverObject = reads.receiverObject;
pub const signedReceiverNodeSlot = reads.signedReceiverNodeSlot;
pub const signedNodeSlot = reads.signedNodeSlot;
pub const isolateOfFast = reads.isolateOfFast;
pub const objectOfLocal = reads.objectOfLocal;
pub const smiArgument = reads.smiArgument;
pub const smiOf = reads.smiOf;
pub const receiverField = reads.receiverField;
pub const objectField = reads.objectField;
pub const setReceiverField = reads.setReceiverField;
pub const setReturnedField = reads.setReturnedField;
pub const smallInteger = reads.smallInteger;
pub const returnReceiverField = reads.returnReceiverField;
pub const wrappedValue = reads.wrappedValue;
pub const heapObjectArgument = reads.heapObjectArgument;
pub const argumentHandle = reads.argumentHandle;
pub const sameObject = reads.sameObject;
pub const isUndefined = reads.isUndefined;
pub const oneByteArgument = reads.oneByteArgument;
pub const isString = reads.isString;
pub const oneByteText = reads.oneByteText;
pub const textOfHandle = reads.textOfHandle;
pub const lentWrapped = reads.lentWrapped;
pub const isFlatOneByte = reads.isFlatOneByte;
pub const flatPieces = reads.flatPieces;
pub const most_pieces = reads_mod.most_pieces;
pub const flatLength = reads.flatLength;
pub const flatCharacters = reads.flatCharacters;
pub const nodeArgument = reads.nodeArgument;
pub const nullishArgument = reads.nullishArgument;
pub const booleanArgument = reads.booleanArgument;
pub const Wrapped = reads.Wrapped;
pub const wrappedArgument = reads.wrappedArgument;
pub const receiverWrapped = reads.receiverWrapped;
pub const PlatformLink = reads.PlatformLink;
pub const v8_version = reads_mod.v8_version;
pub const versionNumber = reads_mod.versionNumber;
pub const receiverPlatformLink = reads.receiverPlatformLink;
pub const Held = reads.Held;
pub const receiverHeld = reads.receiverHeld;
pub const signedReceiverHeld = reads.signedReceiverHeld;
pub const signedHeldOf = reads.signedHeldOf;
pub const signedReceiverPlatformLink = reads.signedReceiverPlatformLink;
pub const signedPlatformLink = reads.signedPlatformLink;
pub const setName = reads.setName;
pub const nameOf = reads.nameOf;
pub const isYoung = reads.isYoung;
pub const afterYoungCollection = reads.afterYoungCollection;
pub const isolateOfProperty = reads.isolateOfProperty;
pub const holderPlatformLink = reads.holderPlatformLink;
pub const holderNodeSlot = reads.holderNodeSlot;
pub const holderKeptSlot = reads.holderKeptSlot;
pub const nameString = reads.nameString;
pub const writtenObject = reads.writtenObject;
pub const wrappedLocal = reads.wrappedLocal;
pub const hasWrapper = reads.hasWrapper;
pub const returnPropertyWrapper = reads.returnPropertyWrapper;
pub const returnArgument = reads.returnArgument;
pub const returnKeptPropertyString = reads.returnKeptPropertyString;
pub const returnEmptyPropertyString = reads.returnEmptyPropertyString;
pub const returnBool = reads.returnBool;
pub const returnNull = reads.returnNull;
pub const returnUndefined = reads.returnUndefined;
pub const returnEmptyString = reads.returnEmptyString;
pub const returnKeptString = reads.returnKeptString;
pub const returnInteger = reads.returnInteger;
pub const returnNumber = reads.returnNumber;
pub const returnHandle = reads.returnHandle;
pub const returnNodeWrapper = reads.returnNodeWrapper;
