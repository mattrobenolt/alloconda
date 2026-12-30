//! Alloconda - Zig bindings for the Python C API
//!
//! This module provides ergonomic Zig wrappers for building Python extension modules.

// Core FFI and C bindings
const errors = @import("errors.zig");
pub const Exception = errors.Exception;
pub const ErrorMap = errors.ErrorMap;
pub const PyError = errors.PyError;
pub const raise = errors.raise;
pub const raiseFmt = errors.raiseFmt;
pub const setError = errors.setError;
pub const raiseObject = errors.raiseObject;
pub const reraise = errors.reraise;
pub const errorOccurred = errors.errorOccurred;
pub const clearError = errors.clearError;
pub const SavedError = errors.SavedError;
pub const saveError = errors.saveError;
pub const checkSignals = errors.checkSignals;
pub const raiseError = errors.raiseError;
pub const MakeErrorWrapper = errors.MakeErrorWrapper;
pub const ffi = @import("ffi.zig");
pub const c = ffi.c;
pub const PyObject = c.PyObject;
pub const py_ssize_t = c.Py_ssize_t;
pub const allocator = ffi.allocator;
pub const memAllocator = ffi.memAllocator;
pub const rawAllocator = ffi.rawAllocator;
pub const objAllocator = ffi.objAllocator;
pub const PyMemDomain = ffi.PyMemDomain;
pub const domainAllocator = ffi.domainAllocator;
pub const arenaAllocator = ffi.arenaAllocator;
pub const exceptionMatches = ffi.PyErr.exceptionMatches;
pub const math = @import("math.zig");
const method_mod = @import("method.zig");
pub const MethodOptions = method_mod.MethodOptions;
pub const MethodKind = method_mod.MethodKind;
pub const DefaultValue = method_mod.DefaultValue;
pub const default = method_mod.default;
pub const defaultBytes = method_mod.defaultBytes;
pub const function = method_mod.function;
pub const method = method_mod.method;
pub const classmethod = method_mod.classmethod;
pub const staticmethod = method_mod.staticmethod;
pub const property = method_mod.property;
pub const PropertySpec = method_mod.PropertySpec;
pub const buffer = method_mod.buffer;
pub const BufferSpec = method_mod.BufferSpec;
const module_mod = @import("module.zig");
pub const Module = module_mod.Module;
pub const Submodule = module_mod.Submodule;
pub const Class = module_mod.Class;
pub const BaseClass = module_mod.BaseClass;
pub const module = module_mod.module;
pub const submodule = module_mod.submodule;
pub const moduleState = module_mod.moduleState;
const types = @import("types.zig");
pub const ObjectBase = types.ObjectBase;
pub const BorrowedObject = types.BorrowedObject;
pub const OwnedObject = types.OwnedObject;
pub const Object = types.Object;
pub const SendResult = types.SendResult;
pub const SendOutcome = types.SendOutcome;
pub const Unset = types.Unset;
pub const unset = types.unset;
pub const Maybe = types.Maybe;
pub const InternedName = types.InternedName;
pub const BytesBase = types.BytesBase;
pub const Bytes = types.Bytes;
pub const OwnedBytes = types.OwnedBytes;
pub const BytesView = types.BytesView;
pub const StrOrBytes = types.StrOrBytes;
pub const IoReader = types.IoReader;
pub const IoWriter = types.IoWriter;
pub const IoBufferedReader = types.IoBufferedReader;
pub const IoUnbufferedReader = types.IoUnbufferedReader;
pub const IoBufferedWriter = types.IoBufferedWriter;
pub const IoUnbufferedWriter = types.IoUnbufferedWriter;
pub const Buffer = types.Buffer;
pub const BufferFlags = types.BufferFlags;
pub const BufferView = types.BufferView;
pub const BufferRef = types.BufferRef;
pub const ListBase = types.ListBase;
pub const List = types.List;
pub const OwnedList = types.OwnedList;
pub const DictBase = types.DictBase;
pub const Dict = types.Dict;
pub const OwnedDict = types.OwnedDict;
pub const TupleBase = types.TupleBase;
pub const Tuple = types.Tuple;
pub const OwnedTuple = types.OwnedTuple;
pub const SetBase = types.SetBase;
pub const Set = types.Set;
pub const OwnedSet = types.OwnedSet;
pub const FrozenSetBase = types.FrozenSetBase;
pub const FrozenSet = types.FrozenSet;
pub const OwnedFrozenSet = types.OwnedFrozenSet;
pub const ByteArrayBase = types.ByteArrayBase;
pub const ByteArray = types.ByteArray;
pub const OwnedByteArray = types.OwnedByteArray;
pub const Sequence = types.Sequence;
pub const Iterator = types.Iterator;
pub const AsyncGeneratorBase = types.AsyncGeneratorBase;
pub const AsyncGenerator = types.AsyncGenerator;
pub const OwnedAsyncGenerator = types.OwnedAsyncGenerator;
pub const DictIter = types.DictIter;
pub const isWrapperType = types.isWrapperType;
pub const Gil = types.Gil;
pub const ExceptionDef = types.ExceptionDef;
pub const exception = types.exception;
pub const Long = types.Long;
pub const LongOverflow = ffi.LongOverflow;
pub const importModule = types.importModule;
pub const builtins = types.builtins;
pub const typing = types.typing;
pub const dataclasses = types.dataclasses;
pub const noneType = types.noneType;
pub const unwrapOptional = types.unwrapOptional;
pub const fromPy = types.fromPy;
pub const fromPyBytes = types.fromPyBytes;
pub const fromPyAlloc = types.fromPyAlloc;
pub const fromPyAllocBytes = types.fromPyAllocBytes;
pub const freePyAlloc = types.freePyAlloc;
pub const toPy = types.toPy;
pub const toPyBytes = types.toPyBytes;
pub const none = types.none;
pub const notImplemented = types.notImplemented;
pub const VisitProc = ffi.VisitProc;
pub const VisitArg = ffi.VisitArg;
pub const Visitor = types.Visitor;
pub const VisitError = types.VisitError;
pub const GetBufferProc = ffi.GetBufferProc;
pub const ReleaseBufferProc = ffi.ReleaseBufferProc;
pub const SendFunc = ffi.SendFunc;
pub const visit = types.visit;
pub const visitOptional = types.visitOptional;
pub const clearOptional = types.clearOptional;

/// Instantiate a built-in Python exception with the given arguments.
///
/// Example: `py.newException(.ValueError, .{ "bad input", 42 })` or
/// `py.newException(.StopAsyncIteration, .{})`.
pub fn newException(comptime kind: Exception, args: anytype) PyError!OwnedObject {
    return Object.borrowed(errors.exceptionPtr(kind)).call(args);
}

// TODO: BigInt/Int disabled for now; revisit once allocator boundary is explicit.

test {
    _ = @import("stubgen.zig");
    _ = @import("stub_types.zig");
}
