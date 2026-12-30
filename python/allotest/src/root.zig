//! Comprehensive test module for alloconda.
//!
//! This module exercises all public alloconda APIs to ensure correct behavior
//! across Python versions and platforms. Each section maps to a corresponding
//! Python test file.

const std = @import("std");

const py = @import("alloconda");

const my_error = py.exception("MyError", "Custom test exception.", .Exception);
const qualified_error = py.exception(
    "allotest._allotest.QualifiedError",
    "Custom test exception declared with a fully qualified name.",
    .Exception,
);
const unregistered_error = py.exception("UnregisteredError", "Exception that is never registered.", .Exception);

// ============================================================================
// Module Definition
// ============================================================================

// ziglint-ignore: Z006
pub const MODULE = py.module("Alloconda test suite module.", .{
    // Basic function binding
    .add = py.function(add, .{ .doc = "Add two integers" }),
    .add3 = py.function(add3, .{ .doc = "Add two or three integers" }),
    .add_named = py.function(addNamed, .{ .doc = "Add named integers", .args = &.{ "a", "b", "c" } }),
    .defaults_add = py.function(defaultsAdd, .{
        .doc = "Add three integers with defaults for the trailing two",
        .args = &.{ "a", "b", "c" },
        .defaults = &.{ py.default(2), py.default(3) },
    }),
    .defaults_types = py.function(defaultsTypes, .{
        .doc = "Return defaults of several supported types as a tuple",
        .args = &.{ "flag", "count", "ratio", "name" },
        .defaults = &.{ py.default(true), py.default(-3), py.default(1.5), py.default("default") },
    }),
    .defaults_unsigned = py.function(defaultsUnsigned, .{
        .doc = "Return an unsigned integer with a default",
        .args = &.{"value"},
        .defaults = &.{py.default(@as(u64, 42))},
    }),
    .defaults_none = py.function(defaultsNone, .{
        .doc = "Return an optional integer with a None default",
        .args = &.{"value"},
        .defaults = &.{py.default(null)},
    }),
    .defaults_positional = py.function(defaultsAdd, .{
        .doc = "Add three integers with positional-only trailing defaults",
        .defaults = &.{ py.default(2), py.default(3) },
    }),
    .defaults_all = py.function(defaultsAll, .{
        .doc = "Return an integer that always has a default",
        .args = &.{"value"},
        .defaults = &.{py.default(11)},
    }),
    .defaults_enum = py.function(defaultsEnum, .{
        .doc = "Return enum tag names with enum defaults, preserving explicit None",
        .args = &.{ "mode", "optional_mode" },
        .defaults = &.{ py.default(DefaultMode.fast), py.default(DefaultMode.slow) },
    }),
    .defaults_bytes = py.function(defaultsBytes, .{
        .doc = "Return bytes wrapper arguments with explicit bytes defaults",
        .args = &.{ "data", "optional_data" },
        .defaults = &.{ py.defaultBytes("fallback\x00\xff"), py.defaultBytes("opt") },
    }),
    .defaults_tuple = py.function(defaultsTuple, .{
        .doc = "Return a tuple default unchanged",
        .args = &.{"pair"},
        .defaults = &.{py.default(.{ 1, "x" })},
    }),
    .defaults_nested_tuple = py.function(defaultsNestedTuple, .{
        .doc = "Return a nested tuple default with an optional element",
        .args = &.{"value"},
        .defaults = &.{py.default(.{ .{ 2, "n" }, null })},
    }),
    .defaults_optional_tuple = py.function(defaultsOptionalTuple, .{
        .doc = "Return an optional tuple default or None when explicitly passed None",
        .args = &.{"pair"},
        .defaults = &.{py.default(.{ 1, "x" })},
    }),
    .options_extended = py.function(optionsExtended, .{
        .doc = "Exercise options struct enum, tuple, and string defaults",
        .options_param = true,
    }),

    // Variadic capture and keyword-only signatures
    .varargs_collect = py.function(varargsCollect, .{
        .doc = "Return all positional arguments as a tuple",
        .args = &.{"*args"},
    }),
    .varargs_optional = py.function(varargsOptional, .{
        .doc = "Return all positional arguments as a tuple, or None when empty",
        .args = &.{"*args"},
    }),
    .kwargs_collect = py.function(kwargsCollect, .{
        .doc = "Return all keyword arguments as a dict",
        .args = &.{"**kwargs"},
    }),
    .kwargs_optional = py.function(kwargsOptional, .{
        .doc = "Return all keyword arguments as a dict, or None when empty",
        .args = &.{"**kwargs"},
    }),
    .mixed_args_kwargs = py.function(mixedArgsKwargs, .{
        .doc = "Return first argument plus captured *args and **kwargs",
        .args = &.{ "a", "*args", "**kwargs" },
    }),
    .mixed_args_no_kwargs = py.function(mixedArgsNoKwargs, .{
        .doc = "Return first argument plus captured *args, rejecting keywords",
        .args = &.{ "a", "*args" },
    }),
    .varargs_with_defaults = py.function(varargsWithDefaults, .{
        .doc = "Return a keyword-only defaulted parameter with captured *args",
        .args = &.{ "a", "*args", "b" },
        .defaults = &.{py.default(10)},
    }),
    .posonly_trailing = py.function(posonlyTrailing, .{
        .doc = "Accept a single trailing positional-only parameter",
        .args = &.{ "a", "/" },
        .defaults = &.{py.default(5)},
    }),
    .posonly_kwonly_required = py.function(posonlyKwonlyRequired, .{
        .doc = "Accept positional-only and required keyword-only parameters",
        .args = &.{ "a", "/", "*", "c" },
    }),
    .full_signature = py.function(fullSignature, .{
        .doc = "Exercise positional-only, keyword-only, defaults, and **kwargs",
        .args = &.{ "a", "/", "b", "*", "c", "**kwargs" },
        .defaults = &.{ py.default(1), py.default(2) },
    }),
    .posonly_kwonly_no_kwargs = py.function(posonlyKwonlyNoKwargs, .{
        .doc = "Exercise positional-only and keyword-only parameters without **kwargs",
        .args = &.{ "a", "/", "b", "*", "c" },
        .defaults = &.{ py.default(1), py.default(2) },
    }),

    // Struct-based options parameters
    .options_connect = py.function(optionsConnect, .{
        .doc = "Exercise a trailing options struct with required, defaulted, and optional fields",
        .args = &.{"target"},
        .options_param = true,
    }),
    .options_mixed = py.function(optionsMixed, .{
        .doc = "Exercise options struct with positional-only, keyword-only, and defaulted fixed args",
        .args = &.{ "a", "/", "b" },
        .defaults = &.{py.default(7)},
        .options_param = true,
    }),
    .options_positional_only = py.function(optionsPositionalOnly, .{
        .doc = "Exercise options struct with unnamed positional-only fixed args",
        .options_param = true,
    }),
    .options_kwargs = py.function(optionsKwargs, .{
        .doc = "Exercise options struct with **kwargs capture",
        .args = &.{ "prefix", "**kwargs" },
        .options_param = true,
    }),
    .options_nested = py.function(optionsNested, .{
        .doc = "Exercise nested struct, array, and optional fields in an options struct",
        .args = &.{},
        .options_param = true,
    }),
    .options_varargs = py.function(optionsVarargs, .{
        .doc = "Exercise options struct with *args capture",
        .args = &.{ "a", "*args" },
        .options_param = true,
    }),
    .options_empty = py.function(optionsEmpty, .{
        .doc = "Exercise an empty options struct",
        .options_param = true,
    }),

    // Positional-or-keyword options parameters and Maybe sentinel
    .options_pos_connect = py.function(optionsPosConnect, .{
        .doc = "Exercise positional-or-keyword options fields with defaults and optional None",
        .args = &.{"target"},
        .options_param = true,
        .options_positional = true,
    }),
    .options_pos_mixed = py.function(optionsMixed, .{
        .doc = "Exercise positional-or-keyword options after fixed positional-only/defaulted args",
        .args = &.{ "a", "/", "b" },
        .defaults = &.{py.default(7)},
        .options_param = true,
        .options_positional = true,
    }),
    .options_pos_captures = py.function(optionsPosCaptures, .{
        .doc = "Exercise positional-or-keyword options with *args, keyword-only fixed, and **kwargs",
        .args = &.{ "a", "*args", "b", "**kwargs" },
        .defaults = &.{py.default(10)},
        .options_param = true,
        .options_positional = true,
    }),
    .options_pos_kwonly = py.function(optionsPosKwOnly, .{
        .doc = "Exercise positional-or-keyword options before a keyword-only fixed argument",
        .args = &.{ "a", "*", "b" },
        .defaults = &.{py.default(10)},
        .options_param = true,
        .options_positional = true,
    }),
    .options_pos_unnamed = py.function(optionsPosUnnamed, .{
        .doc = "Exercise positional-or-keyword options with unnamed positional-only fixed args",
        .options_param = true,
        .options_positional = true,
    }),
    .options_maybe = py.function(optionsMaybe, .{
        .doc = "Exercise py.Maybe options fields distinguishing omitted, None, and values",
        .options_param = true,
    }),
    .options_maybe_pos = py.function(optionsMaybe, .{
        .doc = "Exercise positional-or-keyword py.Maybe options fields",
        .options_param = true,
        .options_positional = true,
    }),
    .maybe_fixed_string = py.function(maybeFixedString, .{
        .doc = "Return state of a py.Maybe fixed string parameter",
        .args = &.{"value"},
    }),
    .maybe_fixed_noargs = py.function(maybeFixedString, .{
        .doc = "Return state of an unnamed py.Maybe string parameter",
    }),
    .maybe_default_string = py.function(maybeDefaultString, .{
        .doc = "Return state of a defaulted py.Maybe string parameter",
        .args = &.{"value"},
        .defaults = &.{py.default("fallback")},
    }),
    .maybe_default_none = py.function(maybeDefaultString, .{
        .doc = "Return state of a py.Maybe string parameter with a None default",
        .args = &.{"value"},
        .defaults = &.{py.default(null)},
    }),
    .maybe_default_int = py.function(maybeDefaultInt, .{
        .doc = "Return state code of a defaulted py.Maybe integer parameter",
        .args = &.{"value"},
        .defaults = &.{py.default(5)},
    }),
    .maybe_object_echo = py.function(maybeObjectEcho, .{
        .doc = "Echo a py.Maybe object parameter",
        .args = &.{"value"},
    }),
    .maybe_manual_null = py.function(maybeManualNull, .{
        .doc = "Read a py.Maybe object through py.fromPy with a null pointer",
    }),
    .maybe_helper_from_py = py.function(maybeHelperFromPy, .{
        .doc = "Classify a Python object through manual py.fromPy(py.Maybe(py.Object))",
        .args = &.{"value"},
    }),
    .maybe_binary_echo = py.function(maybeBinaryEcho, .{
        .doc = "Echo a py.Maybe byte slice with the opt-in bytes mapping",
        .args = &.{"value"},
        .bytes = true,
    }),
    .maybe_alloc_state = py.function(maybeAllocState, .{
        .doc = "Allocate and free a py.Maybe payload through py.fromPyAlloc/py.freePyAlloc",
        .args = &.{"value"},
    }),

    // Type conversions
    .identity_int = py.function(identityInt, .{ .doc = "Return an integer unchanged" }),
    .identity_float = py.function(identityFloat, .{ .doc = "Return a float unchanged" }),
    .identity_bool = py.function(identityBool, .{ .doc = "Return a bool unchanged" }),
    .identity_str = py.function(identityStr, .{ .doc = "Return a string unchanged" }),
    .identity_bytes = py.function(identityBytes, .{ .doc = "Return bytes unchanged" }),
    .identity_optional = py.function(identityOptional, .{ .doc = "Return optional string or None" }),
    .identity_object = py.function(identityObject, .{ .doc = "Return any object unchanged" }),
    .annotated_object_return = py.function(annotatedObjectReturn, .{
        .doc = "Return any object unchanged with an explicit stub return annotation",
        .args = &.{"value"},
        .returns = "str | None",
    }),
    .int64_or_uint64 = py.function(int64OrUint64, .{ .doc = "Parse int as signed/unsigned 64-bit" }),
    .obj_as_i64_overflow = py.function(
        objAsI64Overflow,
        .{ .doc = "Extract i64 via Object.asI64Overflow and report overflow and error state", .args = &.{"value"} },
    ),
    .long_as_i64_overflow = py.function(
        longAsI64Overflow,
        .{ .doc = "Extract i64 via Long.asI64Overflow and report overflow and error state", .args = &.{"value"} },
    ),
    .mask_u32 = py.function(maskU32, .{ .doc = "Mask int to u32" }),
    .mask_u64 = py.function(maskU64, .{ .doc = "Mask int to u64" }),
    // TODO: BigInt/Int disabled for now; revisit once allocator boundary is explicit.

    // Bytes operations
    .bytes_len = py.function(bytesLen, .{ .doc = "Return length of bytes" }),
    .bytes_slice = py.function(bytesSlice, .{ .doc = "Return slice of bytes as new bytes" }),
    .bytes_create = py.function(bytesCreate, .{ .doc = "Create bytes from string" }),
    .buffer_len = py.function(bufferLen, .{ .doc = "Return length of buffer" }),
    .buffer_sum = py.function(bufferSum, .{ .doc = "Return sum of buffer bytes" }),
    .bytes_view_len = py.function(bytesViewLen, .{ .doc = "Return length of bytes-like view" }),
    .bytes_view_sum = py.function(bytesViewSum, .{ .doc = "Return sum of bytes-like view" }),
    .bytes_view_is_buffer = py.function(bytesViewIsBuffer, .{ .doc = "Return true if view wraps a buffer" }),
    .str_or_bytes_len = py.function(strOrBytesLen, .{ .doc = "Return length of str or bytes-like input" }),
    .str_or_bytes_copy = py.function(strOrBytesCopy, .{ .doc = "Copy str or bytes-like input into bytes" }),
    .str_or_bytes_sum = py.function(strOrBytesSum, .{ .doc = "Sum bytes of a str or bytes-like input" }),
    .io_read = py.function(ioRead, .{ .doc = "Read from a binary IO object" }),
    .write_all = py.function(writeAll, .{ .doc = "Write all bytes to a binary IO object" }),
    .io_buffered_read = py.function(
        ioBufferedRead,
        .{ .doc = "Read with a typed buffered IO reader adapter" },
    ),
    .io_unbuffered_read = py.function(
        ioUnbufferedRead,
        .{ .doc = "Read with a typed unbuffered IO reader adapter" },
    ),
    .io_buffered_read_named = py.function(ioBufferedRead, .{
        .doc = "Read with a typed buffered reader and named arguments",
        .args = &.{ "reader", "max_len" },
    }),
    .io_buffered_read_options = py.function(ioBufferedReadOptions, .{
        .doc = "Read with a typed buffered reader and struct options",
        .args = &.{ "reader", "max_len" },
        .options_param = true,
    }),
    .io_buffered_read_varargs = py.function(ioBufferedReadVarargs, .{
        .doc = "Read with a typed buffered reader and *args capture",
        .args = &.{ "reader", "max_len", "*args" },
    }),
    .io_buffered_write_options = py.function(ioBufferedWriteOptions, .{
        .doc = "Write with a typed buffered writer and struct options",
        .args = &.{ "writer", "data" },
        .options_param = true,
    }),
    .io_optional_buffered_read = py.function(ioOptionalBufferedRead, .{
        .doc = "Read with an optional typed buffered reader",
        .args = &.{ "max_len", "reader" },
        .defaults = &.{py.default(null)},
    }),
    .io_buffered_write = py.function(
        ioBufferedWrite,
        .{ .doc = "Write with a typed buffered IO writer adapter" },
    ),
    .io_unbuffered_write = py.function(
        ioUnbufferedWrite,
        .{ .doc = "Write with a typed unbuffered IO writer adapter" },
    ),
    .io_buffered_write_flush = py.function(
        ioBufferedWriteFlush,
        .{ .doc = "Write with a typed buffered writer and explicit flush" },
    ),
    .io_buffered_write_deinit = py.function(
        ioBufferedWriteDeinit,
        .{ .doc = "Write with a typed buffered writer and explicit deinit" },
    ),
    .io_buffered_read_deinit = py.function(
        ioBufferedReadDeinit,
        .{ .doc = "Read with a typed buffered reader and explicit deinit" },
    ),
    .io_buffered_read_error = py.function(
        ioBufferedReadError,
        .{ .doc = "Read from a typed buffered reader then raise an error" },
    ),
    .io_buffered_write_error = py.function(
        ioBufferedWriteError,
        .{ .doc = "Write to a typed buffered writer then raise an error" },
    ),
    .io_copy_buffered = py.function(
        ioCopyBuffered,
        .{ .doc = "Copy a typed buffered reader into a typed buffered writer" },
    ),
    .io_custom_buffer_read = py.function(
        ioCustomBufferRead,
        .{ .doc = "Read using a manually constructed buffered reader with a custom buffer" },
    ),
    .io_frompy_reader = py.function(
        ioFromPyReader,
        .{ .doc = "Read using py.fromPy to build a buffered reader manually" },
    ),
    .io_interface_read = py.function(
        ioInterfaceRead,
        .{ .doc = "Read through the std.Io.Reader interface of a typed adapter" },
    ),
    .io_interface_write = py.function(
        ioInterfaceWrite,
        .{ .doc = "Write through the std.Io.Writer interface of a typed adapter" },
    ),
    .io_buffered_read_gil_roundtrip = py.function(
        ioBufferedReadGilRoundtrip,
        .{ .doc = "Release the GIL inside a typed reader binding, then read" },
    ),

    // List operations
    .list_len = py.function(listLen, .{ .doc = "Return length of list" }),
    .list_get = py.function(listGet, .{ .doc = "Get item from list by index" }),
    .list_sum = py.function(listSum, .{ .doc = "Sum a list of integers" }),
    .list_create = py.function(listCreate, .{ .doc = "Create a new list with given values" }),
    .list_append = py.function(listAppend, .{ .doc = "Append value to list and return it" }),
    .list_set = py.function(listSet, .{ .doc = "Set item in list by index" }),
    .list_owned_append = py.function(
        listOwnedAppend,
        .{ .doc = "Append an owned wrapper twice, reuse it, and release it" },
    ),
    .list_owned_set = py.function(
        listOwnedSet,
        .{ .doc = "Fill preallocated list slots with an owned wrapper and verify reuse" },
    ),
    .list_owned_set_error = py.function(
        listOwnedSetError,
        .{ .doc = "Out-of-range list set preserves the owned wrapper and list" },
    ),
    .list_set_owned_borrowed = py.function(
        listSetOwnedBorrowed,
        .{
            .doc = "Transfer a borrowed wrapper into a list slot with setOwned",
            .args = &.{ "lst", "index", "value" },
        },
    ),
    .list_set_owned_owned = py.function(
        listSetOwnedOwned,
        .{
            .doc = "Transfer an internally owned wrapper into a list slot with setOwned",
            .args = &.{ "lst", "index", "value" },
        },
    ),
    .list_set_owned_borrowed_bytes = py.function(
        listSetOwnedBorrowedBytes,
        .{
            .doc = "Transfer a borrowed bytes wrapper into a list slot with setOwned",
            .args = &.{ "lst", "index", "data" },
        },
    ),
    .list_set_owned_owned_bytes = py.function(
        listSetOwnedOwnedBytes,
        .{
            .doc = "Transfer an owned bytes wrapper into a list slot with setOwned",
            .args = &.{ "lst", "index", "data" },
        },
    ),
    .list_set_owned_int = py.function(
        listSetOwnedInt,
        .{
            .doc = "Set a list slot from a Zig integer with setOwned",
            .args = &.{ "lst", "index", "value" },
        },
    ),

    // Dict operations
    .dict_len = py.function(dictLen, .{ .doc = "Return length of dict" }),
    .dict_get = py.function(dictGet, .{ .doc = "Get item from dict by key" }),
    .dict_create = py.function(dictCreate, .{ .doc = "Create a new dict with one key-value pair" }),
    .dict_set = py.function(dictSet, .{ .doc = "Set item in dict by key" }),
    .dict_owned_set_item = py.function(
        dictOwnedSetItem,
        .{ .doc = "Set owned key/value wrappers and verify reuse" },
    ),
    .dict_keys = py.function(dictKeys, .{ .doc = "Return list of dict keys via iteration" }),

    // Tuple operations
    .tuple_len = py.function(tupleLen, .{ .doc = "Return length of tuple" }),
    .tuple_get = py.function(tupleGet, .{ .doc = "Get item from tuple by index" }),
    .tuple_create = py.function(tupleCreate, .{ .doc = "Create a tuple from values" }),
    .tuple_create_manual = py.function(tupleCreateManual, .{ .doc = "Create a tuple via Tuple.init/set" }),
    .tuple_owned_set = py.function(
        tupleOwnedSet,
        .{ .doc = "Fill tuple slots with an owned wrapper and verify reuse" },
    ),
    .tuple_set_owned_borrowed = py.function(
        tupleSetOwnedBorrowed,
        .{
            .doc = "Create a tuple slot from a borrowed wrapper with setOwned",
            .args = &.{ "value", "index" },
        },
    ),
    .tuple_set_owned_owned = py.function(
        tupleSetOwnedOwned,
        .{
            .doc = "Create a tuple slot from an internally owned wrapper with setOwned",
            .args = &.{"value"},
        },
    ),
    .tuple_set_owned_owned_error = py.function(
        tupleSetOwnedOwnedError,
        .{
            .doc = "Out-of-range tuple setOwned consumes the owned wrapper without leaking",
            .args = &.{"value"},
        },
    ),

    // Object operations
    .obj_call0 = py.function(objCall0, .{ .doc = "Call object with no args" }),
    .obj_call1 = py.function(objCall1, .{ .doc = "Call object with one arg" }),
    .obj_call2 = py.function(objCall2, .{ .doc = "Call object with two args" }),
    .obj_callkw0 = py.function(
        objCallKw0,
        .{ .doc = "Call object with empty positional and keyword arguments", .args = &.{"obj"} },
    ),
    .obj_callkw1 = py.function(
        objCallKw1,
        .{ .doc = "Call object with a keyword argument", .args = &.{ "obj", "value" } },
    ),
    .obj_callkw_mixed = py.function(
        objCallKwMixed,
        .{
            .doc = "Call object with one positional and one keyword argument",
            .args = &.{ "obj", "positional", "keyword" },
        },
    ),
    .obj_callkw_optional = py.function(
        objCallKwOptional,
        .{
            .doc = "Call object with a keyword struct containing optional null fields",
            .args = &.{ "obj", "required", "optional" },
        },
    ),
    .obj_callkw_dict = py.function(
        objCallKwDict,
        .{ .doc = "Call object with keyword arguments from a py.Dict", .args = &.{ "obj", "kwargs" } },
    ),
    .obj_callkw_object_kwargs = py.function(
        objCallKwObjectKwargs,
        .{ .doc = "Call object with keyword arguments from an Object holding a dict", .args = &.{ "obj", "kwargs" } },
    ),
    .obj_callkw_owned = py.function(
        objCallKwOwned,
        .{ .doc = "Pass an owned wrapper as positional and keyword argument twice", .args = &.{"obj"} },
    ),
    .obj_getattr = py.function(objGetattr, .{ .doc = "Get attribute from object" }),
    .obj_setattr = py.function(objSetattr, .{ .doc = "Set attribute on object" }),
    .obj_setattr_owned = py.function(
        objSetattrOwned,
        .{ .doc = "Set attribute with an owned wrapper without consuming it", .args = &.{"obj"} },
    ),
    .object_from_owned = py.function(
        objectFromOwned,
        .{ .doc = "Convert an owned wrapper with Object.from without consuming it" },
    ),

    // Ownership safety and consuming helpers
    .borrowed_item_incref = py.function(
        borrowedItemIncref,
        .{ .doc = "Borrow a list item and return an owned reference", .args = &.{ "lst", "index" } },
    ),
    .none_incref = py.function(
        noneIncref,
        .{ .doc = "Borrow Python None and return an owned reference" },
    ),
    .tuple_into_owned = py.function(
        tupleIntoOwned,
        .{ .doc = "Build an owned tuple holding value and return it via intoObject", .args = &.{"value"} },
    ),
    .tuple_into_borrowed = py.function(
        tupleIntoBorrowed,
        .{ .doc = "Borrow a tuple and return it via intoObject", .args = &.{"value"} },
    ),
    .list_into_owned = py.function(
        listIntoOwned,
        .{ .doc = "Build an owned list and return it via intoObject" },
    ),
    .dict_into_owned = py.function(
        dictIntoOwned,
        .{ .doc = "Build an owned dict and return it via intoObject" },
    ),
    .bytes_into_owned = py.function(
        bytesIntoOwned,
        .{ .doc = "Create bytes and return them via intoObject", .args = &.{"data"} },
    ),
    .bytes_into_borrowed = py.function(
        bytesIntoBorrowed,
        .{ .doc = "Borrow bytes and return them via intoObject", .args = &.{"data"} },
    ),
    .object_into_borrowed = py.function(
        objectIntoBorrowed,
        .{ .doc = "Borrow an object and return it via intoObject", .args = &.{"value"} },
    ),

    // Sequence, iterator, and mapping helpers
    .sequence_sum = py.function(
        sequenceSum,
        .{ .doc = "Materialize a sequence with PySequence_Fast and sum its items", .args = &.{"obj"} },
    ),
    .fast_sequence_len = py.function(
        fastSequenceLen,
        .{ .doc = "Return the length via Object.fastSequence", .args = &.{"obj"} },
    ),
    .sequence_get = py.function(
        sequenceGet,
        .{ .doc = "Get an owned item from a sequence", .args = &.{ "obj", "index" } },
    ),
    .iterator_collect = py.function(
        iteratorCollect,
        .{ .doc = "Collect items with Iterator.fromObject", .args = &.{"obj"} },
    ),
    .object_iter_collect = py.function(
        objectIterCollect,
        .{ .doc = "Collect items via Object.iter", .args = &.{"obj"} },
    ),
    .mapping_items = py.function(
        mappingItems,
        .{ .doc = "Return PyMapping_Items as a list", .args = &.{"obj"} },
    ),
    .object_send = py.function(
        objectSend,
        .{ .doc = "Step an iterator with Object.send/PyIter_Send", .args = &.{ "obj", "value" } },
    ),
    .async_generator_check = py.function(
        asyncGeneratorCheck,
        .{ .doc = "Return whether an object is an async generator", .args = &.{"obj"} },
    ),
    .async_generator_asend = py.function(
        asyncGeneratorAsend,
        .{ .doc = "Call asend on an async generator and return the awaitable", .args = &.{ "agen", "value" } },
    ),
    .async_generator_athrow = py.function(
        asyncGeneratorAthrow,
        .{ .doc = "Call athrow on an async generator and return the awaitable", .args = &.{ "agen", "exc" } },
    ),
    .async_generator_aclose = py.function(
        asyncGeneratorAclose,
        .{ .doc = "Call aclose on an async generator and return the awaitable", .args = &.{"agen"} },
    ),
    .async_generator_anext = py.function(
        asyncGeneratorAnext,
        .{ .doc = "Call __anext__ on an async generator and return the awaitable", .args = &.{"agen"} },
    ),
    .async_generator_aiter = py.function(
        asyncGeneratorAiter,
        .{ .doc = "Call __aiter__ on an async generator", .args = &.{"agen"} },
    ),
    .async_generator_roundtrip = py.function(
        asyncGeneratorRoundtrip,
        .{ .doc = "Accept and return an async generator", .args = &.{"agen"} },
    ),
    .schedule_soon = py.function(
        scheduleSoon,
        .{ .doc = "Schedule a callback on the running asyncio loop", .args = &.{"callback"} },
    ),
    .schedule_later = py.function(
        scheduleLater,
        .{
            .doc = "Schedule a delayed callback on the running asyncio loop",
            .args = &.{ "delay", "callback" },
        },
    ),
    .create_task = py.function(
        createTask,
        .{ .doc = "Create an asyncio Task on the running loop", .args = &.{"coro"} },
    ),
    .resolved_future = py.function(
        resolvedFuture,
        .{ .doc = "Create a resolved Future on the running loop", .args = &.{"value"} },
    ),
    .pending_future = py.function(pendingFuture, .{ .doc = "Create a pending Future on the running loop" }),
    .failed_future = py.function(
        failedFuture,
        .{ .doc = "Create a Future failed with ValueError on the running loop", .args = &.{"message"} },
    ),
    .obj_callmethod0 = py.function(objCallmethod0, .{ .doc = "Call method with no args" }),
    .obj_callmethod1 = py.function(objCallmethod1, .{ .doc = "Call method with one arg" }),
    .obj_callmethodkw0 = py.function(
        objCallMethodKw0,
        .{ .doc = "Call method with empty positional and keyword arguments", .args = &.{ "obj", "name" } },
    ),
    .obj_callmethodkw1 = py.function(
        objCallMethodKw1,
        .{ .doc = "Call method with a keyword argument", .args = &.{ "obj", "name", "value" } },
    ),
    .obj_callmethodkw_mixed = py.function(
        objCallMethodKwMixed,
        .{
            .doc = "Call method with one positional and one keyword argument",
            .args = &.{ "obj", "name", "positional", "keyword" },
        },
    ),
    .interned_name_echo = py.function(
        internedNameEcho,
        .{
            .doc = "Intern a name, return an owned reference, and release the handle",
            .args = &.{"name"},
        },
    ),
    .interned_name_into_object = py.function(
        internedNameIntoObject,
        .{
            .doc = "Intern a name and transfer the handle with intoObject",
            .args = &.{"name"},
        },
    ),
    .interned_name_churn = py.function(
        internedNameChurn,
        .{
            .doc = "Initialize and deinitialize an interned name repeatedly",
            .args = &.{ "name", "iterations" },
        },
    ),
    .interned_name_optional_churn = py.function(
        internedNameOptionalChurn,
        .{
            .doc = "Initialize, visit, and clear an optional interned name repeatedly",
            .args = &.{ "name", "iterations" },
        },
    ),
    .obj_callmethodobj0 = py.function(
        objCallMethodObj0,
        .{
            .doc = "Call a method via callMethodObj with no arguments",
            .args = &.{ "obj", "name" },
        },
    ),
    .obj_callmethodobj1 = py.function(
        objCallMethodObj1,
        .{
            .doc = "Call a method via callMethodObj with one argument",
            .args = &.{ "obj", "name", "arg" },
        },
    ),
    .obj_callmethodobj2 = py.function(
        objCallMethodObj2,
        .{
            .doc = "Call a method via callMethodObj with two arguments",
            .args = &.{ "obj", "name", "arg1", "arg2" },
        },
    ),
    .obj_callmethodobj_noargs = py.function(
        objCallMethodObjNoArgs,
        .{
            .doc = "Call a method via callMethodObjNoArgs",
            .args = &.{ "obj", "name" },
        },
    ),
    .obj_callmethodobj_onearg = py.function(
        objCallMethodObjOneArg,
        .{
            .doc = "Call a method via callMethodObjOneArg with a wrapper argument",
            .args = &.{ "obj", "name", "arg" },
        },
    ),
    .obj_callmethodobj_onearg_int = py.function(
        objCallMethodObjOneArgInt,
        .{
            .doc = "Call a method via callMethodObjOneArg with a converted integer",
            .args = &.{ "obj", "name", "value" },
        },
    ),
    .obj_callmethodobj_named = py.function(
        objCallMethodObjNamed,
        .{
            .doc = "Call a method via callMethodObjNoArgs with a borrowed name object",
            .args = &.{ "obj", "name" },
        },
    ),
    .obj_callmethodobj_named_owned = py.function(
        objCallMethodObjNamedOwned,
        .{
            .doc = "Reuse an owned name object across callMethodObj helpers",
            .args = &.{ "obj", "name" },
        },
    ),
    .bench_call_method = py.function(
        benchCallMethod,
        .{
            .doc = "Benchmark string vs interned no-argument method calls",
            .args = &.{ "obj", "name", "iterations", "interned" },
        },
    ),
    .bench_call_method_one_arg = py.function(
        benchCallMethodOneArg,
        .{
            .doc = "Benchmark string vs interned one-argument method calls",
            .args = &.{ "obj", "name", "arg", "iterations", "interned" },
        },
    ),
    .obj_is_callable = py.function(objIsCallable, .{ .doc = "Check if object is callable" }),
    .obj_is_none = py.function(objIsNone, .{ .doc = "Check if object is None" }),
    .obj_repr = py.function(objRepr, .{ .doc = "Return repr(obj) via Object.repr", .args = &.{"obj"} }),
    .obj_equals = py.function(
        objEquals,
        .{ .doc = "Compare objects via Object.equals", .args = &.{ "a", "b" } },
    ),
    .get_not_implemented = py.function(
        getNotImplemented,
        .{ .doc = "Return Python NotImplemented via py.notImplemented" },
    ),

    // Type checking
    .is_unicode = py.function(isUnicode, .{ .doc = "Check if object is unicode string" }),
    .is_bytes = py.function(isBytes, .{ .doc = "Check if object is bytes" }),
    .is_bool = py.function(isBool, .{ .doc = "Check if object is bool" }),
    .is_int = py.function(isInt, .{ .doc = "Check if object is int" }),
    .is_float = py.function(isFloat, .{ .doc = "Check if object is float" }),
    .is_list = py.function(isList, .{ .doc = "Check if object is list" }),
    .is_tuple = py.function(isTuple, .{ .doc = "Check if object is tuple" }),
    .is_dict = py.function(isDict, .{ .doc = "Check if object is dict" }),
    .is_dataclass = py.function(isDataclass, .{ .doc = "Check if object is a dataclass" }),

    // Per-interpreter cached module APIs and subinterpreter capability
    .cached_builtins_name = py.function(cachedBuiltinsName, .{
        .doc = "Return the cached builtins module name for this interpreter",
    }),
    .cached_builtins_has_len = py.function(cachedBuiltinsHasLen, .{
        .doc = "Check whether the cached builtins module exposes len",
    }),
    .cached_typing_name = py.function(cachedTypingName, .{
        .doc = "Return the cached typing module name for this interpreter",
    }),
    .cached_typing_has_any = py.function(cachedTypingHasAny, .{
        .doc = "Check whether the cached typing module exposes Any",
    }),
    .cached_dataclasses_name = py.function(cachedDataclassesName, .{
        .doc = "Return the cached dataclasses module name for this interpreter",
    }),
    .cached_none_type_name = py.function(cachedNoneTypeName, .{
        .doc = "Return the cached type(None) name for this interpreter",
    }),
    .cached_unwrap_optional_name = py.function(cachedUnwrapOptionalName, .{
        .doc = "Return the inner type name of Optional[T] using cached typing/NoneType",
    }),
    .multiple_interpreters_slot = py.function(multipleInterpretersSlot, .{
        .doc = "Return whether this build emits Py_mod_multiple_interpreters",
    }),
    .obj_is_instance = py.function(
        objIsInstance,
        .{ .doc = "Check Object.isInstance against a runtime Python type", .args = &.{ "obj", "py_type" } },
    ),

    // Error handling - each exception type
    .raise_type_error = py.function(raiseTypeError, .{ .doc = "Raise TypeError" }),
    .raise_value_error = py.function(raiseValueError, .{ .doc = "Raise ValueError" }),
    .raise_runtime_error = py.function(raiseRuntimeError, .{ .doc = "Raise RuntimeError" }),
    .raise_zero_division = py.function(raiseZeroDivision, .{ .doc = "Raise ZeroDivisionError" }),
    .raise_overflow_error = py.function(raiseOverflowError, .{ .doc = "Raise OverflowError" }),
    .raise_attribute_error = py.function(raiseAttributeError, .{ .doc = "Raise AttributeError" }),
    .raise_index_error = py.function(raiseIndexError, .{ .doc = "Raise IndexError" }),
    .raise_key_error = py.function(raiseKeyError, .{ .doc = "Raise KeyError" }),
    .raise_memory_error = py.function(raiseMemoryError, .{ .doc = "Raise MemoryError" }),
    .raise_base_exception = py.function(raiseBaseException, .{ .doc = "Raise BaseException" }),
    .raise_exception = py.function(raiseException, .{ .doc = "Raise Exception" }),
    .raise_keyboard_interrupt = py.function(raiseKeyboardInterrupt, .{ .doc = "Raise KeyboardInterrupt" }),
    .raise_stop_async_iteration = py.function(
        raiseStopAsyncIteration,
        .{ .doc = "Raise StopAsyncIteration" },
    ),
    .raise_stop_iteration_value = py.function(
        raiseStopIterationValue,
        .{ .doc = "Raise StopIteration with a final value", .args = &.{"value"} },
    ),
    .raise_my_error = py.function(raiseMyError, .{ .doc = "Raise custom MyError", .args = &.{"msg"} }),
    .raise_my_error_instance = py.function(
        raiseMyErrorInstance,
        .{ .doc = "Raise custom MyError instance with attributes", .args = &.{ "msg", "code" } },
    ),
    .my_error_type = py.function(myErrorType, .{ .doc = "Return the registered MyError type" }),
    .raise_unregistered_error = py.function(raiseUnregisteredError, .{ .doc = "Raise an unregistered exception" }),
    .new_unregistered_error = py.function(newUnregisteredError, .{ .doc = "Create an unregistered exception" }),
    .unregistered_error_type = py.function(unregisteredErrorType, .{ .doc = "Get an unregistered exception type" }),
    .divide = py.function(divide, .{ .doc = "Divide two floats, raises ZeroDivisionError if b=0" }),
    .raise_mapped = py.function(raiseMapped, .{ .doc = "Test error mapping" }),
    .raise_dynamic_slice = py.function(raiseDynamicSlice, .{
        .doc = "Raise ValueError from a non-NUL-terminated dynamic slice",
        .args = &.{"msg"},
    }),
    .raise_set_error_dynamic = py.function(raiseSetErrorDynamic, .{
        .doc = "Raise RuntimeError via py.setError with a dynamic slice",
        .args = &.{"msg"},
    }),
    .raise_fmt = py.function(raiseFormatted, .{
        .doc = "Raise ValueError with a formatted message",
        .args = &.{ "value", "name" },
    }),
    .raise_my_error_dynamic = py.function(raiseMyErrorDynamic, .{
        .doc = "Raise MyError from a non-NUL-terminated dynamic slice",
        .args = &.{"msg"},
    }),
    .raise_my_error_fmt = py.function(raiseMyErrorFmt, .{
        .doc = "Raise MyError with a formatted message",
        .args = &.{ "msg", "code" },
    }),
    .clear_error_after_raise = py.function(
        clearErrorAfterRaise,
        .{ .doc = "Raise, clear with py.clearError, and report whether an error remains" },
    ),
    .saved_error_restores_original = py.function(
        savedErrorRestoresOriginal,
        .{ .doc = "Save a pending error, let cleanup fail, and restore the original" },
    ),
    .saved_error_no_pending = py.function(
        savedErrorNoPending,
        .{ .doc = "Save and restore when no error is pending" },
    ),
    .saved_error_no_pending_explicit = py.function(
        savedErrorNoPendingExplicit,
        .{ .doc = "Explicitly restore a saved error when none was pending" },
    ),
    .new_stop_async_iteration = py.function(
        newStopAsyncIteration,
        .{ .doc = "Construct a StopAsyncIteration via py.newException" },
    ),
    .new_value_error = py.function(
        newValueError,
        .{ .doc = "Construct a ValueError with args via py.newException", .args = &.{ "msg", "code" } },
    ),
    .raise_new_value_error = py.function(
        raiseNewValueError,
        .{ .doc = "Raise a ValueError built via py.newException", .args = &.{ "msg", "code" } },
    ),
    .get_del_count = py.function(getDelCount, .{ .doc = "Return __del__ call count" }),
    .reset_del_count = py.function(resetDelCount, .{ .doc = "Reset __del__ call count" }),

    // Class wrapper checks
    .baseadder_expect = py.function(
        baseadderExpect,
        .{ .doc = "Check BaseAdder.fromPy on object", .args = &.{"obj"} },
    ),
    .baseadder_expect_exact = py.function(
        baseadderExpectExact,
        .{ .doc = "Check BaseAdder.fromPyExact on object", .args = &.{"obj"} },
    ),
    .payloadbox_expect = py.function(
        payloadboxExpect,
        .{ .doc = "Check PayloadBox.fromPy on object", .args = &.{"obj"} },
    ),
    .payloadbox_payload_from = py.function(
        payloadboxPayloadFrom,
        .{ .doc = "Return payload value via PayloadBox.payloadFrom", .args = &.{"obj"} },
    ),
    .baseadder_is_instance = py.function(
        baseadderIsInstance,
        .{ .doc = "Check BaseAdder.isInstance on an object", .args = &.{"obj"} },
    ),
    .payloadbox_is_instance = py.function(
        payloadboxIsInstance,
        .{ .doc = "Check PayloadBox.isInstance on an object", .args = &.{"obj"} },
    ),
    .payloadbox_payload_from_or_null = py.function(
        payloadboxPayloadFromOrNull,
        .{ .doc = "Return payload value via PayloadBox.payloadFromOrNull, or None", .args = &.{"obj"} },
    ),

    // Python interop
    .import_math_pi = py.function(importMathPi, .{ .doc = "Import math.pi" }),
    .call_upper = py.function(callUpper, .{ .doc = "Call .upper() on a string" }),
    .make_uuid_from_bytes = py.function(
        makeUuidFromBytes,
        .{ .doc = "Construct uuid.UUID with a bytes keyword argument", .args = &.{"data"} },
    ),
    .make_datetime_with_tzinfo = py.function(
        makeDatetimeWithTzinfo,
        .{
            .doc = "Construct datetime.datetime with a tzinfo keyword argument",
            .args = &.{ "year", "month", "day", "tzinfo" },
        },
    ),

    // GIL release and signal checks
    .gil_sleep_ms = py.function(gilSleepMs, .{ .doc = "Sleep with the GIL released" }),
    .gil_probe_mark = py.function(gilProbeMark, .{ .doc = "Mark the GIL release probe as hit" }),
    .gil_release_probe = py.function(gilReleaseProbe, .{ .doc = "Release the GIL, sleep, and check if probe ran" }),
    .gil_restore_then_deinit = py.function(
        gilRestoreThenDeinit,
        .{ .doc = "Restore the GIL explicitly then run the deferred guard deinit" },
    ),
    .check_signals = py.function(checkSignals, .{ .doc = "Check for pending Python signals" }),
    .check_signals_catches_interrupt = py.function(
        checkSignalsCatchesInterrupt,
        .{ .doc = "Set a pending interrupt, check signals, clear the error, and report whether it fired" },
    ),
    .check_signals_propagates_interrupt = py.function(
        checkSignalsPropagatesInterrupt,
        .{ .doc = "Set a pending interrupt and let checkSignals propagate KeyboardInterrupt" },
    ),

    // Payload lifecycle hooks
    .get_lifecycle_init_count = py.function(getLifecycleInitCount, .{ .doc = "Return payload init call count" }),
    .get_lifecycle_deinit_count = py.function(
        getLifecycleDeinitCount,
        .{ .doc = "Return payload deinit call count" },
    ),
    .reset_lifecycle_counts = py.function(resetLifecycleCounts, .{ .doc = "Reset payload lifecycle counters" }),
    .make_lifecycle_new = py.function(makeLifecycleNew, .{ .doc = "Create a LifecycleBox via Class.new" }),
    .make_lifecycle_with_payload = py.function(
        makeLifecycleWithPayload,
        .{ .doc = "Create a LifecycleBox via newWithPayload", .args = &.{"value"} },
    ),

    // Payload GC hooks
    .get_gc_init_count = py.function(getGcInitCount, .{ .doc = "Return GC payload init call count" }),
    .get_gc_clear_count = py.function(getGcClearCount, .{ .doc = "Return GC payload clear call count" }),
    .get_gc_deinit_count = py.function(getGcDeinitCount, .{ .doc = "Return GC payload deinit call count" }),
    .reset_gc_counts = py.function(resetGcCounts, .{ .doc = "Reset GC payload counters" }),
    .get_visitor_gc_init_count = py.function(
        getVisitorGcInitCount,
        .{ .doc = "Return Visitor<bool> GC payload init call count" },
    ),
    .get_visitor_gc_traverse_count = py.function(
        getVisitorGcTraverseCount,
        .{ .doc = "Return Visitor<bool> GC payload traverse call count" },
    ),
    .get_visitor_gc_clear_count = py.function(
        getVisitorGcClearCount,
        .{ .doc = "Return Visitor<bool> GC payload clear call count" },
    ),
    .get_visitor_gc_deinit_count = py.function(
        getVisitorGcDeinitCount,
        .{ .doc = "Return Visitor<bool> GC payload deinit call count" },
    ),
    .reset_visitor_gc_counts = py.function(
        resetVisitorGcCounts,
        .{ .doc = "Reset Visitor<bool> GC payload counters" },
    ),
    .get_visitor_err_init_count = py.function(
        getVisitorErrInitCount,
        .{ .doc = "Return Visitor error-hook GC payload init call count" },
    ),
    .get_visitor_err_traverse_count = py.function(
        getVisitorErrTraverseCount,
        .{ .doc = "Return Visitor error-hook GC payload traverse call count" },
    ),
    .get_visitor_err_clear_count = py.function(
        getVisitorErrClearCount,
        .{ .doc = "Return Visitor error-hook GC payload clear call count" },
    ),
    .get_visitor_err_deinit_count = py.function(
        getVisitorErrDeinitCount,
        .{ .doc = "Return Visitor error-hook GC payload deinit call count" },
    ),
    .reset_visitor_err_counts = py.function(
        resetVisitorErrCounts,
        .{ .doc = "Reset Visitor error-hook GC payload counters" },
    ),
    .get_newpayload_deinit_count = py.function(
        getNewPayloadDeinitCount,
        .{ .doc = "Return custom __new__ payload deinit call count" },
    ),
    .reset_newpayload_counts = py.function(resetNewPayloadCounts, .{ .doc = "Reset custom __new__ payload counters" }),
    .clear_optional_check = py.function(
        clearOptionalCheck,
        .{ .doc = "Exercise py.clearOptional on object, list, and bytes optionals" },
    ),
    .get_direct_del_count = py.function(getDirectDelCount, .{ .doc = "Return direct payload __del__ count" }),
    .reset_direct_del_count = py.function(resetDirectDelCount, .{ .doc = "Reset direct payload __del__ count" }),

    // Buffer protocol
    .buffer_with_flags = py.function(
        bufferWithFlags,
        .{ .doc = "Request a buffer with explicit flags and return its length", .args = &.{ "obj", "flags" } },
    ),
    .buffer_describe = py.function(
        bufferDescribe,
        .{ .doc = "Request a buffer with flags and describe its metadata", .args = &.{ "obj", "flags" } },
    ),
    .get_buffer_deinit_count = py.function(getBufferDeinitCount, .{ .doc = "Return buffer payload deinit count" }),
    .reset_buffer_counts = py.function(resetBufferCounts, .{ .doc = "Reset buffer payload counters" }),

    // No-dict classes
    .make_nodict_new = py.function(makeNoDictNew, .{ .doc = "Create a NoDictBox via Class.new" }),
    .make_nodict_with_payload = py.function(
        makeNoDictWithPayload,
        .{ .doc = "Create a NoDictBox via newWithPayload", .args = &.{"value"} },
    ),
    .nodict_payload_from = py.function(
        nodictPayloadFrom,
        .{ .doc = "Read NoDictBox payload via Class.payloadFrom", .args = &.{"obj"} },
    ),
    .nodict_payload_from_or_null = py.function(
        nodictPayloadFromOrNull,
        .{ .doc = "Read NoDictBox payload via Class.payloadFromOrNull, or None", .args = &.{"obj"} },
    ),
    .get_nodict_init_count = py.function(getNodictInitCount, .{ .doc = "Return no-dict payload init count" }),
    .get_nodict_deinit_count = py.function(getNodictDeinitCount, .{ .doc = "Return no-dict payload deinit count" }),
    .get_nodict_clear_count = py.function(getNodictClearCount, .{ .doc = "Return no-dict payload clear count" }),
    .reset_nodict_counts = py.function(resetNodictCounts, .{ .doc = "Reset no-dict payload counters" }),
    .get_nodict_plain_deinit_count = py.function(
        getNodictPlainDeinitCount,
        .{ .doc = "Return plain no-dict payload deinit count" },
    ),
    .reset_nodict_plain_counts = py.function(resetNodictPlainCounts, .{ .doc = "Reset plain no-dict counters" }),

    // Python memory allocators
    .allocator_container_sum = py.function(
        allocatorContainerSum,
        .{ .doc = "Use each Python allocator with Zig ArrayList containers" },
    ),
    .allocator_alignment_check = py.function(
        allocatorAlignmentCheck,
        .{ .doc = "Exercise aligned alloc/realloc/resize/free on each Python allocator" },
    ),
    .allocator_oom_check = py.function(
        allocatorOomCheck,
        .{ .doc = "Verify huge allocations return error.OutOfMemory on each Python allocator" },
    ),
    .allocator_raw_without_gil = py.function(
        allocatorRawWithoutGil,
        .{ .doc = "Use the raw Python allocator with the GIL released" },
    ),

    // Set, frozenset, and bytearray wrappers
    .is_set = py.function(isSet, .{ .doc = "Check if object is a set" }),
    .is_frozenset = py.function(isFrozenSet, .{ .doc = "Check if object is a frozenset" }),
    .is_bytearray = py.function(isByteArray, .{ .doc = "Check if object is a bytearray" }),
    .set_len = py.function(setLen, .{ .doc = "Return length of a set" }),
    .set_contains = py.function(setContains, .{ .doc = "Check set membership" }),
    .set_add = py.function(setAdd, .{ .doc = "Add a key to a set" }),
    .set_discard = py.function(setDiscard, .{ .doc = "Discard a key from a set" }),
    .set_clear = py.function(setClear, .{ .doc = "Clear a set" }),
    .set_create = py.function(setCreate, .{ .doc = "Create a set from three integers" }),
    .set_owned_add = py.function(setOwnedAdd, .{ .doc = "Add an owned wrapper twice and verify reuse" }),
    .set_iter_collect = py.function(setIterCollect, .{ .doc = "Collect set items via Set.iter" }),
    .set_to_slice_sum = py.function(setToSliceSum, .{ .doc = "Sum set items via Set.toSlice" }),
    .set_to_object_ref = py.function(setToObjectRef, .{ .doc = "Return an owned Object sharing an input set" }),
    .set_into_borrowed = py.function(setIntoBorrowed, .{ .doc = "Borrow a set and return it via intoObject" }),
    .frozenset_len = py.function(frozensetLen, .{ .doc = "Return length of a frozenset" }),
    .frozenset_contains = py.function(frozensetContains, .{ .doc = "Check frozenset membership" }),
    .frozenset_create = py.function(frozensetCreate, .{ .doc = "Create a frozenset from three integers" }),
    .frozenset_mixed = py.function(frozensetMixed, .{ .doc = "Create a frozenset from a mixed tuple literal" }),
    .frozenset_iter_collect = py.function(
        frozensetIterCollect,
        .{ .doc = "Collect frozenset items via FrozenSet.iter" },
    ),
    .frozenset_to_slice_sum = py.function(frozensetToSliceSum, .{ .doc = "Sum frozenset items via FrozenSet.toSlice" }),
    .frozenset_into_owned = py.function(
        frozensetIntoOwned,
        .{ .doc = "Build an owned frozenset and return it via intoObject" },
    ),
    .frozenset_to_object_ref = py.function(
        frozensetToObjectRef,
        .{ .doc = "Return an owned Object sharing an input frozenset" },
    ),
    .bytearray_create = py.function(byteArrayCreate, .{ .doc = "Create a bytearray from a string" }),
    .bytearray_from_object = py.function(
        byteArrayFromObject,
        .{ .doc = "Copy a bytes-like object into an owned bytearray" },
    ),
    .bytearray_len = py.function(byteArrayLen, .{ .doc = "Return bytearray length" }),
    .bytearray_sum = py.function(byteArraySum, .{ .doc = "Sum bytearray bytes" }),
    .bytearray_mutate = py.function(byteArrayMutate, .{ .doc = "Mutate one byte of a bytearray" }),
    .bytearray_resize = py.function(byteArrayResize, .{ .doc = "Resize a bytearray" }),
    .bytearray_append = py.function(byteArrayAppend, .{ .doc = "Append bytes to a bytearray" }),
    .bytearray_self_append = py.function(
        byteArraySelfAppend,
        .{ .doc = "Append a bytearray to itself" },
    ),
    .bytearray_clear = py.function(byteArrayClear, .{ .doc = "Clear a bytearray" }),
    .bytearray_iter_collect = py.function(
        byteArrayIterCollect,
        .{ .doc = "Collect bytearray items via ByteArray.iter" },
    ),
    .bytearray_into_owned = py.function(
        byteArrayIntoOwned,
        .{ .doc = "Create a bytearray and return it via intoObject" },
    ),
    .bytearray_to_object_ref = py.function(
        byteArrayToObjectRef,
        .{ .doc = "Return an owned Object sharing an input bytearray" },
    ),

    // Tuple, array, slice, and struct conversions
    .tuple_literal = py.function(tupleLiteral, .{ .doc = "Build a tuple from a mixed literal" }),
    .tuple_transform = py.function(tupleTransform, .{ .doc = "Transform a Zig tuple argument" }),
    .tuple_nested_sum = py.function(tupleNestedSum, .{ .doc = "Sum nested Zig tuple fields" }),
    .tuple_objects = py.function(tupleObjects, .{ .doc = "Round-trip object references in a Zig tuple" }),
    .array_objects = py.function(arrayObjects, .{ .doc = "Round-trip object references in a fixed array" }),
    .array_sum = py.function(arraySum, .{ .doc = "Sum four integers from a fixed array" }),
    .array_reverse = py.function(arrayReverse, .{ .doc = "Reverse a fixed array and return a list" }),
    .array_matrix_sum = py.function(arrayMatrixSum, .{ .doc = "Sum a 2x2 matrix of fixed arrays" }),
    .array_make = py.function(arrayMake, .{ .doc = "Return a fixed array as a list" }),
    .array_strings = py.function(arrayStrings, .{ .doc = "Round-trip a fixed array of strings" }),
    .slice_return_const = py.function(sliceReturnConst, .{ .doc = "Return a const slice as a list" }),
    .slice_return_mutable = py.function(sliceReturnMutable, .{ .doc = "Return a mutable slice as a list" }),
    .slice_from_py_sum = py.function(sliceFromPySum, .{ .doc = "Sum a Python sequence via fromPyAlloc" }),
    .slice_from_py_double = py.function(sliceFromPyDouble, .{ .doc = "Double a Python sequence via fromPyAlloc" }),
    .byte_slice_copy_upper = py.function(
        byteSliceCopyUpper,
        .{ .doc = "Copy str or bytes-like input with fromPyAlloc and uppercase it" },
    ),
    .sentinel_byte_copy_len = py.function(
        sentinelByteCopyLen,
        .{ .doc = "Copy str or bytes-like input into a sentinel slice" },
    ),
    .point_echo = py.function(pointEcho, .{ .doc = "Round-trip a struct as a dict" }),
    .point_sum = py.function(pointSum, .{ .doc = "Sum struct fields from a dict" }),
    .config_echo = py.function(configEcho, .{ .doc = "Round-trip a nested struct with defaults as a dict" }),
    .slice_struct_return = py.function(sliceStructReturn, .{ .doc = "Return a struct containing a slice field" }),
    .point_object = py.function(pointObject, .{ .doc = "Build an Object from a struct via Object.from" }),
    .dict_to_point_sum = py.function(dictToPointSum, .{ .doc = "Convert a dict with Object.as and sum fields" }),

    // Per-module state and cleanup hooks
    .state_add = py.function(moduleStateAdd, .{
        .doc = "Add to the per-module state counter",
        .args = &.{"delta"},
        .module_state = true,
    }),
    .state_get_count = py.function(moduleStateGetCount, .{
        .doc = "Return the per-module state counter",
        .module_state = true,
    }),
    .state_set_cache = py.function(moduleStateSetCache, .{
        .doc = "Store an owned Python reference in module state",
        .args = &.{"value"},
        .module_state = true,
    }),
    .state_get_cache = py.function(moduleStateGetCache, .{
        .doc = "Return the cached Python reference or None",
        .module_state = true,
    }),
    .state_init_name_len = py.function(moduleStateInitNameLen, .{
        .doc = "Return the module name length observed by state init",
        .module_state = true,
    }),
    .state_hook_flags = py.function(moduleStateHookFlags, .{
        .doc = "Return bit flags for configured state traverse/clear/free hooks",
        .module_state = true,
    }),
    .module_state_hook_counts = py.function(moduleStateHookCounts, .{
        .doc = "Return module state (init, traverse, clear, deinit) hook counts",
    }),
    .state_from_module = py.function(moduleStateFromModule, .{
        .doc = "Read the state counter through py.moduleState(module)",
        .args = &.{"module"},
    }),
    .module_state_fail_next_init = py.function(moduleStateFailNextInit, .{
        .doc = "Make the next module state init fail with partial state",
    }),

    // Opt-in byte-slice conversions and recursive fromPyAlloc
    .identity_binary = py.function(identityBinary, .{
        .doc = "Return a byte slice unchanged using the opt-in bytes mapping",
        .bytes = true,
    }),
    .binary_optional_echo = py.function(binaryOptionalEcho, .{
        .doc = "Echo an optional sentinel byte slice using the opt-in bytes mapping",
        .bytes = true,
    }),
    .binary_tuple_echo = py.function(binaryTupleEcho, .{
        .doc = "Round-trip a tuple of byte slices using the opt-in bytes mapping",
        .bytes = true,
    }),
    .binary_array_echo = py.function(binaryArrayEcho, .{
        .doc = "Reverse a fixed array of byte slices using the opt-in bytes mapping",
        .bytes = true,
    }),
    .binary_struct_echo = py.function(binaryStructEcho, .{
        .doc = "Round-trip a nested struct with byte-slice fields using the opt-in bytes mapping",
        .bytes = true,
    }),
    .binary_default = py.function(binaryDefault, .{
        .doc = "Return a byte-slice default value using the opt-in bytes mapping",
        .args = &.{"data"},
        .defaults = &.{py.default("fallback")},
        .bytes = true,
    }),
    .binary_explicit_default = py.function(binaryExplicitDefault, .{
        .doc = "Return an explicit bytes-literal default using the opt-in bytes mapping",
        .args = &.{"data"},
        .defaults = &.{py.defaultBytes("explicit\x00\xff")},
        .bytes = true,
    }),
    .binary_options_echo = py.function(binaryOptionsEcho, .{
        .doc = "Round-trip options fields with the opt-in bytes mapping",
        .options_param = true,
        .bytes = true,
    }),
    .bytes_helper_from_py = py.function(bytesHelperFromPy, .{
        .doc = "Convert Python bytes through py.fromPyBytes",
    }),
    .bytes_helper_to_py = py.function(bytesHelperToPy, .{
        .doc = "Round-trip Python bytes through py.fromPyBytes and py.toPyBytes",
    }),
    .bytes_helper_alloc = py.function(bytesHelperAlloc, .{
        .doc = "Copy Python bytes through py.fromPyAllocBytes and py.toPyBytes",
    }),
    .bytes_helper_alloc_struct = py.function(bytesHelperAllocStruct, .{
        .doc = "Copy nested bytes struct fields through py.fromPyAllocBytes and py.toPyBytes",
    }),
    .recursive_alloc_slice_sum = py.function(recursiveAllocSliceSum, .{
        .doc = "Sum a list of lists via recursive py.fromPyAlloc",
    }),
    .recursive_alloc_pair_echo = py.function(recursiveAllocPairEcho, .{
        .doc = "Round-trip a tuple containing a slice via py.fromPyAlloc",
    }),
    .recursive_alloc_config_echo = py.function(recursiveAllocConfigEcho, .{
        .doc = "Round-trip a nested struct containing slices, arrays, and tuples via py.fromPyAlloc",
    }),
}).withAttrs(.{
    .VERSION = module_version,
    .DEFAULT_SIZE = default_size,
    .ENABLED = enabled,
    .OPTIONAL = optional_name,
    .PI = pi,
}).withTypes(.{
    .BaseAdder = BaseAdder,
    .Adder = Adder,
    .Counter = Counter,
    .PayloadBox = PayloadBox,
    .MethodKinds = MethodKinds,
    .CallableAdder = CallableAdder,
    .DunderBasics = DunderBasics,
    .SubscriptBox = SubscriptBox,
    .ComparePoint = ComparePoint,
    .NumberBox = NumberBox,
    .ContextLock = ContextLock,
    .IterCounter = IterCounter,
    .AwaitableValue = AwaitableValue,
    .AsyncCounter = AsyncCounter,
    .SendAwaitable = SendAwaitable,
    .SendEcho = SendEcho,
    .SendOptionalEcho = SendOptionalEcho,
    .ContainsBox = ContainsBox,
    .InitBox = InitBox,
    .AttrAccessBox = AttrAccessBox,
    .AttrSetBox = AttrSetBox,
    .DescriptorBox = DescriptorBox,
    .NewBox = NewBox,
    .DelBox = DelBox,
    .PropertyBox = PropertyBox,
    .StubPrecisionBox = StubPrecisionBox,
    .LifecycleBox = LifecycleBox,
    .GcBox = GcBox,
    .VisitorGcBox = VisitorGcBox,
    .VisitorErrBox = VisitorErrBox,
    .IntBox = IntBox,
    .NewPayloadBox = NewPayloadBox,
    .DefaultsBox = DefaultsBox,
    .DefaultsNewBox = DefaultsNewBox,
    .DefaultsCallable = DefaultsCallable,
    .VariadicBox = VariadicBox,
    .VariadicNewBox = VariadicNewBox,
    .OptionsBox = OptionsBox,
    .OptionsNewBox = OptionsNewBox,
    .OptionsCallable = OptionsCallable,
    .OptionsPosBox = OptionsPosBox,
    .OptionsPosNewBox = OptionsPosNewBox,
    .NullableCompare = NullableCompare,
    .DirectPayload = DirectPayload,
    .NoPayloadReceiver = NoPayloadReceiver,
    .BufferBytes = BufferBytes,
    .NoDictBuffer = NoDictBuffer,
    .BufferMatrix = BufferMatrix,
    .NoDictBox = NoDictBox,
    .DictBox = DictBox,
    .NoDictPlain = NoDictPlain,
    .BinaryDunder = BinaryDunder,
    .BinaryPropertyBox = BinaryPropertyBox,
}).withExceptions(.{
    .MyError = my_error,
    .QualifiedError = qualified_error,
}).withSubmodules(.{
    .sub = py.submodule("Child test module.", .{
        .sub_add = py.function(subAdd, .{
            .doc = "Add two integers in a child module",
            .args = &.{ "a", "b" },
        }),
        .sub_raise_error = py.function(subRaiseError, .{
            .doc = "Raise the child module's custom exception",
            .args = &.{"message"},
        }),
        .sub_error_type = py.function(subErrorType, .{ .doc = "Return the child exception type" }),
    }).withAttrs(.{
        .SUB_VERSION = sub_module_version,
        .SUB_COUNT = sub_module_count,
    }).withTypes(.{
        .SubBox = SubBox,
        .SubAdder = SubAdder,
    }).withExceptions(.{
        .SubError = sub_error,
    }).withSubmodules(.{
        .deep = py.submodule("Deep child module.", .{
            .deep_ping = py.function(deepPing, .{ .doc = "Return a ping from the deep module" }),
        }).withAttrs(.{
            .DEEP_VERSION = deep_module_version,
        }).withTypes(.{
            .DeepBox = DeepBox,
        }).withExceptions(.{
            .DeepError = deep_error,
        }).withSubmodules(.{
            .leaf = py.submodule("Leaf child module.", .{
                .leaf_value = py.function(leafValue, .{ .doc = "Return the leaf module value" }),
            }).withAttrs(.{
                .LEAF_TAG = leaf_tag,
            }),
        }),
    }),
    .extra = py.submodule("Sibling child module.", .{
        .extra_id = py.function(extraId, .{ .doc = "Return the sibling module id" }),
    }).withAttrs(.{
        .EXTRA_TAG = extra_tag,
    }),
    .lazy_sub = py.submodule("Lazy child module.", .{
        .lazy_add = py.function(lazyAdd, .{
            .doc = "Add two integers in a lazy child module",
            .args = &.{ "a", "b" },
        }),
        .lazy_raise_error = py.function(lazyRaiseError, .{
            .doc = "Raise the lazy child module's custom exception",
            .args = &.{"message"},
        }),
        .lazy_error_type = py.function(lazyErrorType, .{ .doc = "Return the lazy child exception type" }),
    }).withAttrs(.{
        .LAZY_VERSION = lazy_module_version,
        .LAZY_COUNT = lazy_module_count,
    }).withTypes(.{
        .LazyAdder = LazyAdder,
        .LazyBox = LazyBox,
    }).withExceptions(.{
        .LazyError = lazy_error,
    }).withSubmodules(.{
        .deep = py.submodule("Lazy deep child module.", .{
            .lazy_deep_ping = py.function(lazyDeepPing, .{ .doc = "Return a ping from the lazy deep module" }),
        }).withAttrs(.{
            .LAZY_DEEP_TAG = lazy_deep_tag,
        }),
        .nested_lazy = py.submodule("Nested lazy child module.", .{
            .nested_lazy_value = py.function(nestedLazyValue, .{ .doc = "Return the nested lazy module value" }),
        }).withAttrs(.{
            .NESTED_LAZY_TAG = nested_lazy_tag,
        }).lazy(),
    }).lazy(),
    .lazy_dotted = py.submodule("Lazy dotted child module.", .{
        .lazy_dotted_add = py.function(lazyDottedAdd, .{
            .doc = "Add two integers in the lazy dotted child module",
            .args = &.{ "a", "b" },
        }),
    }).withSubmodules(.{
        .deep = py.submodule("Lazy dotted deep child module.", .{
            .deep_value = py.function(lazyDottedDeepValue, .{
                .doc = "Return a value from the lazy dotted deep module",
            }),
        }).withAttrs(.{
            .DEEP_TAG = lazy_dotted_deep_tag,
        }),
    }).lazy(),
    .lazy_leaf = py.submodule("Lazy leaf child module.", .{
        .lazy_leaf_value = py.function(lazyLeafValue, .{ .doc = "Return a value from the lazy leaf module" }),
    }).withAttrs(.{
        .LAZY_LEAF_TAG = lazy_leaf_tag,
    }).lazy(),
}).withState(ModuleState);

const module_version: []const u8 = "0.1.0";
const default_size: i64 = 256;
const enabled: bool = true;
const optional_name: ?[]const u8 = null;
const pi: f64 = 3.14159;
var del_count: usize = 0;

// ============================================================================
// Per-module state
// ============================================================================

var module_state_init_count: usize = 0;
var module_state_traverse_count: usize = 0;
var module_state_clear_count: usize = 0;
var module_state_deinit_count: usize = 0;
var module_state_fail_next: bool = false;

const ModuleState = struct {
    calls: i64 = 0,
    cache: ?py.OwnedObject = null,
    init_name_len: usize = 0,
    hook_flags: i64 = 0,

    pub fn init(self: *ModuleState, module_obj: py.Object) py.PyError!void {
        self.* = .{};
        module_state_init_count += 1;
        if (module_state_fail_next) {
            module_state_fail_next = false;
            self.calls = 7;
            const partial: py.OwnedObject = try .from("partial-state");
            self.cache = partial;
            return py.raise(.RuntimeError, "simulated module state init failure");
        }
        if (py.ffi.PyModule.getName(module_obj.ptr)) |name| {
            self.init_name_len = name.len;
        } else |_| {
            py.clearError();
        }
        if (py.ffi.PyModule.getDef(module_obj.ptr)) |def| {
            var flags: i64 = 0;
            if (def.m_traverse != null) flags |= 1;
            if (def.m_clear != null) flags |= 2;
            if (def.m_free != null) flags |= 4;
            self.hook_flags = flags;
        }
    }

    pub fn traverse(self: *ModuleState, visit: py.VisitProc, arg: py.VisitArg) c_int {
        module_state_traverse_count += 1;
        return py.visitOptional(self.cache, visit, arg);
    }

    pub fn clear(self: *ModuleState) void {
        py.clearOptional(&self.cache);
        module_state_clear_count += 1;
    }

    pub fn deinit(self: *ModuleState) void {
        py.clearOptional(&self.cache);
        module_state_deinit_count += 1;
        self.* = undefined;
    }
};

fn moduleStateAdd(state: *ModuleState, delta: i64) i64 {
    state.calls += delta;
    return state.calls;
}

fn moduleStateGetCount(state: *ModuleState) i64 {
    return state.calls;
}

fn moduleStateSetCache(state: *ModuleState, value: ?py.Object) void {
    const next = if (value) |obj| obj.incref() else null;
    const old = state.cache;
    state.cache = next;
    if (old) |obj| obj.deinit();
}

fn moduleStateGetCache(state: *ModuleState) ?py.OwnedObject {
    if (state.cache) |obj| return obj.incref();
    return null;
}

fn moduleStateInitNameLen(state: *ModuleState) usize {
    return state.init_name_len;
}

fn moduleStateHookFlags(state: *ModuleState) i64 {
    return state.hook_flags;
}

fn moduleStateFromModule(module_obj: py.Object) !i64 {
    const state = try py.moduleState(ModuleState, module_obj.ptr);
    const alias = try py.Module.state(ModuleState, module_obj.ptr);
    if (state != alias) return py.raise(.RuntimeError, "module state accessors disagree");
    return state.calls;
}

fn moduleStateHookCounts() !py.OwnedTuple {
    return py.Tuple.from(.{
        module_state_init_count,
        module_state_traverse_count,
        module_state_clear_count,
        module_state_deinit_count,
    });
}

fn moduleStateFailNextInit() void {
    module_state_fail_next = true;
}

// ============================================================================
// Basic Function Binding
// ============================================================================

fn add(a: i64, b: i64) i64 {
    return a + b;
}

fn add3(a: i64, b: i64, c: ?i64) i64 {
    return a + b + (c orelse 0);
}

fn addNamed(a: i64, b: i64, c: ?i64) i64 {
    return a + b + (c orelse 0);
}

fn defaultsAdd(a: i64, b: i64, c: i64) i64 {
    return a + b + c;
}

fn defaultsTypes(flag: bool, count: i64, ratio: f64, name: []const u8) !py.OwnedTuple {
    return py.Tuple.from(.{ flag, count, ratio, name });
}

fn defaultsUnsigned(value: u64) u64 {
    return value;
}

fn defaultsNone(value: ?i64) ?i64 {
    return value;
}

fn defaultsAll(value: i64) i64 {
    return value;
}

fn varargsCollect(args: py.Tuple) py.Tuple {
    return args;
}

fn varargsOptional(args: ?py.Tuple) ?py.Tuple {
    return args;
}

fn kwargsCollect(kwargs: py.Dict) py.Dict {
    return kwargs;
}

fn kwargsOptional(kwargs: ?py.Dict) ?py.Dict {
    return kwargs;
}

fn mixedArgsKwargs(a: i64, args: py.Tuple, kwargs: py.Dict) !py.OwnedTuple {
    return py.Tuple.from(.{ a, args, kwargs });
}

fn mixedArgsNoKwargs(a: i64, args: py.Tuple) !py.OwnedTuple {
    return py.Tuple.from(.{ a, args });
}

fn varargsWithDefaults(a: i64, args: py.Tuple, b: i64) !py.OwnedTuple {
    return py.Tuple.from(.{ a, args, b });
}

fn posonlyTrailing(a: i64) i64 {
    return a;
}

fn posonlyKwonlyRequired(a: i64, c: i64) !py.OwnedTuple {
    return py.Tuple.from(.{ a, c });
}

fn fullSignature(a: i64, b: i64, c: i64, kwargs: py.Dict) !py.OwnedTuple {
    return py.Tuple.from(.{ a, b, c, kwargs });
}

fn posonlyKwonlyNoKwargs(a: i64, b: i64, c: i64) !py.OwnedTuple {
    return py.Tuple.from(.{ a, b, c });
}

// ============================================================================
// Type Conversions
// ============================================================================

fn identityInt(x: i64) i64 {
    return x;
}

fn identityFloat(x: f64) f64 {
    return x;
}

fn identityBool(x: bool) bool {
    return x;
}

fn identityStr(x: []const u8) []const u8 {
    return x;
}

fn identityBytes(x: py.Bytes) py.Bytes {
    return x;
}

fn identityOptional(x: ?[]const u8) ?[]const u8 {
    return x;
}

fn identityObject(x: py.Object) py.Object {
    return x;
}

fn annotatedObjectReturn(value: py.Object) !py.OwnedObject {
    return value.incref();
}

fn int64OrUint64(value: py.Object) !py.OwnedTuple {
    const parsed: py.Long = try .fromObject(value);
    var result: py.OwnedTuple = try .init(2);
    errdefer result.deinit();
    const is_signed = switch (parsed) {
        .signed => true,
        .unsigned => false,
    };
    try result.set(0, is_signed);
    try switch (parsed) {
        .signed => |v| result.set(1, v),
        .unsigned => |v| result.set(1, v),
    };
    return result;
}

fn objAsI64Overflow(value: py.Object) !py.OwnedTuple {
    const result = try value.asI64Overflow();
    return py.Tuple.from(.{ result.value, result.overflow, py.errorOccurred() });
}

fn longAsI64Overflow(value: py.Object) !py.OwnedTuple {
    const result = try py.Long.asI64Overflow(value);
    return py.Tuple.from(.{ result.value, result.overflow, py.errorOccurred() });
}

fn maskU32(value: py.Object) ?u32 {
    const masked = py.Long.unsignedMask(value) catch return null;
    return @truncate(masked);
}

fn maskU64(value: py.Object) ?u64 {
    return py.Long.unsignedMask(value) catch return null;
}

// TODO: BigInt/Int disabled for now; revisit once allocator boundary is explicit.
// fn bigint_to_string(value: py.BigInt) !py.Object {
//     var big = value;
//     defer big.deinit();
//     const text = big.value.toConst().toStringAlloc(py.allocator, 10, .lower) catch {
//         return py.raise(.MemoryError, "out of memory");
//     };
//     defer py.allocator.free(text);
//     return .from(text);
// }
//
// fn bigint_roundtrip(value: py.BigInt) !py.Object {
//     var big = value;
//     defer big.deinit();
//     return big.toObject(py.allocator);
// }
//
// fn int_roundtrip(value: py.Int) !py.Object {
//     var int_value = value;
//     defer int_value.deinit();
//     return int_value.toObject();
// }

// ============================================================================
// Bytes Operations
// ============================================================================

fn bytesLen(data: py.Bytes) !usize {
    return data.len();
}

fn bytesSlice(data: py.Bytes, start: i64, end: i64) !py.OwnedBytes {
    const slice = try data.slice();
    const s: usize = @intCast(start);
    const e: usize = @intCast(end);
    if (s > slice.len or e > slice.len or s > e) {
        return py.raise(.IndexError, "slice out of bounds");
    }
    return .fromSlice(slice[s..e]);
}

fn bytesCreate(value: []const u8) !py.OwnedBytes {
    return .fromSlice(value);
}

fn bufferLen(data: py.Buffer) !usize {
    var buffer = data;
    defer buffer.release();
    return buffer.len();
}

fn bufferSum(data: py.Buffer) !u64 {
    var buffer = data;
    defer buffer.release();
    const slice = buffer.slice();
    var total: u64 = 0;
    for (slice) |byte| total += byte;
    return total;
}

fn bytesViewLen(data: py.BytesView) !usize {
    var view = data;
    defer view.deinit();
    return view.len();
}

fn bytesViewSum(data: py.BytesView) !u64 {
    var view = data;
    defer view.deinit();
    const slice = try view.slice();
    var total: u64 = 0;
    for (slice) |byte| total += byte;
    return total;
}

fn bytesViewIsBuffer(data: py.BytesView) bool {
    var view = data;
    defer view.deinit();
    return view.isBuffer();
}

fn strOrBytesLen(input: py.StrOrBytes) !usize {
    var value = input;
    defer value.deinit();
    return value.len();
}

fn strOrBytesCopy(input: py.StrOrBytes) !py.OwnedBytes {
    var value = input;
    defer value.deinit();
    return .fromSlice(try value.slice());
}

fn strOrBytesSum(input: py.StrOrBytes) !u64 {
    var value = input;
    defer value.deinit();
    const bytes = try value.slice();
    var total: u64 = 0;
    for (bytes) |byte| total += byte;
    return total;
}

fn ioRead(stream: py.Object, max_len: i64) !py.OwnedBytes {
    const gpa = py.allocator;
    var reader: py.IoReader = try .initUnbuffered(stream);
    defer reader.deinit();

    if (max_len == 0) return .fromSlice(&.{});

    if (max_len < 0) {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);

        try reader.appendRemainingUnlimited(gpa, &buf);
        return .fromSlice(buf.items);
    }

    const want: usize = @intCast(max_len);
    var buf: [1024]u8 = undefined;
    if (want <= buf.len) {
        const data = try reader.readAll(buf[0..want]);
        return .fromSlice(data);
    }

    var result = try reader.readAllAlloc(gpa, want);
    defer result.deinit(gpa);
    return .fromSlice(result.slice());
}

fn writeAll(stream: py.Object, data: py.BytesView) !usize {
    var view = data;
    defer view.deinit();
    const slice = try view.slice();

    var writer: py.IoWriter = try .initUnbuffered(stream);
    defer writer.deinit();
    try writer.writeAll(slice);
    return slice.len;
}

fn ioReadAdapter(reader: anytype, max_len: i64) !py.OwnedBytes {
    const gpa = py.allocator;

    if (max_len == 0) return .fromSlice(&.{});

    if (max_len < 0) {
        var buf: std.ArrayList(u8) = .empty;
        defer buf.deinit(gpa);

        try reader.appendRemainingUnlimited(gpa, &buf);
        return .fromSlice(buf.items);
    }

    const want: usize = @intCast(max_len);
    var buf: [1024]u8 = undefined;
    if (want <= buf.len) {
        const data = try reader.readAll(buf[0..want]);
        return .fromSlice(data);
    }

    var result = try reader.readAllAlloc(gpa, want);
    defer result.deinit(gpa);
    return .fromSlice(result.slice());
}

fn ioWriteAdapter(writer: anytype, data: py.BytesView) !usize {
    var view = data;
    defer view.deinit();
    const slice = try view.slice();
    try writer.writeAll(slice);
    return slice.len;
}

fn ioBufferedRead(reader: py.IoBufferedReader, max_len: i64) !py.OwnedBytes {
    return ioReadAdapter(reader, max_len);
}

const IoCallOptions = struct {
    prefix: []const u8 = "io",
    suffix: []const u8 = "",
};

fn ioBufferedReadOptions(
    reader: py.IoBufferedReader,
    max_len: i64,
    opts: IoCallOptions,
) !py.OwnedTuple {
    const data = try ioReadAdapter(reader, max_len);
    defer data.deinit();
    return py.Tuple.from(.{ data, opts.prefix, opts.suffix });
}

fn ioBufferedReadVarargs(
    reader: py.IoBufferedReader,
    max_len: i64,
    extra: py.Tuple,
) !py.OwnedTuple {
    _ = extra;
    const data = try ioReadAdapter(reader, max_len);
    defer data.deinit();
    return py.Tuple.from(.{data});
}

fn ioUnbufferedRead(reader: py.IoUnbufferedReader, max_len: i64) !py.OwnedBytes {
    return ioReadAdapter(reader, max_len);
}

fn ioOptionalBufferedRead(max_len: i64, reader: ?py.IoBufferedReader) !py.OwnedBytes {
    const input = reader orelse return .fromSlice("none");
    return ioReadAdapter(input, max_len);
}

fn ioBufferedWrite(writer: py.IoBufferedWriter, data: py.BytesView) !usize {
    return ioWriteAdapter(writer, data);
}

fn ioBufferedWriteOptions(
    writer: py.IoBufferedWriter,
    data: py.BytesView,
    opts: IoCallOptions,
) !usize {
    const written = try ioWriteAdapter(writer, data);
    try writer.writeAll(opts.suffix);
    return written + opts.suffix.len;
}

fn ioUnbufferedWrite(writer: py.IoUnbufferedWriter, data: py.BytesView) !usize {
    return ioWriteAdapter(writer, data);
}

fn ioBufferedWriteFlush(writer: py.IoBufferedWriter, data: py.BytesView) !usize {
    const written = try ioWriteAdapter(writer, data);
    try writer.flush();
    return written;
}

fn ioBufferedWriteDeinit(writer: py.IoBufferedWriter, data: py.BytesView) !usize {
    const written = try ioWriteAdapter(writer, data);
    try writer.flush();
    var local = writer;
    local.deinit();
    return written;
}

fn ioBufferedReadDeinit(reader: py.IoBufferedReader, max_len: i64) !py.OwnedBytes {
    const data = try ioReadAdapter(reader, max_len);
    var local = reader;
    local.deinit();
    return data;
}

fn ioBufferedReadError(reader: py.IoBufferedReader) !py.OwnedBytes {
    var buf: [1]u8 = undefined;
    _ = try reader.readAll(&buf);
    return py.raise(.ValueError, "read boom");
}

fn ioBufferedWriteError(writer: py.IoBufferedWriter) !usize {
    try writer.writeAll("partial");
    return py.raise(.ValueError, "write boom");
}

fn ioCopyBuffered(reader: py.IoBufferedReader, writer: py.IoBufferedWriter) !u64 {
    const gpa = py.allocator;
    var data: std.ArrayList(u8) = .empty;
    defer data.deinit(gpa);

    try reader.appendRemainingUnlimited(gpa, &data);
    try writer.writeAll(data.items);
    return @intCast(data.items.len);
}

fn ioCustomBufferRead(stream: py.Object, max_len: i64) !py.OwnedBytes {
    var buffer: [4]u8 = undefined;
    var reader: py.IoBufferedReader = try .initWithBuffer(stream, &buffer);
    defer reader.deinit();
    return ioReadAdapter(reader, max_len);
}

fn ioFromPyReader(stream: py.Object, max_len: i64) !py.OwnedBytes {
    var reader: py.IoBufferedReader = try py.fromPy(py.IoBufferedReader, stream.ptr);
    defer reader.deinit();
    return ioReadAdapter(reader, max_len);
}

fn ioInterfaceRead(reader: py.IoBufferedReader, max_len: i64) !py.OwnedBytes {
    const want: usize = @intCast(max_len);
    if (want == 0) return .fromSlice(&.{});

    const capped = @min(want, 1024);
    var buf: [1024]u8 = undefined;
    const n = reader.reader().readSliceShort(buf[0..capped]) catch |err| switch (err) {
        error.ReadFailed => {
            try py.reraise();
            return py.raise(.RuntimeError, "read failed");
        },
    };
    return .fromSlice(buf[0..n]);
}

fn ioInterfaceWrite(writer: py.IoBufferedWriter, data: py.BytesView) !usize {
    var view = data;
    defer view.deinit();
    const slice = try view.slice();
    writer.writer().writeAll(slice) catch |err| switch (err) {
        error.WriteFailed => {
            try py.reraise();
            return py.raise(.RuntimeError, "write failed");
        },
    };
    return slice.len;
}

fn ioBufferedReadGilRoundtrip(reader: py.IoBufferedReader, max_len: i64) !py.OwnedBytes {
    {
        var release = py.Gil.release();
        defer release.deinit();
        sleepMs(1);
    }
    return ioReadAdapter(reader, max_len);
}

// ============================================================================
// List Operations
// ============================================================================

fn listLen(list: py.List) !usize {
    return list.len();
}

fn listGet(list: py.List, index: i64) !py.OwnedObject {
    const i: usize = @intCast(index);
    const item = try list.get(i);
    return item.incref();
}

fn listSum(values: py.List) !i64 {
    const count = try values.len();
    var total: i64 = 0;
    var i: usize = 0;
    while (i < count) : (i += 1) {
        const item = try values.get(i);
        const value = try item.as(i64);
        total += value;
    }
    return total;
}

fn listCreate(a: i64, b: i64, c: i64) !py.OwnedList {
    var list: py.OwnedList = try .init(3);
    errdefer list.deinit();
    try list.set(0, a);
    try list.set(1, b);
    try list.set(2, c);
    return list;
}

fn listAppend(list: py.List, value: i64) !py.List {
    try list.append(value);
    return list;
}

fn listSet(list: py.List, index: i64, value: i64) !py.List {
    const i: usize = @intCast(index);
    try list.set(i, value);
    return list;
}

fn listOwnedAppend() !py.OwnedList {
    var list: py.OwnedList = try .init(0);
    errdefer list.deinit();
    const value: py.OwnedObject = try .from(@as(i64, 1_000_003));
    defer value.deinit();
    try list.append(value);
    try list.append(value);
    const preserved = try value.as(i64);
    if (preserved != 1_000_003) {
        return py.raise(.RuntimeError, "owned wrapper corrupted after append");
    }
    return list;
}

fn listOwnedSet() !py.OwnedList {
    var list: py.OwnedList = try .init(2);
    errdefer list.deinit();
    const preallocated_len = try list.len();
    if (preallocated_len != 2) {
        return py.raise(.RuntimeError, "List.init(n) did not preallocate n slots");
    }
    const value: py.OwnedObject = try .from(@as(i64, 1_000_004));
    defer value.deinit();
    try list.set(0, value);
    try list.set(1, value);
    const preserved = try value.as(i64);
    if (preserved != 1_000_004) {
        return py.raise(.RuntimeError, "owned wrapper corrupted after set");
    }
    return list;
}

fn listOwnedSetError() !i64 {
    var list: py.OwnedList = try .init(1);
    defer list.deinit();
    const initial: py.OwnedObject = try .from(@as(i64, 1));
    defer initial.deinit();
    try list.set(0, initial);

    const value: py.OwnedObject = try .from(@as(i64, 1_000_005));
    defer value.deinit();

    var failed = false;
    list.set(5, value) catch |err| {
        if (err != error.PythonError) return err;
        failed = true;
        py.ffi.PyErr.clear();
    };
    if (!failed) return py.raise(.RuntimeError, "out-of-range list set did not fail");

    const preserved = try value.as(i64);
    if (preserved != 1_000_005) {
        return py.raise(.RuntimeError, "owned wrapper corrupted after failed set");
    }
    const item = try list.get(0);
    const existing = try item.as(i64);
    if (existing != 1) {
        return py.raise(.RuntimeError, "list corrupted after failed set");
    }
    return preserved;
}

fn listSetOwnedBorrowed(list: py.List, index: i64, value: py.Object) !py.List {
    try list.setOwned(@intCast(index), value);
    return list;
}

fn listSetOwnedOwned(list: py.List, index: i64, value: py.Object) !py.List {
    const i: usize = @intCast(index);
    const owned: py.OwnedObject = value.incref();
    try list.setOwned(i, owned);
    return list;
}

fn listSetOwnedBorrowedBytes(list: py.List, index: i64, data: py.Bytes) !py.List {
    try list.setOwned(@intCast(index), data);
    return list;
}

fn listSetOwnedOwnedBytes(list: py.List, index: i64, data: py.Bytes) !py.List {
    const i: usize = @intCast(index);
    const owned: py.OwnedBytes = try .fromObjectOwned(data.obj.ptr);
    try list.setOwned(i, owned);
    return list;
}

fn listSetOwnedInt(list: py.List, index: i64, value: i64) !py.List {
    try list.setOwned(@intCast(index), value);
    return list;
}

// ============================================================================
// Dict Operations
// ============================================================================

fn dictLen(dict: py.Dict) !usize {
    return dict.len();
}

fn dictGet(dict: py.Dict, key: []const u8) !?i64 {
    const item = try dict.getItem(key);
    if (item == null) return null;
    const value = try item.?.as(i64);
    return @as(?i64, value);
}

fn dictCreate(key: []const u8, value: i64) !py.OwnedDict {
    var dict: py.OwnedDict = try .init();
    errdefer dict.deinit();
    try dict.setItem(key, value);
    return dict;
}

fn dictSet(dict: py.Dict, key: []const u8, value: i64) !py.Dict {
    try dict.setItem(key, value);
    return dict;
}

fn dictOwnedSetItem() !py.OwnedDict {
    var dict: py.OwnedDict = try .init();
    errdefer dict.deinit();
    const key: py.OwnedObject = try .from("owned_dict_key");
    defer key.deinit();
    const value: py.OwnedObject = try .from(@as(i64, 1_000_006));
    defer value.deinit();
    try dict.setItem(key, value);
    try dict.setItem(key, value);
    const key_slice = try key.unicodeSlice();
    if (!std.mem.eql(u8, key_slice, "owned_dict_key")) {
        return py.raise(.RuntimeError, "owned key corrupted after setItem");
    }
    const preserved = try value.as(i64);
    if (preserved != 1_000_006) {
        return py.raise(.RuntimeError, "owned value corrupted after setItem");
    }
    return dict;
}

fn dictKeys(dict: py.Dict) !py.OwnedList {
    const size = try dict.len();
    var list: py.OwnedList = try .init(size);
    errdefer list.deinit();
    var iter: py.DictIter = try .fromObject(dict.obj);
    var i: usize = 0;
    while (iter.next()) |entry| {
        try list.set(i, entry.key);
        i += 1;
    }
    return list;
}

// ============================================================================
// Tuple Operations
// ============================================================================

fn tupleLen(tuple: py.Tuple) !usize {
    return tuple.len();
}

fn tupleGet(tuple: py.Tuple, index: i64) !py.OwnedObject {
    const i: usize = @intCast(index);
    const item = try tuple.get(i);
    return item.incref();
}

fn tupleCreate(a: i64, b: i64) !py.OwnedObject {
    const values: [2]i64 = .{ a, b };
    const tuple: py.OwnedTuple = try .fromSlice(i64, &values);
    return tuple.intoObject();
}

fn tupleCreateManual(a: i64, b: i64) !py.OwnedObject {
    var tuple: py.OwnedTuple = try .init(2);
    errdefer tuple.deinit();
    try tuple.set(0, a);
    try tuple.set(1, b);
    return tuple.intoObject();
}

fn tupleOwnedSet() !py.OwnedTuple {
    var tuple: py.OwnedTuple = try .init(2);
    errdefer tuple.deinit();
    const value: py.OwnedObject = try .from(@as(i64, 1_000_007));
    defer value.deinit();
    try tuple.set(0, value);
    try tuple.set(1, value);
    const preserved = try value.as(i64);
    if (preserved != 1_000_007) {
        return py.raise(.RuntimeError, "owned wrapper corrupted after tuple set");
    }
    return tuple;
}

fn tupleSetOwnedBorrowed(value: py.Object, index: i64) !py.OwnedTuple {
    var tuple: py.OwnedTuple = try .init(1);
    errdefer tuple.deinit();
    try tuple.setOwned(@intCast(index), value);
    return tuple;
}

fn tupleSetOwnedOwned(value: py.Object) !py.OwnedTuple {
    var tuple: py.OwnedTuple = try .init(1);
    errdefer tuple.deinit();
    const owned: py.OwnedObject = value.incref();
    try tuple.setOwned(0, owned);
    return tuple;
}

fn tupleSetOwnedOwnedError(value: py.Object) !py.OwnedTuple {
    var tuple: py.OwnedTuple = try .init(1);
    errdefer tuple.deinit();
    const owned: py.OwnedObject = value.incref();
    try tuple.setOwned(1, owned);
    return tuple;
}

// ============================================================================
// Object Operations
// ============================================================================

fn objCall0(obj: py.Object) !py.OwnedObject {
    return obj.call(.{});
}

fn objCall1(obj: py.Object, arg: py.Object) !py.OwnedObject {
    return obj.call(.{arg});
}

fn objCall2(obj: py.Object, arg1: py.Object, arg2: py.Object) !py.OwnedObject {
    return obj.call(.{ arg1, arg2 });
}

fn objCallKw0(obj: py.Object) !py.OwnedObject {
    return obj.callKw(.{}, .{});
}

fn objCallKw1(obj: py.Object, value: py.Object) !py.OwnedObject {
    return obj.callKw(.{}, .{ .value = value });
}

fn objCallKwMixed(obj: py.Object, positional: py.Object, keyword: py.Object) !py.OwnedObject {
    return obj.callKw(.{positional}, .{ .keyword = keyword });
}

const CallKwOptions = struct {
    required: i64,
    optional: ?i64 = null,
    omitted: ?i64 = null,
    label: ?[]const u8 = null,
};

fn objCallKwOptional(obj: py.Object, required: i64, optional: ?i64) !py.OwnedObject {
    const options: CallKwOptions = .{ .required = required, .optional = optional };
    return obj.callKw(.{}, options);
}

fn objCallKwDict(obj: py.Object, kwargs: py.Dict) !py.OwnedObject {
    const owned: py.OwnedDict = try .fromObjectOwned(kwargs.obj.ptr);
    defer owned.deinit();
    return obj.callKw(.{}, owned);
}

fn objCallKwObjectKwargs(obj: py.Object, kwargs: py.Object) !py.OwnedObject {
    return obj.callKw(.{}, kwargs);
}

fn objCallKwOwned(obj: py.Object) !py.OwnedTuple {
    const value: py.OwnedObject = try .from(@as(i64, 1_000_011));
    defer value.deinit();
    const first = try obj.callKw(.{value}, .{ .value = value });
    defer first.deinit();
    const second = try obj.callKw(.{value}, .{ .value = value });
    defer second.deinit();
    const preserved = try value.as(i64);
    if (preserved != 1_000_011) {
        return py.raise(.RuntimeError, "owned wrapper corrupted after callKw");
    }
    return py.Tuple.from(.{ first, second, preserved });
}

fn objGetattr(obj: py.Object, name: [:0]const u8) !py.OwnedObject {
    return obj.getAttr(name);
}

fn objSetattr(obj: py.Object, name: [:0]const u8, value: py.Object) !bool {
    try obj.setAttr(name, value);
    return true;
}

fn objSetattrOwned(obj: py.Object) !i64 {
    const value: py.OwnedObject = try .from(@as(i64, 1_000_008));
    defer value.deinit();
    try obj.setAttr("owned_value", value);
    const preserved = try value.as(i64);
    if (preserved != 1_000_008) {
        return py.raise(.RuntimeError, "owned wrapper corrupted after setAttr");
    }
    return preserved;
}

fn objectFromOwned() !i64 {
    const original: py.OwnedObject = try .from(@as(i64, 1_000_009));
    defer original.deinit();
    const copy: py.OwnedObject = try py.Object.from(original);
    defer copy.deinit();
    const first = try original.as(i64);
    const second = try copy.as(i64);
    if (first != 1_000_009 or second != 1_000_009) {
        return py.raise(.RuntimeError, "Object.from corrupted its owned wrapper");
    }
    return first + second;
}

// ============================================================================
// Ownership safety and consuming helpers
// ============================================================================

fn borrowedItemIncref(list: py.List, index: i64) !py.OwnedObject {
    const item = try list.get(@intCast(index));
    return item.incref();
}

fn noneIncref() !py.OwnedObject {
    const value = py.none();
    return value.incref();
}

fn tupleIntoOwned(value: py.Object) !py.OwnedObject {
    var tuple: py.OwnedTuple = try .init(1);
    errdefer tuple.deinit();
    try tuple.set(0, value);
    return tuple.intoObject();
}

fn tupleIntoBorrowed(obj: py.Object) !py.OwnedObject {
    const tuple: py.Tuple = try .fromObject(obj);
    return tuple.intoObject();
}

fn listIntoOwned() !py.OwnedObject {
    const list: py.OwnedList = try .fromSlice(i64, &.{ 1, 2, 3 });
    return list.intoObject();
}

fn dictIntoOwned() !py.OwnedObject {
    var dict: py.OwnedDict = try .init();
    errdefer dict.deinit();
    try dict.setItem("a", @as(i64, 1));
    return dict.intoObject();
}

fn bytesIntoOwned(data: []const u8) !py.OwnedObject {
    const bytes: py.OwnedBytes = try .fromSlice(data);
    return bytes.intoObject();
}

fn bytesIntoBorrowed(data: py.Bytes) !py.OwnedObject {
    const borrowed: py.Bytes = try .fromObject(data.obj);
    return borrowed.intoObject();
}

fn objectIntoBorrowed(value: py.Object) !py.OwnedObject {
    return value.intoObject();
}

// ============================================================================
// Sequence, iterator, and mapping helpers
// ============================================================================

fn sequenceSum(obj: py.Object) !i64 {
    var seq: py.Sequence = try .fast(obj, "expected a sequence");
    defer seq.deinit();
    const count = try seq.len();
    var total: i64 = 0;
    for (0..count) |i| {
        const item = try seq.get(i);
        defer item.deinit();
        total += try item.as(i64);
    }
    return total;
}

fn fastSequenceLen(obj: py.Object) !usize {
    var seq: py.Sequence = try obj.fastSequence("expected a sequence");
    defer seq.deinit();
    return seq.len();
}

fn sequenceGet(obj: py.Object, index: i64) !py.OwnedObject {
    var seq: py.Sequence = try .fast(obj, "expected a sequence");
    defer seq.deinit();
    return seq.get(@intCast(index));
}

fn collectIterator(iter: py.Iterator) !py.OwnedList {
    defer iter.deinit();
    var out: py.OwnedList = try .init(0);
    errdefer out.deinit();
    while (try iter.next()) |item| {
        defer item.deinit();
        try out.append(item);
    }
    return out;
}

fn iteratorCollect(obj: py.Object) !py.OwnedList {
    return collectIterator(try .fromObject(obj));
}

fn objectIterCollect(obj: py.Object) !py.OwnedList {
    return collectIterator(try obj.iter());
}

fn mappingItems(obj: py.Object) !py.OwnedList {
    return obj.mappingItems();
}

fn sendOutcomeTuple(outcome: py.SendOutcome) !py.OwnedTuple {
    switch (outcome) {
        .yielded => |value| {
            defer value.deinit();
            return py.Tuple.from(.{ "yielded", value });
        },
        .returned => |value| {
            defer value.deinit();
            return py.Tuple.from(.{ "returned", value });
        },
    }
}

fn objectSend(obj: py.Object, value: py.Object) !py.OwnedTuple {
    return sendOutcomeTuple(try obj.send(value));
}

fn asyncGeneratorCheck(obj: py.Object) bool {
    return obj.isAsyncGenerator();
}

fn asyncGeneratorAsend(agen: py.AsyncGenerator, value: py.Object) !py.OwnedObject {
    return agen.asend(value);
}

fn asyncGeneratorAthrow(agen: py.AsyncGenerator, exc: py.Object) !py.OwnedObject {
    return agen.athrow(exc);
}

fn asyncGeneratorAclose(agen: py.AsyncGenerator) !py.OwnedObject {
    return agen.aclose();
}

fn asyncGeneratorAnext(agen: py.AsyncGenerator) !py.OwnedObject {
    return agen.anext();
}

fn asyncGeneratorAiter(agen: py.AsyncGenerator) !py.OwnedObject {
    return agen.aiter();
}

fn asyncGeneratorRoundtrip(agen: py.AsyncGenerator) py.AsyncGenerator {
    return agen;
}

fn getRunningLoop() !py.OwnedObject {
    const asyncio = try py.importModule("asyncio");
    defer asyncio.deinit();
    return asyncio.callMethod("get_running_loop", .{});
}

fn scheduleSoon(callback: py.Object) !py.OwnedObject {
    const loop = try getRunningLoop();
    defer loop.deinit();
    return loop.callMethod("call_soon", .{callback});
}

fn scheduleLater(delay: f64, callback: py.Object) !py.OwnedObject {
    const loop = try getRunningLoop();
    defer loop.deinit();
    return loop.callMethod("call_later", .{ delay, callback });
}

fn createTask(coro: py.Object) !py.OwnedObject {
    const loop = try getRunningLoop();
    defer loop.deinit();
    return loop.callMethod("create_task", .{coro});
}

fn resolvedFuture(value: py.Object) !py.OwnedObject {
    const loop = try getRunningLoop();
    defer loop.deinit();
    const future = try loop.callMethod("create_future", .{});
    errdefer future.deinit();
    _ = try future.callMethod("set_result", .{value});
    return future;
}

fn pendingFuture() !py.OwnedObject {
    const loop = try getRunningLoop();
    defer loop.deinit();
    return loop.callMethod("create_future", .{});
}

fn failedFuture(message: []const u8) !py.OwnedObject {
    const loop = try getRunningLoop();
    defer loop.deinit();
    const future = try loop.callMethod("create_future", .{});
    errdefer future.deinit();
    const exc = try py.newException(.ValueError, .{message});
    defer exc.deinit();
    _ = try future.callMethod("set_exception", .{exc});
    return future;
}

fn objCallmethod0(obj: py.Object, name: [:0]const u8) !py.OwnedObject {
    return obj.callMethod(name, .{});
}

fn objCallmethod1(obj: py.Object, name: [:0]const u8, arg: py.Object) !py.OwnedObject {
    return obj.callMethod(name, .{arg});
}

fn objCallMethodKw0(obj: py.Object, name: [:0]const u8) !py.OwnedObject {
    return obj.callMethodKw(name, .{}, .{});
}

fn objCallMethodKw1(obj: py.Object, name: [:0]const u8, value: py.Object) !py.OwnedObject {
    return obj.callMethodKw(name, .{}, .{ .value = value });
}

fn objCallMethodKwMixed(
    obj: py.Object,
    name: [:0]const u8,
    positional: py.Object,
    keyword: py.Object,
) !py.OwnedObject {
    return obj.callMethodKw(name, .{positional}, .{ .keyword = keyword });
}

fn internedNameEcho(name: [:0]const u8) !py.OwnedObject {
    const interned: py.InternedName = try .init(name);
    defer interned.deinit();
    return interned.incref();
}

fn internedNameIntoObject(name: [:0]const u8) !py.OwnedObject {
    const interned: py.InternedName = try .init(name);
    return interned.intoObject();
}

fn internedNameChurn(name: [:0]const u8, iterations: i64) !void {
    var i: i64 = 0;
    while (i < iterations) : (i += 1) {
        const interned: py.InternedName = try .init(name);
        interned.deinit();
    }
}

fn internedNameOptionalChurn(name: [:0]const u8, iterations: i64) !void {
    var slot: ?py.InternedName = try .init(name);
    var i: i64 = 0;
    while (i < iterations) : (i += 1) {
        if (py.visitOptional(slot, null, null) != 0) {
            return py.raise(.RuntimeError, "unexpected visit result");
        }
        py.clearOptional(&slot);
        slot = try .init(name);
    }
    py.clearOptional(&slot);
}

fn objCallMethodObj0(obj: py.Object, name: [:0]const u8) !py.OwnedObject {
    const interned: py.InternedName = try .init(name);
    defer interned.deinit();
    return obj.callMethodObj(interned, .{});
}

fn objCallMethodObj1(obj: py.Object, name: [:0]const u8, arg: py.Object) !py.OwnedObject {
    const interned: py.InternedName = try .init(name);
    defer interned.deinit();
    return obj.callMethodObj(&interned, .{arg});
}

fn objCallMethodObj2(
    obj: py.Object,
    name: [:0]const u8,
    arg1: py.Object,
    arg2: py.Object,
) !py.OwnedObject {
    const interned: py.InternedName = try .init(name);
    defer interned.deinit();
    return obj.callMethodObj(interned, .{ arg1, arg2 });
}

fn objCallMethodObjNoArgs(obj: py.Object, name: [:0]const u8) !py.OwnedObject {
    const interned: py.InternedName = try .init(name);
    defer interned.deinit();
    return obj.callMethodObjNoArgs(&interned);
}

fn objCallMethodObjOneArg(
    obj: py.Object,
    name: [:0]const u8,
    arg: py.Object,
) !py.OwnedObject {
    const interned: py.InternedName = try .init(name);
    defer interned.deinit();
    return obj.callMethodObjOneArg(interned, arg);
}

fn objCallMethodObjOneArgInt(obj: py.Object, name: [:0]const u8, value: i64) !py.OwnedObject {
    const interned: py.InternedName = try .init(name);
    defer interned.deinit();
    return obj.callMethodObjOneArg(interned, value);
}

fn objCallMethodObjNamed(obj: py.Object, name: py.Object) !py.OwnedObject {
    return obj.callMethodObjNoArgs(name);
}

fn objCallMethodObjNamedOwned(obj: py.Object, name: py.Object) !py.OwnedObject {
    const owned: py.OwnedObject = name.incref();
    defer owned.deinit();
    const first = try obj.callMethodObj(owned, .{});
    first.deinit();
    return obj.callMethodObjNoArgs(owned);
}

fn benchCallMethod(
    obj: py.Object,
    name: [:0]const u8,
    iterations: i64,
    interned: bool,
) !void {
    if (interned) {
        const interned_name: py.InternedName = try .init(name);
        defer interned_name.deinit();
        var i: i64 = 0;
        while (i < iterations) : (i += 1) {
            const result = try obj.callMethodObjNoArgs(&interned_name);
            result.deinit();
        }
        return;
    }
    var i: i64 = 0;
    while (i < iterations) : (i += 1) {
        const result = try obj.callMethod(name, .{});
        result.deinit();
    }
}

fn benchCallMethodOneArg(
    obj: py.Object,
    name: [:0]const u8,
    arg: py.Object,
    iterations: i64,
    interned: bool,
) !void {
    if (interned) {
        const interned_name: py.InternedName = try .init(name);
        defer interned_name.deinit();
        var i: i64 = 0;
        while (i < iterations) : (i += 1) {
            const result = try obj.callMethodObjOneArg(&interned_name, arg);
            result.deinit();
        }
        return;
    }
    var i: i64 = 0;
    while (i < iterations) : (i += 1) {
        const result = try obj.callMethod(name, .{arg});
        result.deinit();
    }
}

fn objIsCallable(obj: py.Object) bool {
    return obj.isCallable();
}

fn objIsNone(obj: py.Object) bool {
    return obj.isNone();
}

fn objRepr(obj: py.Object) !py.OwnedObject {
    return obj.repr();
}

fn objEquals(a: py.Object, b: py.Object) !bool {
    return a.equals(b);
}

fn getNotImplemented() py.Object {
    return py.notImplemented();
}

// ============================================================================
// Type Checking
// ============================================================================

fn isUnicode(obj: py.Object) bool {
    return obj.isUnicode();
}

fn isBytes(obj: py.Object) bool {
    return obj.isBytes();
}

fn isBool(obj: py.Object) bool {
    return obj.isBool();
}

fn isInt(obj: py.Object) bool {
    return obj.isLong();
}

fn isFloat(obj: py.Object) bool {
    return obj.isFloat();
}

fn isList(obj: py.Object) bool {
    return obj.isList();
}

fn isTuple(obj: py.Object) bool {
    return obj.isTuple();
}

fn isDict(obj: py.Object) bool {
    return obj.isDict();
}

fn isDataclass(obj: py.Object) !bool {
    return obj.isDataclass();
}

fn cachedBuiltinsName() !py.OwnedObject {
    return py.builtins().getAttr("__name__");
}

fn cachedBuiltinsHasLen() !bool {
    const value = (try py.builtins().getAttrOrNull("len")) orelse return false;
    value.deinit();
    return true;
}

fn cachedTypingName() !py.OwnedObject {
    return py.typing().getAttr("__name__");
}

fn cachedTypingHasAny() !bool {
    const value = (try py.typing().getAttrOrNull("Any")) orelse return false;
    value.deinit();
    return true;
}

fn cachedDataclassesName() !py.OwnedObject {
    return py.dataclasses().getAttr("__name__");
}

fn cachedNoneTypeName() !py.OwnedObject {
    return py.noneType().getAttr("__name__");
}

fn cachedUnwrapOptionalName(obj: py.Object) !?py.OwnedObject {
    const inner = (try py.unwrapOptional(obj)) orelse return null;
    defer inner.deinit();
    const name = try inner.getAttr("__name__");
    return name;
}

fn multipleInterpretersSlot() bool {
    return py.ffi.has_multiple_interpreters_slot;
}

fn objIsInstance(obj: py.Object, py_type: py.Object) !bool {
    return obj.isInstance(py_type);
}

// ============================================================================
// Error Handling
// ============================================================================

fn raiseTypeError() py.PyError {
    return py.raise(.TypeError, "test type error");
}

fn raiseValueError() py.PyError {
    return py.raise(.ValueError, "test value error");
}

fn raiseRuntimeError() py.PyError {
    return py.raise(.RuntimeError, "test runtime error");
}

fn raiseZeroDivision() py.PyError {
    return py.raise(.ZeroDivisionError, "test zero division");
}

fn raiseOverflowError() py.PyError {
    return py.raise(.OverflowError, "test overflow error");
}

fn raiseAttributeError() py.PyError {
    return py.raise(.AttributeError, "test attribute error");
}

fn raiseIndexError() py.PyError {
    return py.raise(.IndexError, "test index error");
}

fn raiseKeyError() py.PyError {
    return py.raise(.KeyError, "test key error");
}

fn raiseMemoryError() py.PyError {
    return py.raise(.MemoryError, "test memory error");
}

fn raiseBaseException() py.PyError {
    return py.raise(.BaseException, "test base exception");
}

fn raiseException() py.PyError {
    return py.raise(.Exception, "test exception");
}

fn raiseKeyboardInterrupt() py.PyError {
    return py.raise(.KeyboardInterrupt, "test keyboard interrupt");
}

fn raiseStopAsyncIteration() py.PyError {
    return py.raise(.StopAsyncIteration, "test stop async iteration");
}

fn raiseStopIterationValue(value: i64) !void {
    const value_obj: py.OwnedObject = try .from(value);
    defer value_obj.deinit();
    return py.raiseObject(.StopIteration, value_obj.ptr);
}

fn raiseMyError(msg: [:0]const u8) py.PyError {
    return my_error.raise(msg);
}

fn raiseMyErrorInstance(msg: [:0]const u8, code: i64) !void {
    const instance = try my_error.new(.{ msg, code });
    defer instance.deinit();
    try instance.setAttr("code", code);
    try instance.setAttr("detail", "raised via raiseObject");
    return my_error.raiseObject(instance);
}

fn myErrorType() !py.OwnedObject {
    return my_error.typeObject();
}

fn raiseUnregisteredError() py.PyError {
    return unregistered_error.raise("boom");
}

fn newUnregisteredError() !py.OwnedObject {
    return unregistered_error.new(.{"boom"});
}

fn unregisteredErrorType() !py.OwnedObject {
    return unregistered_error.typeObject();
}

const DivideError = error{DivideByZero};

fn divide(a: f64, b: f64) !f64 {
    return divideInner(a, b) catch |err| {
        return py.raiseError(err, &[_]py.ErrorMap{
            .{ .err = error.DivideByZero, .kind = .ZeroDivisionError, .msg = "division by zero" },
        });
    };
}

fn divideInner(a: f64, b: f64) DivideError!f64 {
    if (b == 0) return error.DivideByZero;
    return a / b;
}

const MappedError = error{ NotFound, InvalidInput };

fn raiseMapped(kind: []const u8) py.PyError {
    const err: MappedError = if (std.mem.eql(u8, kind, "not_found"))
        error.NotFound
    else if (std.mem.eql(u8, kind, "invalid"))
        error.InvalidInput
    else
        return py.raise(.ValueError, "unknown error kind");

    return py.raiseError(err, &[_]py.ErrorMap{
        .{ .err = error.NotFound, .kind = .KeyError, .msg = "item not found" },
        .{ .err = error.InvalidInput, .kind = .ValueError, .msg = "invalid input" },
    });
}

fn copyNonNul(input: []const u8, buffer: []u8) []const u8 {
    @memset(buffer, '#');
    const len = @min(input.len, buffer.len);
    @memcpy(buffer[0..len], input[0..len]);
    return buffer[0..len];
}

fn raiseDynamicSlice(msg: []const u8) py.PyError {
    var buffer: [512]u8 = undefined;
    const dynamic = copyNonNul(msg, &buffer);
    return py.raise(.ValueError, dynamic);
}

fn raiseSetErrorDynamic(msg: []const u8) py.PyError {
    var buffer: [512]u8 = undefined;
    const dynamic = copyNonNul(msg, &buffer);
    py.setError(.RuntimeError, dynamic);
    return error.PythonError;
}

fn raiseFormatted(value: i64, name: []const u8) py.PyError {
    return py.raiseFmt(.ValueError, "value {d} for '{s}'", .{ value, name });
}

fn raiseMyErrorDynamic(msg: []const u8) py.PyError {
    var buffer: [512]u8 = undefined;
    const dynamic = copyNonNul(msg, &buffer);
    return my_error.raise(dynamic);
}

fn raiseMyErrorFmt(msg: []const u8, code: i64) py.PyError {
    return my_error.raiseFmt("bad input '{s}' ({d})", .{ msg, code });
}

fn clearErrorAfterRaise() !bool {
    py.setError(.ValueError, "pending error");
    if (!py.errorOccurred()) return py.raise(.RuntimeError, "expected a pending error");
    py.clearError();
    return py.errorOccurred();
}

fn savedErrorRestoresOriginal() py.PyError!void {
    py.setError(.ValueError, "original error");
    const saved = py.saveError();
    defer saved.restore();
    if (py.errorOccurred()) {
        return py.raise(.RuntimeError, "saveError left an error pending");
    }
    py.setError(.RuntimeError, "cleanup error");
    return error.PythonError;
}

fn savedErrorNoPending() !bool {
    const saved = py.saveError();
    defer saved.restore();
    return !py.errorOccurred();
}

fn savedErrorNoPendingExplicit() !bool {
    const saved = py.saveError();
    if (py.errorOccurred()) return false;
    saved.restore();
    return !py.errorOccurred();
}

fn newStopAsyncIteration() !py.OwnedObject {
    return py.newException(.StopAsyncIteration, .{});
}

fn newValueError(msg: []const u8, code: i64) !py.OwnedObject {
    return py.newException(.ValueError, .{ msg, code });
}

fn raiseNewValueError(msg: []const u8, code: i64) !void {
    const exc = try py.newException(.ValueError, .{ msg, code });
    defer exc.deinit();
    return py.raiseObject(.ValueError, exc.ptr);
}

fn clearOptionalCheck() !i64 {
    var obj_slot: ?py.OwnedObject = try .from(@as(i64, 1));
    var list_slot: ?py.OwnedList = try .fromSlice(i64, &.{ 1, 2, 3 });
    var bytes_slot: ?py.OwnedBytes = try .fromSlice("abc");
    py.clearOptional(&obj_slot);
    py.clearOptional(&list_slot);
    py.clearOptional(&bytes_slot);
    if (obj_slot != null or list_slot != null or bytes_slot != null) {
        return py.raise(.RuntimeError, "clearOptional did not clear optional slots");
    }
    py.clearOptional(&obj_slot);
    py.clearOptional(&list_slot);
    py.clearOptional(&bytes_slot);
    return 6;
}

fn getDelCount() usize {
    return del_count;
}

fn resetDelCount() void {
    del_count = 0;
}

// ============================================================================
// Python Interop
// ============================================================================

fn importMathPi() !f64 {
    const math = try py.importModule("math");
    defer math.deinit();
    const pi_obj = try math.getAttr("pi");
    defer pi_obj.deinit();
    return pi_obj.as(f64);
}

fn callUpper(value: []const u8) ![]const u8 {
    const obj: py.OwnedObject = try .from(value);
    defer obj.deinit();
    const out = try obj.callMethod("upper", .{});
    defer out.deinit();
    return out.as([]const u8);
}

fn makeUuidFromBytes(data: py.Bytes) !py.OwnedObject {
    const uuid_mod = try py.importModule("uuid");
    defer uuid_mod.deinit();
    const uuid_type = try uuid_mod.getAttr("UUID");
    defer uuid_type.deinit();
    return uuid_type.callKw(.{}, .{ .bytes = data });
}

fn makeDatetimeWithTzinfo(
    year: i64,
    month: i64,
    day: i64,
    tzinfo: py.Object,
) !py.OwnedObject {
    const datetime_mod = try py.importModule("datetime");
    defer datetime_mod.deinit();
    const datetime_type = try datetime_mod.getAttr("datetime");
    defer datetime_type.deinit();
    return datetime_type.callKw(.{ year, month, day }, .{ .tzinfo = tzinfo });
}

// ============================================================================
// GIL Release and Signal Checks
// ============================================================================

var gil_probe_hit: std.atomic.Value(bool) = .init(false);

fn gilSleepMs(milliseconds: i64) !void {
    if (milliseconds < 0) return py.raise(.ValueError, "duration must be non-negative");
    var release = py.Gil.release();
    defer release.deinit();
    sleepMs(milliseconds);
}

fn gilProbeMark() void {
    gil_probe_hit.store(true, .seq_cst);
}

fn gilReleaseProbe(milliseconds: i64) !bool {
    if (milliseconds < 0) return py.raise(.ValueError, "duration must be non-negative");
    gil_probe_hit.store(false, .seq_cst);
    {
        var release = py.Gil.release();
        defer release.deinit();
        sleepMs(milliseconds);
    }
    return gil_probe_hit.load(.seq_cst);
}

fn gilRestoreThenDeinit() void {
    var release = py.Gil.release();
    defer release.deinit();
    release.restore();
}

fn checkSignals() !void {
    try py.checkSignals();
}

fn checkSignalsCatchesInterrupt() !bool {
    py.ffi.PyErr.setInterrupt();
    py.checkSignals() catch |err| switch (err) {
        error.PythonError => {
            py.ffi.PyErr.clear();
            return true;
        },
        error.OutOfMemory => return err,
    };
    return false;
}

fn checkSignalsPropagatesInterrupt() !void {
    py.ffi.PyErr.setInterrupt();
    try py.checkSignals();
}

fn sleepMs(milliseconds: i64) void {
    const io = std.Io.Threaded.global_single_threaded.io();
    io.sleep(std.Io.Duration.fromMilliseconds(milliseconds), .awake) catch unreachable;
}

// ============================================================================
// Classes
// ============================================================================

// Simple class for basic method testing
const BaseAdder = py.BaseClass("BaseAdder", "Base adder class for subclassing tests.", .{
    .add = py.method(adderAdd, .{ .doc = "Add two integers" }),
    .identity = py.method(adderIdentity, .{ .doc = "Return self" }),
});

const Adder = py.Class("Adder", "Simple adder class for testing.", .{
    .add = py.method(adderAdd, .{ .doc = "Add two integers" }),
    .identity = py.method(adderIdentity, .{ .doc = "Return self" }),
});

fn adderAdd(_: py.Object, a: i64, b: i64) i64 {
    return a + b;
}

fn adderIdentity(self: py.Object) py.Object {
    return self;
}

fn baseadderExpect(obj: py.Object) !bool {
    _ = try BaseAdder.fromPy(obj);
    return true;
}

fn baseadderExpectExact(obj: py.Object) !bool {
    _ = try BaseAdder.fromPyExact(obj);
    return true;
}

// Class with mutable state via attributes
const Counter = py.Class("Counter", "Counter class with mutable state.", .{
    .get = py.method(counterGet, .{ .doc = "Get current count" }),
    .increment = py.method(counterIncrement, .{ .doc = "Increment counter" }),
    .add = py.method(counterAdd, .{ .doc = "Add value to counter" }),
    .reset = py.method(counterReset, .{ .doc = "Reset counter to zero" }),
});

fn counterGet(self: py.Object) !i64 {
    const count_obj = try self.getAttrOrNull("_count") orelse {
        const zero: py.OwnedObject = try .from(@as(i64, 0));
        defer zero.deinit();
        try self.setAttr("_count", zero);
        return 0;
    };
    defer count_obj.deinit();
    return count_obj.as(i64);
}

fn counterIncrement(self: py.Object) !i64 {
    const current = counterGet(self) catch return error.PythonError;
    const new_val = current + 1;
    const new_obj: py.OwnedObject = try .from(new_val);
    defer new_obj.deinit();
    try self.setAttr("_count", new_obj);
    return new_val;
}

fn counterAdd(self: py.Object, value: i64) !i64 {
    const current = counterGet(self) catch return error.PythonError;
    const new_val = current + value;
    const new_obj: py.OwnedObject = try .from(new_val);
    defer new_obj.deinit();
    try self.setAttr("_count", new_obj);
    return new_val;
}

fn counterReset(self: py.Object) !void {
    const zero: py.OwnedObject = try .from(@as(i64, 0));
    defer zero.deinit();
    try self.setAttr("_count", zero);
}

const PayloadState = struct {
    value: i64,
};

// ziglint-ignore: Z006
const PayloadBox: type = py.Class("PayloadBox", "Class with native payload storage.", .{
    .__init__ = py.method(payloadboxInit, .{ .doc = "Initialize payload value", .args = &.{"value"} }),
    .get = py.method(payloadboxGet, .{ .doc = "Return payload value" }),
    .set = py.method(payloadboxSet, .{ .doc = "Set payload value", .args = &.{"value"} }),
}).withPayload(PayloadState);

fn payloadboxInit(self: py.Object, value: i64) !void {
    const box = try PayloadBox.fromPy(self);
    box.payload().* = .{ .value = value };
}

fn payloadboxGet(self: py.Object) !i64 {
    const box = try PayloadBox.fromPy(self);
    return box.payload().value;
}

fn payloadboxSet(self: py.Object, value: i64) !void {
    const box = try PayloadBox.fromPy(self);
    box.payload().value = value;
}

fn payloadboxExpect(obj: py.Object) !bool {
    _ = try PayloadBox.fromPy(obj);
    return true;
}

fn payloadboxPayloadFrom(obj: py.Object) !i64 {
    const state = try PayloadBox.payloadFrom(obj);
    return state.value;
}

fn baseadderIsInstance(obj: py.Object) bool {
    return BaseAdder.isInstance(obj);
}

fn payloadboxIsInstance(obj: py.Object) bool {
    return PayloadBox.isInstance(obj);
}

fn payloadboxPayloadFromOrNull(obj: py.Object) ?i64 {
    const state = PayloadBox.payloadFromOrNull(obj) orelse return null;
    return state.value;
}

// ============================================================================
// Direct *Payload receivers
// ============================================================================

var direct_del_count: usize = 0;

const DirectState = struct {
    value: i64 = 0,
    count: i64 = 0,
};

// ziglint-ignore: Z006
const DirectPayload: type = py.BaseClass("DirectPayload", "Class with direct *State receivers.", .{
    .__init__ = py.method(directPayloadInit, .{
        .doc = "Initialize direct payload state",
        .args = &.{ "value", "extra" },
        .defaults = &.{py.default(0)},
    }),
    .get = py.method(directPayloadGet, .{ .doc = "Return direct payload value" }),
    .add = py.method(directPayloadAdd, .{
        .doc = "Add delta and bias to the payload value",
        .args = &.{ "delta", "bias" },
        .defaults = &.{py.default(10)},
    }),
    .set = py.method(directPayloadSet, .{
        .doc = "Set the payload value",
        .args = &.{"value"},
    }),
    .value = py.property(.{
        .doc = "Direct payload value property.",
        .get = py.method(directPayloadGetValue, .{}),
        .set = py.method(directPayloadSetValue, .{}),
        .del = py.method(directPayloadDeleteValue, .{}),
    }),
    .return_self = py.method(directPayloadReturnSelf, .{
        .doc = "Return Python self via hidden py_self",
        .py_self = true,
    }),
    .inspect_self = py.method(directPayloadInspectSelf, .{
        .doc = "Inspect Python self via hidden py_self",
        .py_self = true,
    }),
    .self_add = py.method(directPayloadSelfAdd, .{
        .doc = "Add delta and return Python self via hidden py_self",
        .args = &.{"delta"},
        .defaults = &.{py.default(1)},
        .py_self = true,
    }),
    .echo_other = py.method(directPayloadEchoOther, .{
        .doc = "Return the visible other argument",
    }),
    .__call__ = py.method(directPayloadCall, .{
        .doc = "Callable direct payload",
        .args = &.{ "value", "extra" },
        .defaults = &.{py.default(1)},
    }),
    .__neg__ = py.method(directPayloadNeg, .{ .doc = "Negate the payload value" }),
    .__len__ = py.method(directPayloadLen, .{ .doc = "Return the payload value as length" }),
    .__eq__ = py.method(directPayloadEq, .{ .doc = "Compare payload values" }),
    .__del__ = py.method(directPayloadDel, .{ .doc = "Track direct payload finalizer calls" }),
}).withPayload(DirectState);

fn directPayloadInit(state: *DirectState, value: i64, extra: i64) !void {
    state.* = .{ .value = value + extra, .count = 1 };
}

fn directPayloadGet(state: *DirectState) !i64 {
    return state.value;
}

fn directPayloadAdd(state: *DirectState, delta: i64, bias: i64) !i64 {
    state.value += delta + bias;
    state.count += 1;
    return state.value;
}

fn directPayloadSet(state: *DirectState, value: i64) !void {
    state.value = value;
    state.count += 1;
}

fn directPayloadGetValue(state: *DirectState) !i64 {
    return state.value;
}

fn directPayloadSetValue(state: *DirectState, value: i64) !void {
    state.value = value;
    state.count += 1;
}

fn directPayloadDeleteValue(state: *DirectState) !void {
    state.value = -1;
}

fn directPayloadReturnSelf(_: *DirectState, py_self: py.Object) !py.OwnedObject {
    return py_self.incref();
}

fn directPayloadInspectSelf(state: *DirectState, py_self: py.Object) !i64 {
    try py_self.setAttr("seen_value", state.value);
    return state.value;
}

fn directPayloadEchoOther(state: *DirectState, other: py.Object) !py.OwnedObject {
    _ = state;
    return other.incref();
}

fn directPayloadSelfAdd(
    state: *DirectState,
    py_self: py.Object,
    delta: i64,
) !py.OwnedObject {
    state.value += delta;
    state.count += 1;
    try py_self.setAttr("last_added", delta);
    return py_self.incref();
}

fn directPayloadCall(state: *DirectState, value: i64, extra: i64) !i64 {
    state.value += value;
    return value + extra;
}

fn directPayloadNeg(state: *DirectState) !i64 {
    return -state.value;
}

fn directPayloadLen(state: *DirectState) !i64 {
    if (state.value < 0) return py.raise(.ValueError, "length must be non-negative");
    return state.value;
}

fn directPayloadEq(state: *DirectState, other: py.Object) !?bool {
    if (!DirectPayload.isInstance(other)) return null;
    const other_state = try DirectPayload.payloadFrom(other);
    return state.value == other_state.value;
}

fn directPayloadDel(_: *DirectState) void {
    direct_del_count += 1;
}

fn getDirectDelCount() usize {
    return direct_del_count;
}

fn resetDirectDelCount() void {
    direct_del_count = 0;
}

const NoPayloadReceiver = py.Class("NoPayloadReceiver", "Class without a payload using a payload handler.", .{
    .read = py.method(noPayloadReceiverRead, .{ .doc = "Trigger the checked payload pointer error" }),
});

fn noPayloadReceiverRead(_: *DirectState) i64 {
    return 0;
}

const DefaultMode = enum { fast, slow };
const DefaultPair = struct { i64, []const u8 };
const DefaultNested = struct { DefaultPair, ?i64 };

const ExtendedDefaultsOptions = struct {
    mode: DefaultMode = .fast,
    pair: DefaultPair = .{ 1, "x" },
    data: []const u8 = "default",
};

fn defaultsEnum(mode: DefaultMode, optional_mode: ?DefaultMode) !py.OwnedTuple {
    return py.Tuple.from(.{
        @tagName(mode),
        if (optional_mode) |value| @tagName(value) else null,
    });
}

fn defaultsBytes(data: py.Bytes, optional_data: ?py.Bytes) !py.OwnedTuple {
    return py.Tuple.from(.{ data, optional_data });
}

fn defaultsTuple(pair: DefaultPair) DefaultPair {
    return pair;
}

fn defaultsNestedTuple(value: DefaultNested) DefaultNested {
    return value;
}

fn defaultsOptionalTuple(pair: ?DefaultPair) ?DefaultPair {
    return pair;
}

fn optionsExtended(opts: ExtendedDefaultsOptions) ExtendedDefaultsOptions {
    return opts;
}

// Class with default argument values on __init__, methods, classmethod, and
// staticmethod.
const DefaultsBox = py.Class("DefaultsBox", "Class exercising default argument values.", .{
    .__init__ = py.method(defaultsBoxInit, .{
        .doc = "Initialize with optional value and label",
        .args = &.{ "value", "label" },
        .defaults = &.{ py.default(7), py.default("box") },
    }),
    .get = py.method(defaultsBoxGet, .{ .doc = "Return stored value" }),
    .label = py.method(defaultsBoxLabel, .{ .doc = "Return stored label" }),
    .resolve = py.method(defaultsResolve, .{
        .doc = "Return optional source as string, or None when explicitly None",
        .args = &.{"src"},
        .defaults = &.{py.default("")},
    }),
    .scaled = py.classmethod(defaultsScaled, .{
        .doc = "Return value multiplied by factor",
        .args = &.{ "value", "factor" },
        .defaults = &.{py.default(2)},
    }),
    .sum = py.staticmethod(defaultsSum, .{
        .doc = "Add two integers with a default second value",
        .args = &.{ "a", "b" },
        .defaults = &.{py.default(10)},
    }),
});

fn defaultsBoxInit(self: py.Object, value: i64, label: []const u8) !void {
    try self.setAttr("_value", value);
    try self.setAttr("_label", label);
}

fn defaultsBoxGet(self: py.Object) !i64 {
    const value_obj = try self.getAttr("_value");
    defer value_obj.deinit();
    return value_obj.as(i64);
}

fn defaultsBoxLabel(self: py.Object) ![]const u8 {
    const label_obj = try self.getAttr("_label");
    defer label_obj.deinit();
    return label_obj.as([]const u8);
}

fn defaultsResolve(_: py.Object, src: ?py.Object) !?[]const u8 {
    if (src) |obj| {
        const value = try obj.as([]const u8);
        return value;
    }
    return null;
}

fn defaultsScaled(_: py.Object, value: i64, factor: i64) i64 {
    return value * factor;
}

fn defaultsSum(a: i64, b: i64) i64 {
    return a + b;
}

const DefaultsNewBox = py.Class("DefaultsNewBox", "Class exercising __new__ default arguments.", .{
    .__new__ = py.classmethod(defaultsNewboxNew, .{
        .doc = "Allocate with required value and default extra",
        .args = &.{ "value", "extra" },
        .defaults = &.{py.default(9)},
    }),
    .get = py.method(defaultsNewboxGet, .{ .doc = "Return stored value" }),
});

fn defaultsNewboxNew(cls: py.Object, value: i64, extra: i64) !py.OwnedObject {
    var instance = try cls.newInstance(null, null);
    errdefer instance.deinit();
    try instance.setAttr("value", value + extra);
    return instance;
}

fn defaultsNewboxGet(self: py.Object) !i64 {
    const value_obj = try self.getAttr("value");
    defer value_obj.deinit();
    return value_obj.as(i64);
}

const DefaultsCallable = py.Class("DefaultsCallable", "Callable class with default arguments.", .{
    .__call__ = py.method(defaultsCallableCall, .{
        .doc = "Add value and optional extra",
        .args = &.{ "value", "extra" },
        .defaults = &.{py.default(5)},
    }),
});

fn defaultsCallableCall(_: py.Object, value: i64, extra: i64) i64 {
    return value + extra;
}

const VariadicBox = py.Class("VariadicBox", "Class exercising variadic and keyword-only signatures.", .{
    .__init__ = py.method(variadicBoxInit, .{
        .doc = "Initialize with a value, *args, keyword-only label default, and **kwargs",
        .args = &.{ "value", "*args", "label", "**kwargs" },
        .defaults = &.{py.default("box")},
    }),
    .method = py.method(variadicBoxMethod, .{
        .doc = "Return positional-only, keyword-only, defaults, and **kwargs",
        .args = &.{ "a", "/", "b", "*", "c", "**kwargs" },
        .defaults = &.{ py.default(1), py.default(2) },
    }),
    .static_collect = py.staticmethod(variadicBoxStaticCollect, .{
        .doc = "Return positional-only, keyword-only, defaults, and **kwargs",
        .args = &.{ "a", "/", "b", "*", "c", "**kwargs" },
        .defaults = &.{ py.default(1), py.default(2) },
    }),
    .class_collect = py.classmethod(variadicBoxClassCollect, .{
        .doc = "Return class name plus captured *args and **kwargs",
        .args = &.{ "*args", "**kwargs" },
    }),
    .__call__ = py.method(variadicBoxCall, .{
        .doc = "Return positional-only, keyword-only, *args, defaults, and **kwargs",
        .args = &.{ "a", "/", "b", "*args", "c", "**kwargs" },
        .defaults = &.{ py.default(1), py.default(2) },
    }),
});

fn variadicBoxInit(
    self: py.Object,
    value: i64,
    args: py.Tuple,
    label: []const u8,
    kwargs: py.Dict,
) !void {
    try self.setAttr("value", value);
    try self.setAttr("args", args);
    try self.setAttr("label", label);
    try self.setAttr("kwargs", kwargs);
}

fn variadicBoxMethod(_: py.Object, a: i64, b: i64, c: i64, kwargs: py.Dict) !py.OwnedTuple {
    return py.Tuple.from(.{ a, b, c, kwargs });
}

fn variadicBoxStaticCollect(a: i64, b: i64, c: i64, kwargs: py.Dict) !py.OwnedTuple {
    return py.Tuple.from(.{ a, b, c, kwargs });
}

fn variadicBoxClassCollect(cls: py.Object, args: py.Tuple, kwargs: py.Dict) !py.OwnedTuple {
    const name_obj = try cls.getAttr("__name__");
    defer name_obj.deinit();
    const name = try name_obj.as([]const u8);
    return py.Tuple.from(.{ name, args, kwargs });
}

fn variadicBoxCall(
    _: py.Object,
    a: i64,
    b: i64,
    args: py.Tuple,
    c: i64,
    kwargs: py.Dict,
) !py.OwnedTuple {
    return py.Tuple.from(.{ a, b, args, c, kwargs });
}

const VariadicNewBox = py.Class("VariadicNewBox", "Class exercising variadic __new__ capture.", .{
    .__new__ = py.classmethod(variadicNewBoxNew, .{
        .doc = "Allocate and record captured *args and **kwargs",
        .args = &.{ "*args", "**kwargs" },
    }),
    .summary = py.method(variadicNewBoxSummary, .{ .doc = "Return recorded variadic capture" }),
});

fn variadicNewBoxNew(cls: py.Object, args: py.Tuple, kwargs: py.Dict) !py.OwnedObject {
    var instance = try cls.newInstance(null, null);
    errdefer instance.deinit();
    try instance.setAttr("args", args);
    try instance.setAttr("kwargs", kwargs);
    return instance;
}

fn variadicNewBoxSummary(self: py.Object) !py.OwnedTuple {
    const args_obj = try self.getAttr("args");
    defer args_obj.deinit();
    const kwargs_obj = try self.getAttr("kwargs");
    defer kwargs_obj.deinit();
    const args: py.Tuple = try .fromObject(args_obj.borrow());
    const kwargs: py.Dict = try .fromObject(kwargs_obj.borrow());
    return py.Tuple.from(.{ args, kwargs });
}

// ============================================================================
// Struct-based options parameters
// ============================================================================

const ConnectOptions = struct {
    host: []const u8,
    port: i64 = 5432,
    timeout: f64 = 30.0,
    secure: bool = false,
    user: ?[]const u8 = null,
    note: ?[]const u8,
    label: ?[]const u8 = "guest",
};

fn optionsConnect(target: []const u8, opts: ConnectOptions) !py.OwnedTuple {
    return py.Tuple.from(.{
        target,
        opts.host,
        opts.port,
        opts.timeout,
        opts.secure,
        opts.user,
        opts.note,
        opts.label,
    });
}

const FeatureOptions = struct {
    flag: bool = false,
    mode: []const u8 = "auto",
    level: ?i64 = null,
};

fn optionsMixed(a: i64, b: i64, opts: FeatureOptions) !py.OwnedTuple {
    return py.Tuple.from(.{ a, b, opts.flag, opts.mode, opts.level });
}

fn optionsPositionalOnly(value: i64, opts: FeatureOptions) !py.OwnedTuple {
    return py.Tuple.from(.{ value, opts.flag, opts.mode, opts.level });
}

const KwargsOptions = struct {
    count: i64 = 1,
    label: ?[]const u8 = null,
};

fn optionsKwargs(prefix: []const u8, kwargs: py.Dict, opts: KwargsOptions) !py.OwnedTuple {
    return py.Tuple.from(.{ prefix, opts.count, opts.label, kwargs });
}

const NestedOptions = struct {
    point: Point,
    values: [2]i64 = .{ 1, 2 },
    note: ?[]const u8 = null,
};

fn optionsNested(opts: NestedOptions) !py.OwnedTuple {
    return py.Tuple.from(.{ opts.point, opts.values, opts.note });
}

fn optionsVarargs(a: i64, args: py.Tuple, opts: FeatureOptions) !py.OwnedTuple {
    return py.Tuple.from(.{ a, args, opts.flag, opts.mode, opts.level });
}

const EmptyOptions = struct {};

fn optionsEmpty(_: EmptyOptions) i64 {
    return 123;
}

const ConnectPosOptions = struct {
    host: []const u8,
    port: u16 = 5432,
    server_name: ?[]const u8 = "server",
    trust: bool = true,
    note: ?[]const u8,
};

fn optionsPosConnect(target: []const u8, opts: ConnectPosOptions) !py.OwnedTuple {
    return py.Tuple.from(.{
        target,
        opts.host,
        opts.port,
        opts.server_name,
        opts.trust,
        opts.note,
    });
}

const PosCaptureOptions = struct {
    tag: []const u8 = "tag",
    count: i64 = 1,
};

fn optionsPosCaptures(
    a: i64,
    args: py.Tuple,
    b: i64,
    kwargs: py.Dict,
    opts: PosCaptureOptions,
) !py.OwnedTuple {
    return py.Tuple.from(.{ a, opts.tag, opts.count, args, b, kwargs });
}

fn optionsPosKwOnly(a: i64, b: i64, opts: PosCaptureOptions) !py.OwnedTuple {
    return py.Tuple.from(.{ a, opts.tag, opts.count, b });
}

const PosUnnamedOptions = struct {
    flag: bool = false,
    label: []const u8 = "x",
};

fn optionsPosUnnamed(value: i64, opts: PosUnnamedOptions) !py.OwnedTuple {
    return py.Tuple.from(.{ value, opts.flag, opts.label });
}

const MaybeOptions = struct {
    name: py.Maybe([]const u8),
    nickname: py.Maybe([]const u8) = .{ .value = "fallback" },
    port: py.Maybe(u16) = .unset,
    note: py.Maybe([]const u8) = .none,
    payload: py.Maybe(py.Object),
};

fn maybeStringState(value: py.Maybe([]const u8)) []const u8 {
    return switch (value) {
        .unset => "unset",
        .none => "none",
        .value => |inner| inner,
    };
}

fn maybeIntState(value: py.Maybe(u16)) i64 {
    return switch (value) {
        .unset => -1,
        .none => -2,
        .value => |inner| @intCast(inner),
    };
}

fn maybeObjectState(value: py.Maybe(py.Object)) []const u8 {
    return switch (value) {
        .unset => "unset",
        .none => "none",
        .value => |obj| if (obj.isNone()) "value-none" else "value-object",
    };
}

fn optionsMaybe(opts: MaybeOptions) !py.OwnedTuple {
    return py.Tuple.from(.{
        maybeStringState(opts.name),
        maybeStringState(opts.nickname),
        maybeIntState(opts.port),
        maybeStringState(opts.note),
        maybeObjectState(opts.payload),
    });
}

fn maybeFixedString(value: py.Maybe([]const u8)) []const u8 {
    return maybeStringState(value);
}

fn maybeDefaultString(value: py.Maybe([]const u8)) []const u8 {
    return maybeStringState(value);
}

fn maybeDefaultInt(value: py.Maybe(i64)) i64 {
    return switch (value) {
        .unset => -1,
        .none => -2,
        .value => |inner| inner,
    };
}

fn maybeObjectEcho(value: py.Maybe(py.Object)) py.Maybe(py.Object) {
    return value;
}

fn maybeManualNull() []const u8 {
    const value = py.fromPy(py.Maybe(py.Object), null) catch return "error";
    return maybeObjectState(value);
}

fn maybeHelperFromPy(value: py.Object) ![]const u8 {
    const maybe = try py.fromPy(py.Maybe(py.Object), value.ptr);
    return maybeObjectState(maybe);
}

fn maybeBinaryEcho(value: py.Maybe([]const u8)) py.Maybe([]const u8) {
    return value;
}

fn maybeAllocState(value: py.Maybe(py.Object)) !i64 {
    const raw: ?*py.PyObject = switch (value) {
        .value => |obj| obj.ptr,
        .none => py.none().ptr,
        .unset => null,
    };
    const maybe_bytes = try py.fromPyAlloc(py.Maybe([]u8), raw, py.allocator);
    defer py.freePyAlloc(py.Maybe([]u8), maybe_bytes, py.allocator);
    return switch (maybe_bytes) {
        .unset => -1,
        .none => -2,
        .value => |slice| blk: {
            var sum: i64 = 0;
            for (slice) |byte| sum += byte;
            break :blk sum;
        },
    };
}

const PosBoxOptions = struct {
    value: i64,
    label: []const u8 = "box",
};

const PosScaleOptions = struct {
    factor: i64 = 2,
    offset: i64 = 0,
};

fn optionsPosBoxInit(self: py.Object, opts: PosBoxOptions) !void {
    try self.setAttr("value", opts.value);
    try self.setAttr("label", opts.label);
}

fn optionsPosBoxScale(self: py.Object, opts: PosScaleOptions) !i64 {
    const value_obj = try self.getAttr("value");
    defer value_obj.deinit();
    return @as(i64, try value_obj.as(i64)) * opts.factor + opts.offset;
}

fn optionsPosBoxCall(_: py.Object, opts: PosScaleOptions) i64 {
    return opts.factor * 10 + opts.offset;
}

fn optionsPosBoxClassConnect(cls: py.Object, prefix: []const u8, opts: PosBoxOptions) !py.OwnedTuple {
    const name_obj = try cls.getAttr("__name__");
    defer name_obj.deinit();
    return py.Tuple.from(.{
        try name_obj.as([]const u8),
        prefix,
        opts.value,
        opts.label,
    });
}

fn optionsPosBoxStaticAdd(base: i64, opts: PosScaleOptions) i64 {
    return base + opts.factor + opts.offset;
}

const OptionsPosBox = py.Class("OptionsPosBox", "Class exercising positional-or-keyword options parameters.", .{
    .__init__ = py.method(optionsPosBoxInit, .{
        .doc = "Initialize from positional-or-keyword options",
        .options_param = true,
        .options_positional = true,
    }),
    .scale = py.method(optionsPosBoxScale, .{
        .doc = "Scale the stored value with positional-or-keyword options",
        .options_param = true,
        .options_positional = true,
    }),
    .__call__ = py.method(optionsPosBoxCall, .{
        .doc = "Compute from positional-or-keyword call options",
        .options_param = true,
        .options_positional = true,
    }),
    .class_connect = py.classmethod(optionsPosBoxClassConnect, .{
        .doc = "Return class name, prefix, and positional-or-keyword options",
        .args = &.{"prefix"},
        .options_param = true,
        .options_positional = true,
    }),
    .static_add = py.staticmethod(optionsPosBoxStaticAdd, .{
        .doc = "Add a base value and positional-or-keyword options",
        .args = &.{"base"},
        .options_param = true,
        .options_positional = true,
    }),
});

const PosNewOptions = struct {
    value: i64,
    extra: i64 = 9,
};

fn optionsPosNewboxNew(cls: py.Object, opts: PosNewOptions) !py.OwnedObject {
    var instance = try cls.newInstance(null, null);
    errdefer instance.deinit();
    try instance.setAttr("value", opts.value);
    try instance.setAttr("extra", opts.extra);
    return instance;
}

fn optionsPosNewboxSummary(self: py.Object) !py.OwnedTuple {
    const value_obj = try self.getAttr("value");
    defer value_obj.deinit();
    const extra_obj = try self.getAttr("extra");
    defer extra_obj.deinit();
    return py.Tuple.from(.{ try value_obj.as(i64), try extra_obj.as(i64) });
}

const OptionsPosNewBox = py.Class("OptionsPosNewBox", "Class exercising positional-or-keyword options in __new__.", .{
    .__new__ = py.classmethod(optionsPosNewboxNew, .{
        .doc = "Allocate from positional-or-keyword options",
        .options_param = true,
        .options_positional = true,
    }),
    .summary = py.method(optionsPosNewboxSummary, .{ .doc = "Return stored value and extra" }),
});

const BoxOptions = struct {
    value: i64,
    label: []const u8 = "box",
    scale: ?i64 = null,
};

fn optionsBoxInit(self: py.Object, opts: BoxOptions) !void {
    try self.setAttr("value", opts.value);
    try self.setAttr("label", opts.label);
    try self.setAttr("scale", opts.scale);
}

fn optionsBoxDescribe(self: py.Object) !py.OwnedTuple {
    const value_obj = try self.getAttr("value");
    defer value_obj.deinit();
    const label_obj = try self.getAttr("label");
    defer label_obj.deinit();
    const scale_obj = try self.getAttr("scale");
    defer scale_obj.deinit();
    return py.Tuple.from(.{
        try value_obj.as(i64),
        try label_obj.as([]const u8),
        try scale_obj.as(?i64),
    });
}

const ComputeOptions = struct {
    factor: i64 = 1,
    offset: i64 = 0,
};

fn optionsBoxCompute(self: py.Object, opts: ComputeOptions) !i64 {
    const value_obj = try self.getAttr("value");
    defer value_obj.deinit();
    const value = try value_obj.as(i64);
    return value * opts.factor + opts.offset;
}

fn optionsBoxClassConnect(cls: py.Object, prefix: []const u8, opts: BoxOptions) !py.OwnedTuple {
    const name_obj = try cls.getAttr("__name__");
    defer name_obj.deinit();
    const name = try name_obj.as([]const u8);
    return py.Tuple.from(.{
        name,
        prefix,
        opts.value,
        opts.label,
        opts.scale,
    });
}

const DeltaOptions = struct {
    delta: i64 = 1,
    double: bool = false,
};

fn optionsBoxStaticAdd(base: i64, opts: DeltaOptions) i64 {
    const delta = if (opts.double) opts.delta * 2 else opts.delta;
    return base + delta;
}

const OptionsBox = py.Class("OptionsBox", "Class exercising struct-based options parameters.", .{
    .__init__ = py.method(optionsBoxInit, .{
        .doc = "Initialize from keyword-only options",
        .options_param = true,
    }),
    .describe = py.method(optionsBoxDescribe, .{ .doc = "Return stored value, label, and scale" }),
    .compute = py.method(optionsBoxCompute, .{
        .doc = "Scale and offset the stored value with options",
        .options_param = true,
    }),
    .class_connect = py.classmethod(optionsBoxClassConnect, .{
        .doc = "Return class name, prefix, and options",
        .args = &.{"prefix"},
        .options_param = true,
    }),
    .static_add = py.staticmethod(optionsBoxStaticAdd, .{
        .doc = "Add a base value and an options delta",
        .args = &.{"base"},
        .options_param = true,
    }),
});

const NewBoxOptions = struct {
    value: i64,
    extra: i64 = 9,
};

fn optionsNewBoxNew(cls: py.Object, opts: NewBoxOptions) !py.OwnedObject {
    var instance = try cls.newInstance(null, null);
    errdefer instance.deinit();
    try instance.setAttr("value", opts.value);
    try instance.setAttr("extra", opts.extra);
    return instance;
}

fn optionsNewBoxSummary(self: py.Object) !py.OwnedTuple {
    const value_obj = try self.getAttr("value");
    defer value_obj.deinit();
    const extra_obj = try self.getAttr("extra");
    defer extra_obj.deinit();
    return py.Tuple.from(.{ try value_obj.as(i64), try extra_obj.as(i64) });
}

const OptionsNewBox = py.Class("OptionsNewBox", "Class exercising struct-based options parameters in __new__.", .{
    .__new__ = py.classmethod(optionsNewBoxNew, .{
        .doc = "Allocate from keyword-only options",
        .options_param = true,
    }),
    .summary = py.method(optionsNewBoxSummary, .{ .doc = "Return stored value and extra" }),
});

const CallOptions = struct {
    value: i64,
    multiplier: i64 = 1,
};

fn optionsCallableCall(_: py.Object, opts: CallOptions) i64 {
    return opts.value * opts.multiplier;
}

const OptionsCallable = py.Class(
    "OptionsCallable",
    "Callable class exercising struct-based options parameters in __call__.",
    .{
        .__call__ = py.method(optionsCallableCall, .{
            .doc = "Multiply value by multiplier from keyword-only options",
            .options_param = true,
        }),
    },
);

// Rich comparison binding whose handler returns ?bool; null maps to
// NotImplemented.
const NullableCompare = py.Class("NullableCompare", "Class with a rich compare returning ?bool.", .{
    .__init__ = py.method(nullableCompareInit, .{ .doc = "Initialize value", .args = &.{"value"} }),
    .__eq__ = py.method(nullableCompareEq, .{ .doc = "Compare equality with another NullableCompare" }),
});

fn nullableCompareInit(self: py.Object, value: i64) !void {
    try self.setAttr("value", value);
}

fn nullableCompareValue(obj: py.Object) !i64 {
    const value_obj = try obj.getAttr("value");
    defer value_obj.deinit();
    return value_obj.as(i64);
}

fn nullableCompareEq(self: py.Object, other: py.Object) !?bool {
    if (!NullableCompare.isInstance(other)) return null;
    return (try nullableCompareValue(self)) == (try nullableCompareValue(other));
}

// ============================================================================
// Property descriptors
// ============================================================================

const PropertyState = struct {
    value: i64,
    stored: i64,
};

// py.BaseClass returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const PropertyBox: type = py.BaseClass("PropertyBox", "Class with property descriptors.", .{
    .value = py.property(.{
        .doc = "Read, write, and delete the current value.",
        .get = py.method(propertyGetValue, .{}),
        .set = py.method(propertySetValue, .{}),
        .del = py.method(propertyDeleteValue, .{}),
    }),
    .readonly = py.property(.{
        .doc = "Read-only value derived from the stored value.",
        .get = py.method(propertyGetReadonly, .{}),
    }),
    .writeonly = py.property(.{
        .doc = "Write-only value stored separately.",
        .set = py.method(propertySetWriteonly, .{}),
    }),
    .deleteonly = py.property(.{
        .doc = "Delete-only property; reading or writing raises AttributeError.",
        .del = py.method(propertyDeleteOnly, .{}),
    }),
    .stored = py.property(.{
        .doc = "Return the value written through writeonly.",
        .get = py.method(propertyGetStored, .{}),
    }),
    .fail = py.property(.{
        .doc = "Property whose getter always raises ValueError.",
        .get = py.method(propertyGetFail, .{}),
    }),
}).withPayload(PropertyState);

fn propertyGetValue(self: py.Object) !i64 {
    const state = try PropertyBox.payloadFrom(self);
    return state.value;
}

fn propertySetValue(self: py.Object, value: i64) !void {
    const state = try PropertyBox.payloadFrom(self);
    state.value = value;
}

fn propertyDeleteValue(self: py.Object) !void {
    const state = try PropertyBox.payloadFrom(self);
    state.value = -1;
}

fn propertyGetReadonly(self: py.Object) !i64 {
    const state = try PropertyBox.payloadFrom(self);
    return state.value * 2;
}

fn propertySetWriteonly(self: py.Object, value: i64) !void {
    const state = try PropertyBox.payloadFrom(self);
    state.stored = value;
}

fn propertyDeleteOnly(self: py.Object) !void {
    const state = try PropertyBox.payloadFrom(self);
    state.stored = 42;
}

fn propertyGetStored(self: py.Object) !i64 {
    const state = try PropertyBox.payloadFrom(self);
    return state.stored;
}

fn propertyGetFail(_: py.Object) !i64 {
    return py.raise(.ValueError, "property failure");
}

// Class exercising explicit generated-stub return annotations.
const StubPrecisionBox = py.Class(
    "StubPrecisionBox",
    "Class exercising explicit generated-stub return annotations.",
    .{
        .__repr__ = py.method(stubPrecisionRepr, .{
            .doc = "Return a string representation with an explicit annotation override",
            .returns = "str | bytes",
        }),
        .__str__ = py.method(stubPrecisionStr, .{ .doc = "Return display string" }),
        .count = py.method(stubPrecisionCount, .{
            .doc = "Return a count with an explicit annotation override",
            .returns = "int | str",
        }),
        .token = py.method(stubPrecisionToken, .{
            .doc = "Return self through py.Object with an explicit stub annotation",
            .returns = "StubPrecisionBox",
        }),
        .value = py.property(.{
            .doc = "Property storing py.Object with an explicit getter stub annotation.",
            .get = py.method(stubPrecisionGetValue, .{ .returns = "str | None" }),
            .set = py.method(stubPrecisionSetValue, .{}),
        }),
    },
);

fn stubPrecisionRepr(_: py.Object) !py.OwnedObject {
    return py.Object.from("StubPrecisionBox()");
}

fn stubPrecisionStr(_: py.Object) !py.OwnedObject {
    return py.Object.from("StubPrecisionBox");
}

fn stubPrecisionCount(_: py.Object) i64 {
    return 0;
}

fn stubPrecisionToken(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn stubPrecisionGetValue(self: py.Object) !py.OwnedObject {
    const stored = try self.getAttrOrNull("_value") orelse return py.none().incref();
    return stored;
}

fn stubPrecisionSetValue(self: py.Object, value: py.Object) !void {
    try self.setAttr("_value", value);
}

// ============================================================================
// Payload lifecycle hooks
// ============================================================================

var lifecycle_init_count: usize = 0;
var lifecycle_deinit_count: usize = 0;

const LifecycleState = struct {
    value: i64,

    pub fn init(self: *LifecycleState) void {
        self.value = 7;
        lifecycle_init_count += 1;
    }

    pub fn deinit(self: *LifecycleState) void {
        lifecycle_deinit_count += 1;
        self.* = undefined;
    }
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const LifecycleBox: type = py.Class("LifecycleBox", "Class with payload lifecycle hooks.", .{
    .value = py.property(.{
        .doc = "Read the lifecycle payload value.",
        .get = py.method(lifecycleGetValue, .{}),
    }),
    .set_value = py.method(lifecycleSetValue, .{ .doc = "Set the lifecycle payload value", .args = &.{"value"} }),
}).withPayload(LifecycleState);

fn lifecycleGetValue(self: py.Object) !i64 {
    const state = try LifecycleBox.payloadFrom(self);
    return state.value;
}

fn lifecycleSetValue(self: py.Object, value: i64) !void {
    const state = try LifecycleBox.payloadFrom(self);
    state.value = value;
}

fn getLifecycleInitCount() usize {
    return lifecycle_init_count;
}

fn getLifecycleDeinitCount() usize {
    return lifecycle_deinit_count;
}

fn resetLifecycleCounts() void {
    lifecycle_init_count = 0;
    lifecycle_deinit_count = 0;
}

fn makeLifecycleNew() !py.OwnedObject {
    return LifecycleBox.new();
}

fn makeLifecycleWithPayload(value: i64) !py.OwnedObject {
    return LifecycleBox.newWithPayload(.{ .value = value });
}

// ============================================================================
// Payload GC hooks
// ============================================================================

var gc_init_count: usize = 0;
var gc_clear_count: usize = 0;
var gc_deinit_count: usize = 0;

const GcState = struct {
    ref: ?py.OwnedObject = null,

    pub fn init(self: *GcState) void {
        self.ref = null;
        gc_init_count += 1;
    }

    pub fn deinit(self: *GcState) void {
        py.clearOptional(&self.ref);
        gc_deinit_count += 1;
        self.* = undefined;
    }

    pub fn traverse(self: *GcState, visit: py.VisitProc, arg: py.VisitArg) c_int {
        return py.visitOptional(self.ref, visit, arg);
    }

    pub fn clear(self: *GcState) void {
        py.clearOptional(&self.ref);
        gc_clear_count += 1;
    }
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const GcBox: type = py.BaseClass("GcBox", "Class with GC-aware payload references.", .{
    .set_ref = py.method(gcboxSetRef, .{ .doc = "Store an owned Python reference", .args = &.{"value"} }),
    .get_ref = py.method(gcboxGetRef, .{ .doc = "Return the stored Python reference or None" }),
}).withPayload(GcState);

fn gcboxSetRef(self: py.Object, value: py.Object) !void {
    const state = try GcBox.payloadFrom(self);
    const next = value.incref();
    const old = state.ref;
    state.ref = next;
    if (old) |obj| obj.deinit();
}

fn gcboxGetRef(self: py.Object) !?py.OwnedObject {
    const state = try GcBox.payloadFrom(self);
    if (state.ref) |obj| return obj.incref();
    return null;
}

fn getGcInitCount() usize {
    return gc_init_count;
}

fn getGcClearCount() usize {
    return gc_clear_count;
}

fn getGcDeinitCount() usize {
    return gc_deinit_count;
}

fn resetGcCounts() void {
    gc_init_count = 0;
    gc_clear_count = 0;
    gc_deinit_count = 0;
}

// ============================================================================
// Higher-level Visitor traverse hooks (bool and error-returning forms)
// ============================================================================

var visitor_gc_init_count: usize = 0;
var visitor_gc_traverse_count: usize = 0;
var visitor_gc_clear_count: usize = 0;
var visitor_gc_deinit_count: usize = 0;

const VisitorGcState = struct {
    ref: ?py.OwnedObject = null,

    pub fn init(self: *VisitorGcState) void {
        self.ref = null;
        visitor_gc_init_count += 1;
    }

    pub fn deinit(self: *VisitorGcState) void {
        py.clearOptional(&self.ref);
        visitor_gc_deinit_count += 1;
        self.* = undefined;
    }

    pub fn traverse(self: *VisitorGcState, visitor: py.Visitor) bool {
        visitor_gc_traverse_count += 1;
        return visitor.visitOptional(self.ref);
    }

    pub fn clear(self: *VisitorGcState) void {
        py.clearOptional(&self.ref);
        visitor_gc_clear_count += 1;
    }
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const VisitorGcBox: type = py.BaseClass("VisitorGcBox", "Class with a Visitor<bool> GC payload hook.", .{
    .set_ref = py.method(visitorGcBoxSetRef, .{ .doc = "Store an owned Python reference", .args = &.{"value"} }),
    .get_ref = py.method(visitorGcBoxGetRef, .{ .doc = "Return the stored Python reference or None" }),
}).withPayload(VisitorGcState);

fn visitorGcBoxSetRef(self: py.Object, value: py.Object) !void {
    const state = try VisitorGcBox.payloadFrom(self);
    const next = value.incref();
    const old = state.ref;
    state.ref = next;
    if (old) |obj| obj.deinit();
}

fn visitorGcBoxGetRef(self: py.Object) !?py.OwnedObject {
    const state = try VisitorGcBox.payloadFrom(self);
    if (state.ref) |obj| return obj.incref();
    return null;
}

fn getVisitorGcInitCount() usize {
    return visitor_gc_init_count;
}

fn getVisitorGcTraverseCount() usize {
    return visitor_gc_traverse_count;
}

fn getVisitorGcClearCount() usize {
    return visitor_gc_clear_count;
}

fn getVisitorGcDeinitCount() usize {
    return visitor_gc_deinit_count;
}

fn resetVisitorGcCounts() void {
    visitor_gc_init_count = 0;
    visitor_gc_traverse_count = 0;
    visitor_gc_clear_count = 0;
    visitor_gc_deinit_count = 0;
}

var visitor_err_init_count: usize = 0;
var visitor_err_traverse_count: usize = 0;
var visitor_err_clear_count: usize = 0;
var visitor_err_deinit_count: usize = 0;

const VisitorErrState = struct {
    ref: ?py.OwnedObject = null,

    pub fn init(self: *VisitorErrState) void {
        self.ref = null;
        visitor_err_init_count += 1;
    }

    pub fn deinit(self: *VisitorErrState) void {
        py.clearOptional(&self.ref);
        visitor_err_deinit_count += 1;
        self.* = undefined;
    }

    pub fn traverse(self: *VisitorErrState, visitor: py.Visitor) py.VisitError!void {
        visitor_err_traverse_count += 1;
        try visitor.visitOptionalOrError(self.ref);
    }

    pub fn clear(self: *VisitorErrState) void {
        py.clearOptional(&self.ref);
        visitor_err_clear_count += 1;
    }
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const VisitorErrBox: type = py.BaseClass("VisitorErrBox", "Class with a Visitor error-returning GC payload hook.", .{
    .set_ref = py.method(visitorErrBoxSetRef, .{ .doc = "Store an owned Python reference", .args = &.{"value"} }),
    .get_ref = py.method(visitorErrBoxGetRef, .{ .doc = "Return the stored Python reference or None" }),
}).withPayload(VisitorErrState);

fn visitorErrBoxSetRef(self: py.Object, value: py.Object) !void {
    const state = try VisitorErrBox.payloadFrom(self);
    const next = value.incref();
    const old = state.ref;
    state.ref = next;
    if (old) |obj| obj.deinit();
}

fn visitorErrBoxGetRef(self: py.Object) !?py.OwnedObject {
    const state = try VisitorErrBox.payloadFrom(self);
    if (state.ref) |obj| return obj.incref();
    return null;
}

fn getVisitorErrInitCount() usize {
    return visitor_err_init_count;
}

fn getVisitorErrTraverseCount() usize {
    return visitor_err_traverse_count;
}

fn getVisitorErrClearCount() usize {
    return visitor_err_clear_count;
}

fn getVisitorErrDeinitCount() usize {
    return visitor_err_deinit_count;
}

fn resetVisitorErrCounts() void {
    visitor_err_init_count = 0;
    visitor_err_traverse_count = 0;
    visitor_err_clear_count = 0;
    visitor_err_deinit_count = 0;
}

// ============================================================================
// Non-struct payload and custom __new__ payload hooks
// ============================================================================

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const IntBox: type = py.Class("IntBox", "Class with an integer payload.", .{
    .__init__ = py.method(intboxInit, .{ .doc = "Initialize payload value", .args = &.{"value"} }),
    .get = py.method(intboxGet, .{ .doc = "Return payload value" }),
    .set = py.method(intboxSet, .{ .doc = "Set payload value", .args = &.{"value"} }),
}).withPayload(i64);

fn intboxInit(self: py.Object, value: i64) !void {
    const state = try IntBox.payloadFrom(self);
    state.* = value;
}

fn intboxGet(self: py.Object) !i64 {
    const state = try IntBox.payloadFrom(self);
    return state.*;
}

fn intboxSet(self: py.Object, value: i64) !void {
    const state = try IntBox.payloadFrom(self);
    state.* = value;
}

var newpayload_deinit_count: usize = 0;

const NewPayloadState = struct {
    value: i64,

    pub fn deinit(self: *NewPayloadState) void {
        newpayload_deinit_count += 1;
        self.* = undefined;
    }
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const NewPayloadBox: type = py.Class("NewPayloadBox", "Class with custom __new__ and payload deinit.", .{
    .__new__ = py.classmethod(
        newPayloadNew,
        .{ .doc = "Allocate and initialize the payload", .args = &.{"value"} },
    ),
    .get = py.method(newPayloadGet, .{ .doc = "Return payload value" }),
}).withPayload(NewPayloadState);

fn newPayloadNew(cls: py.Object, value: i64) !py.OwnedObject {
    var instance = try cls.newInstance(null, null);
    errdefer instance.deinit();
    const state = try NewPayloadBox.payloadFrom(instance.borrow());
    state.* = .{ .value = value };
    return instance;
}

fn newPayloadGet(self: py.Object) !i64 {
    const state = try NewPayloadBox.payloadFrom(self);
    return state.value;
}

fn getNewPayloadDeinitCount() usize {
    return newpayload_deinit_count;
}

fn resetNewPayloadCounts() void {
    newpayload_deinit_count = 0;
}

// Class for classmethod/staticmethod testing
const MethodKinds = py.Class("MethodKinds", "Class for classmethod/staticmethod testing.", .{
    .class_name = py.classmethod(methodkindsClassName, .{ .doc = "Return class name" }),
    .sum = py.staticmethod(methodkindsSum, .{ .doc = "Add two integers" }),
});

fn methodkindsClassName(cls: py.Object) ![]const u8 {
    const name_obj = try cls.getAttr("__name__");
    defer name_obj.deinit();
    return name_obj.as([]const u8);
}

fn methodkindsSum(a: i64, b: i64) i64 {
    return a + b;
}

// Callable class for __call__ testing
const CallableAdder = py.Class("CallableAdder", "Callable class for __call__ testing.", .{
    .__call__ = py.method(callableAdd, .{ .doc = "Add value with optional extra", .args = &.{ "value", "extra" } }),
});

fn callableAdd(_: py.Object, value: i64, extra: ?i64) i64 {
    return value + (extra orelse 0);
}

// Dunder basics for __repr__/__str__/__len__/__hash__/__bool__
const DunderBasics = py.Class("DunderBasics", "Class for dunder basics testing.", .{
    .__repr__ = py.method(dunderRepr, .{ .doc = "Return repr string" }),
    .__str__ = py.method(dunderStr, .{ .doc = "Return display string" }),
    .__len__ = py.method(dunderLen, .{ .doc = "Return length value" }),
    .__hash__ = py.method(dunderHash, .{ .doc = "Return hash value" }),
    .__bool__ = py.method(dunderBool, .{ .doc = "Return truthiness" }),
});

fn dunderValue(self: py.Object) !i64 {
    const value_obj = try self.getAttrOrNull("value") orelse return 0;

    defer value_obj.deinit();
    return value_obj.as(i64);
}

fn dunderRepr(self: py.Object) !py.OwnedObject {
    const value: i64 = try dunderValue(self);
    var buffer: [64]u8 = undefined;
    const text = std.mem.print(&buffer, "DunderBasics({d})", .{value}) catch {
        return py.raise(.RuntimeError, "formatting failed");
    };
    return .from(text);
}

fn dunderStr(self: py.Object) !py.OwnedObject {
    const value: i64 = try dunderValue(self);
    var buffer: [80]u8 = undefined;
    const text = std.mem.print(&buffer, "DunderBasics value={d}", .{value}) catch {
        return py.raise(.RuntimeError, "formatting failed");
    };
    return .from(text);
}

fn dunderLen(self: py.Object) !i64 {
    const value: i64 = try dunderValue(self);
    if (value < 0) {
        return py.raise(.ValueError, "length must be non-negative");
    }
    return value;
}

fn dunderHash(self: py.Object) !i64 {
    return dunderValue(self);
}

fn dunderBool(self: py.Object) !bool {
    const value: i64 = try dunderValue(self);
    return value != 0;
}

// Subscript operations
const SubscriptBox = py.Class("SubscriptBox", "Class for subscript testing.", .{
    .__getitem__ = py.method(subscriptGet, .{ .doc = "Get item by key" }),
    .__setitem__ = py.method(subscriptSet, .{ .doc = "Set item by key" }),
    .__delitem__ = py.method(subscriptDel, .{ .doc = "Delete item by key" }),
});

fn subscriptGet(self: py.Object, key: []const u8) !i64 {
    const store_obj = try self.getAttrOrNull("_store") orelse {
        return py.raise(.KeyError, "missing key");
    };
    defer store_obj.deinit();
    const store: py.Dict = try .fromObject(store_obj.borrow());
    const item = try store.getItem(key);
    if (item == null) return py.raise(.KeyError, "missing key");
    return item.?.as(i64);
}

fn subscriptSet(self: py.Object, key: []const u8, value: i64) !void {
    const store_obj = try self.getAttrOrNull("_store") orelse {
        var dict: py.OwnedDict = try .init();
        defer dict.deinit();
        try self.setAttr("_store", dict.obj);
        return dict.setItem(key, value);
    };
    defer store_obj.deinit();
    const store: py.Dict = try .fromObject(store_obj.borrow());
    try store.setItem(key, value);
}

fn subscriptDel(self: py.Object, key: []const u8) !void {
    const store_obj = try self.getAttrOrNull("_store") orelse {
        return py.raise(.KeyError, "missing key");
    };
    defer store_obj.deinit();
    const result = try store_obj.callMethod("__delitem__", .{key});
    result.deinit();
}

// Comparison operators
const ComparePoint = py.Class("ComparePoint", "Class for comparison operator testing.", .{
    .__eq__ = py.method(pointEq, .{ .doc = "Compare equality" }),
    .__lt__ = py.method(pointLt, .{ .doc = "Compare less-than" }),
    .__le__ = py.method(pointLe, .{ .doc = "Compare less-or-equal" }),
    .__gt__ = py.method(pointGt, .{ .doc = "Compare greater-than" }),
    .__ge__ = py.method(pointGe, .{ .doc = "Compare greater-or-equal" }),
    .__ne__ = py.method(pointNe, .{ .doc = "Compare not-equal" }),
});

fn pointValue(obj: py.Object) !i64 {
    const value_obj = try obj.getAttr("value");
    defer value_obj.deinit();
    return value_obj.as(i64);
}

fn pointEq(self: py.Object, other: py.Object) !bool {
    return (try pointValue(self)) == (try pointValue(other));
}

fn pointLt(self: py.Object, other: py.Object) !bool {
    return (try pointValue(self)) < (try pointValue(other));
}

fn pointLe(self: py.Object, other: py.Object) !bool {
    return (try pointValue(self)) <= (try pointValue(other));
}

fn pointGt(self: py.Object, other: py.Object) !bool {
    return (try pointValue(self)) > (try pointValue(other));
}

fn pointGe(self: py.Object, other: py.Object) !bool {
    return (try pointValue(self)) >= (try pointValue(other));
}

fn pointNe(self: py.Object, other: py.Object) !bool {
    return (try pointValue(self)) != (try pointValue(other));
}

// Numeric operators
const NumberBox = py.Class("NumberBox", "Class for numeric operator testing.", .{
    .__add__ = py.method(numberAdd, .{ .doc = "Add two boxes" }),
    .__sub__ = py.method(numberSub, .{ .doc = "Subtract two boxes" }),
    .__mul__ = py.method(numberMul, .{ .doc = "Multiply by a factor" }),
    .__truediv__ = py.method(numberTruediv, .{ .doc = "Divide by a factor" }),
    .__floordiv__ = py.method(numberFloordiv, .{ .doc = "Floor divide by a factor" }),
    .__mod__ = py.method(numberMod, .{ .doc = "Modulo by a factor" }),
    .__pow__ = py.method(numberPow, .{ .doc = "Raise to a power" }),
    .__divmod__ = py.method(numberDivmod, .{ .doc = "Divmod with a divisor" }),
    .__matmul__ = py.method(numberMatmul, .{ .doc = "Matrix multiply" }),
    .__neg__ = py.method(numberNeg, .{ .doc = "Negate value" }),
    .__pos__ = py.method(numberPos, .{ .doc = "Positive value" }),
    .__abs__ = py.method(numberAbs, .{ .doc = "Absolute value" }),
    .__invert__ = py.method(numberInvert, .{ .doc = "Bitwise invert" }),
    .__and__ = py.method(numberAnd, .{ .doc = "Bitwise and" }),
    .__or__ = py.method(numberOr, .{ .doc = "Bitwise or" }),
    .__xor__ = py.method(numberXor, .{ .doc = "Bitwise xor" }),
    .__lshift__ = py.method(numberLshift, .{ .doc = "Left shift" }),
    .__rshift__ = py.method(numberRshift, .{ .doc = "Right shift" }),
    .__int__ = py.method(numberInt, .{ .doc = "Convert to int" }),
    .__float__ = py.method(numberFloat, .{ .doc = "Convert to float" }),
    .__index__ = py.method(numberIndex, .{ .doc = "Convert to index" }),
    .__iadd__ = py.method(numberIadd, .{ .doc = "In-place add" }),
    .__isub__ = py.method(numberIsub, .{ .doc = "In-place subtract" }),
    .__imul__ = py.method(numberImul, .{ .doc = "In-place multiply" }),
    .__itruediv__ = py.method(numberItruediv, .{ .doc = "In-place true divide" }),
    .__ifloordiv__ = py.method(numberIfloordiv, .{ .doc = "In-place floor divide" }),
    .__imod__ = py.method(numberImod, .{ .doc = "In-place modulo" }),
    .__ipow__ = py.method(numberIpow, .{ .doc = "In-place power" }),
    .__iand__ = py.method(numberIand, .{ .doc = "In-place and" }),
    .__ior__ = py.method(numberIor, .{ .doc = "In-place or" }),
    .__ixor__ = py.method(numberIxor, .{ .doc = "In-place xor" }),
    .__ilshift__ = py.method(numberIlshift, .{ .doc = "In-place left shift" }),
    .__irshift__ = py.method(numberIrshift, .{ .doc = "In-place right shift" }),
    .__imatmul__ = py.method(numberImatmul, .{ .doc = "In-place matrix multiply" }),
});

fn numberValue(obj: py.Object) !i64 {
    const value_obj = try obj.getAttr("value");
    defer value_obj.deinit();
    return value_obj.as(i64);
}

fn numberAdd(self: py.Object, other: py.Object) !i64 {
    return (try numberValue(self)) + (try numberValue(other));
}

fn numberSub(self: py.Object, other: py.Object) !i64 {
    return (try numberValue(self)) - (try numberValue(other));
}

fn numberMul(self: py.Object, factor: i64) !i64 {
    return (try numberValue(self)) * factor;
}

fn numberTruediv(self: py.Object, divisor: f64) !f64 {
    if (divisor == 0) return py.raise(.ZeroDivisionError, "division by zero");
    return @as(f64, @floatFromInt(try numberValue(self))) / divisor;
}

fn numberFloordiv(self: py.Object, divisor: i64) !i64 {
    if (divisor == 0) return py.raise(.ZeroDivisionError, "division by zero");
    return @divFloor(try numberValue(self), divisor);
}

fn numberMod(self: py.Object, divisor: i64) !i64 {
    if (divisor == 0) return py.raise(.ZeroDivisionError, "division by zero");
    return @mod(try numberValue(self), divisor);
}

fn numberPow(self: py.Object, exponent: i64, mod: ?i64) !i64 {
    if (exponent < 0) return py.raise(.ValueError, "negative exponent");
    var result: i64 = 1;
    var base: i64 = try numberValue(self);
    var exp: i64 = exponent;

    if (mod) |modulus| {
        if (modulus == 0) return py.raise(.ZeroDivisionError, "pow() modulus is zero");
        base = @mod(base, modulus);
        result = @mod(result, modulus);
        while (exp > 0) : (exp >>= 1) {
            if ((exp & 1) != 0) result = @mod(result * base, modulus);
            base = @mod(base * base, modulus);
        }
        return result;
    }

    while (exp > 0) : (exp >>= 1) {
        if ((exp & 1) != 0) result *= base;
        base *= base;
    }
    return result;
}

fn numberDivmod(self: py.Object, divisor: i64) !py.OwnedTuple {
    if (divisor == 0) return py.raise(.ZeroDivisionError, "division by zero");
    const value: i64 = try numberValue(self);
    const quotient: i64 = @divFloor(value, divisor);
    const remainder: i64 = @mod(value, divisor);
    var out: py.OwnedTuple = try .init(2);
    errdefer out.deinit();
    try out.set(0, quotient);
    try out.set(1, remainder);
    return out;
}

fn numberMatmul(self: py.Object, other: py.Object) !i64 {
    return (try numberValue(self)) * (try numberValue(other));
}

fn numberNeg(self: py.Object) !i64 {
    return -(try numberValue(self));
}

fn numberPos(self: py.Object) !i64 {
    return numberValue(self);
}

fn numberAbs(self: py.Object) !i64 {
    const value: i64 = try numberValue(self);
    if (value == std.math.minInt(i64)) {
        return py.raise(.OverflowError, "absolute value overflow");
    }
    return if (value < 0) -value else value;
}

fn numberInvert(self: py.Object) !i64 {
    return ~(try numberValue(self));
}

fn numberAnd(self: py.Object, other: i64) !i64 {
    return (try numberValue(self)) & other;
}

fn numberOr(self: py.Object, other: i64) !i64 {
    return (try numberValue(self)) | other;
}

fn numberXor(self: py.Object, other: i64) !i64 {
    return (try numberValue(self)) ^ other;
}

fn numberLshift(self: py.Object, amount: i64) !i64 {
    if (amount < 0) return py.raise(.ValueError, "negative shift count");
    if (amount > 63) return py.raise(.OverflowError, "shift count out of range");
    const shift: u6 = @intCast(amount);
    return (try numberValue(self)) << shift;
}

fn numberRshift(self: py.Object, amount: i64) !i64 {
    if (amount < 0) return py.raise(.ValueError, "negative shift count");
    if (amount > 63) return py.raise(.OverflowError, "shift count out of range");
    const shift: u6 = @intCast(amount);
    return (try numberValue(self)) >> shift;
}

fn numberInt(self: py.Object) !i64 {
    return numberValue(self);
}

fn numberFloat(self: py.Object) !f64 {
    return @floatFromInt(try numberValue(self));
}

fn numberIndex(self: py.Object) !i64 {
    return numberValue(self);
}

fn setNumberValue(self: py.Object, value: i64) !void {
    try self.setAttr("value", value);
}

fn numberIadd(self: py.Object, other: i64) !py.OwnedObject {
    const next: i64 = (try numberValue(self)) + other;
    try setNumberValue(self, next);
    return self.incref();
}

fn numberIsub(self: py.Object, other: i64) !py.OwnedObject {
    const next: i64 = (try numberValue(self)) - other;
    try setNumberValue(self, next);
    return self.incref();
}

fn numberImul(self: py.Object, other: i64) !py.OwnedObject {
    const next: i64 = (try numberValue(self)) * other;
    try setNumberValue(self, next);
    return self.incref();
}

fn numberItruediv(self: py.Object, other: i64) !py.OwnedObject {
    if (other == 0) return py.raise(.ZeroDivisionError, "division by zero");
    const next: i64 = @divTrunc(try numberValue(self), other);
    try setNumberValue(self, next);
    return self.incref();
}

fn numberIfloordiv(self: py.Object, other: i64) !py.OwnedObject {
    if (other == 0) return py.raise(.ZeroDivisionError, "division by zero");
    const next: i64 = @divFloor(try numberValue(self), other);
    try setNumberValue(self, next);
    return self.incref();
}

fn numberImod(self: py.Object, other: i64) !py.OwnedObject {
    if (other == 0) return py.raise(.ZeroDivisionError, "division by zero");
    const next: i64 = @mod(try numberValue(self), other);
    try setNumberValue(self, next);
    return self.incref();
}

fn numberIpow(self: py.Object, exponent: i64, mod: ?i64) !py.OwnedObject {
    const next: i64 = try numberPow(self, exponent, mod);
    try setNumberValue(self, next);
    return self.incref();
}

fn numberIand(self: py.Object, other: i64) !py.OwnedObject {
    const next: i64 = (try numberValue(self)) & other;
    try setNumberValue(self, next);
    return self.incref();
}

fn numberIor(self: py.Object, other: i64) !py.OwnedObject {
    const next: i64 = (try numberValue(self)) | other;
    try setNumberValue(self, next);
    return self.incref();
}

fn numberIxor(self: py.Object, other: i64) !py.OwnedObject {
    const next: i64 = (try numberValue(self)) ^ other;
    try setNumberValue(self, next);
    return self.incref();
}

fn numberIlshift(self: py.Object, amount: i64) !py.OwnedObject {
    const next: i64 = try numberLshift(self, amount);
    try setNumberValue(self, next);
    return self.incref();
}

fn numberIrshift(self: py.Object, amount: i64) !py.OwnedObject {
    const next: i64 = try numberRshift(self, amount);
    try setNumberValue(self, next);
    return self.incref();
}

fn numberImatmul(self: py.Object, other: py.Object) !py.OwnedObject {
    const next: i64 = try numberMatmul(self, other);
    try setNumberValue(self, next);
    return self.incref();
}

// Context manager methods
const ContextLock = py.Class("ContextLock", "Class for context manager testing.", .{
    .__enter__ = py.method(contextEnter, .{ .doc = "Enter context" }),
    .__exit__ = py.method(contextExit, .{ .doc = "Exit context" }),
});

fn contextEnter(self: py.Object) !py.OwnedObject {
    try self.setAttr("entered", true);
    return self.incref();
}

fn contextExit(
    self: py.Object,
    _: ?py.Object,
    _: ?py.Object,
    _: ?py.Object,
) !bool {
    try self.setAttr("exited", true);
    return false;
}

// Iterator methods
const IterCounter = py.Class("IterCounter", "Class for iterator slot testing.", .{
    .__iter__ = py.method(itercounterIter, .{ .doc = "Return iterator" }),
    .__next__ = py.method(itercounterNext, .{ .doc = "Return next value" }),
});

fn itercounterIter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn itercounterNext(self: py.Object) !i64 {
    const limit_obj = try self.getAttrOrNull("limit") orelse {
        return py.raise(.StopIteration, "iteration complete");
    };
    defer limit_obj.deinit();
    const limit: i64 = try limit_obj.as(i64);

    var current: i64 = 0;
    if (try self.getAttrOrNull("current")) |current_obj| {
        defer current_obj.deinit();
        current = try current_obj.as(i64);
    }

    if (current >= limit) return py.raise(.StopIteration, "iteration complete");

    try self.setAttr("current", current + 1);
    return current;
}

// Async protocol methods
const AwaitableState = struct {
    value: i64 = 0,
    stop_async: bool = false,
    done: bool = false,
};

// py.BaseClass returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const AwaitableValue: type = py.BaseClass("AwaitableValue", "Class for __await__ slot testing.", .{
    .__init__ = py.method(awaitableInit, .{ .doc = "Initialize the awaited value", .args = &.{"value"} }),
    .__await__ = py.method(awaitableAwait, .{ .doc = "Return the await iterator" }),
    .__iter__ = py.method(awaitableIter, .{ .doc = "Return the await iterator" }),
    .__next__ = py.method(awaitableNext, .{ .doc = "Complete the await with a final value" }),
}).withPayload(AwaitableState);

fn awaitableInit(self: py.Object, value: i64) !void {
    const state = try AwaitableValue.payloadFrom(self);
    state.* = .{ .value = value };
}

fn awaitableAwait(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn awaitableIter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn awaitableNext(self: py.Object) !i64 {
    const state = try AwaitableValue.payloadFrom(self);
    if (state.done) return py.raise(.StopIteration, "");
    state.done = true;
    if (state.stop_async) return py.raise(.StopAsyncIteration, "");
    const value_obj: py.OwnedObject = try .from(state.value);
    defer value_obj.deinit();
    return py.raiseObject(.StopIteration, value_obj.ptr);
}

const AsyncCounterState = struct {
    limit: i64 = 0,
    current: i64 = 0,
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const AsyncCounter: type = py.Class("AsyncCounter", "Class for async iterator slot testing.", .{
    .__init__ = py.method(
        asyncCounterInit,
        .{ .doc = "Initialize the counter limit", .args = &.{"limit"} },
    ),
    .__aiter__ = py.method(asyncCounterAiter, .{ .doc = "Return the async iterator" }),
    .__anext__ = py.method(asyncCounterAnext, .{ .doc = "Return an awaitable for the next value" }),
}).withPayload(AsyncCounterState);

fn asyncCounterInit(self: py.Object, limit: i64) !void {
    const state = try AsyncCounter.payloadFrom(self);
    state.* = .{ .limit = limit };
}

fn asyncCounterAiter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn asyncCounterAnext(self: py.Object) !py.OwnedObject {
    const state = try AsyncCounter.payloadFrom(self);
    if (state.current >= state.limit) {
        return AwaitableValue.newWithPayload(.{ .stop_async = true });
    }
    const value = state.current;
    state.current += 1;
    return AwaitableValue.newWithPayload(.{ .value = value });
}

const SendAwaitableState = struct {
    value: i64 = 0,
    yields_left: i64 = 0,
    yielded_value: ?i64 = null,
    fail: bool = false,
    send_calls: i64 = 0,
    next_calls: i64 = 0,
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const SendAwaitable: type = py.Class(
    "SendAwaitable",
    "Awaitable iterator driven by the Py_am_send slot.",
    .{
        .__init__ = py.method(sendAwaitableInit, .{
            .doc = "Initialize value, yields, error flag, and yielded payload",
            .args = &.{ "value", "yields", "fail", "yielded" },
        }),
        .__await__ = py.method(sendAwaitableAwait, .{ .doc = "Return the await iterator" }),
        .__iter__ = py.method(sendAwaitableIter, .{ .doc = "Return the await iterator" }),
        .__next__ = py.method(sendAwaitableNext, .{ .doc = "Fallback stepping via __next__" }),
        .__send__ = py.method(sendAwaitableSend, .{ .doc = "Advance the awaitable with Py_am_send" }),
        .send_calls = py.method(sendAwaitableSendCalls, .{ .doc = "Return the number of am_send calls" }),
        .next_calls = py.method(sendAwaitableNextCalls, .{ .doc = "Return the number of __next__ calls" }),
    },
).withPayload(SendAwaitableState);

fn sendAwaitableInit(self: py.Object, value: i64, yields: i64, fail: bool, yielded: ?i64) !void {
    const state = try SendAwaitable.payloadFrom(self);
    state.* = .{
        .value = value,
        .yields_left = yields,
        .yielded_value = yielded,
        .fail = fail,
    };
}

fn sendAwaitableAwait(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn sendAwaitableIter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn sendFallbackNext(_: py.Object) !i64 {
    return py.raise(.RuntimeError, "__send__ slot was not used");
}

fn sendAwaitableSend(self: *SendAwaitableState, _: py.Object) py.PyError!py.SendResult(?i64) {
    self.send_calls += 1;
    if (self.fail) return py.raise(.ValueError, "send failed");
    if (self.yields_left > 0) {
        self.yields_left -= 1;
        return .{ .yielded = self.yielded_value };
    }
    return .{ .returned = self.value };
}

fn sendAwaitableNext(self: py.Object) py.PyError!?i64 {
    const state = try SendAwaitable.payloadFrom(self);
    state.next_calls += 1;
    if (state.fail) return py.raise(.ValueError, "send failed");
    if (state.yields_left > 0) {
        state.yields_left -= 1;
        return state.yielded_value;
    }
    const value_obj: py.OwnedObject = try .from(state.value);
    defer value_obj.deinit();
    return py.raiseObject(.StopIteration, value_obj.ptr);
}

fn sendAwaitableSendCalls(self: py.Object) !i64 {
    const state = try SendAwaitable.payloadFrom(self);
    return state.send_calls;
}

fn sendAwaitableNextCalls(self: py.Object) !i64 {
    const state = try SendAwaitable.payloadFrom(self);
    return state.next_calls;
}

const SendEcho = py.Class("SendEcho", "Class for py.Object receiver am_send testing.", .{
    .__send__ = py.method(sendEchoSend, .{ .doc = "Echo the sent value through am_send" }),
    .__iter__ = py.method(sendEchoIter, .{ .doc = "Return the iterator" }),
    .__next__ = py.method(sendFallbackNext, .{ .doc = "Fail if the send slot is bypassed" }),
});

fn sendEchoSend(self: py.Object, value: py.Object) py.SendResult(py.Object) {
    _ = self;
    return .{ .returned = value };
}

fn sendEchoIter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

const SendOptionalEcho = py.Class("SendOptionalEcho", "Class for ?py.Object receiver am_send testing.", .{
    .__send__ = py.method(sendOptionalEchoSend, .{ .doc = "Echo the sent value through am_send" }),
    .__iter__ = py.method(sendEchoIter, .{ .doc = "Return the iterator" }),
    .__next__ = py.method(sendFallbackNext, .{ .doc = "Fail if the send slot is bypassed" }),
});

fn sendOptionalEchoSend(self: ?py.Object, value: py.Object) py.PyError!py.SendResult(py.Object) {
    _ = self;
    return .{ .returned = value };
}

// Contains methods
const ContainsBox = py.Class("ContainsBox", "Class for __contains__ testing.", .{
    .__contains__ = py.method(containsCheck, .{ .doc = "Check membership" }),
});

fn containsCheck(self: py.Object, value: i64) !bool {
    const items_obj = try self.getAttrOrNull("items") orelse return false;
    defer items_obj.deinit();

    const items: py.List = try .fromObject(items_obj.borrow());
    const count: usize = try items.len();
    for (0..count) |i| {
        const item = try items.get(i);
        const item_value: i64 = try item.as(i64);
        if (item_value == value) return true;
    }
    return false;
}

// __init__ methods
const InitBox = py.Class("InitBox", "Class for __init__ slot testing.", .{
    .__init__ = py.method(initboxInit, .{ .doc = "Initialize with a value" }),
});

fn initboxInit(self: py.Object, value: i64) !void {
    try self.setAttr("value", value);
}

// Attribute access methods
const AttrAccessBox = py.Class("AttrAccessBox", "Class for __getattribute__/__getattr__ testing.", .{
    .__getattribute__ = py.method(attrGetattribute, .{ .doc = "Custom attribute access" }),
    .__getattr__ = py.method(attrGetattr, .{ .doc = "Fallback attribute access" }),
});

fn attrGetattribute(self: py.Object, name: py.Object) !py.OwnedObject {
    const name_slice = try name.unicodeSlice();
    if (std.mem.eql(u8, name_slice, "shadowed")) {
        return .from("shadowed");
    }

    return self.genericGetAttr(name);
}

fn attrGetattr(_: py.Object, name: []const u8) !py.OwnedObject {
    var buffer: [64]u8 = undefined;
    const text = std.mem.print(&buffer, "missing:{s}", .{name}) catch "missing";
    return .from(text);
}

const AttrSetBox = py.Class("AttrSetBox", "Class for __setattr__/__delattr__ testing.", .{
    .__setattr__ = py.method(attrSetattr, .{ .doc = "Set attribute" }),
    .__delattr__ = py.method(attrDelattr, .{ .doc = "Delete attribute" }),
});

fn attrSetattr(self: py.Object, name: py.Object, value: py.Object) !void {
    try self.genericSetAttr(name, value);
}

fn attrDelattr(self: py.Object, name: py.Object) !void {
    try self.genericDelAttr(name);
}

// Descriptor methods
const DescriptorBox = py.Class("DescriptorBox", "Class for __get__/__set__/__delete__ testing.", .{
    .__get__ = py.method(descriptorGet, .{ .doc = "Descriptor get" }),
    .__set__ = py.method(descriptorSet, .{ .doc = "Descriptor set" }),
    .__delete__ = py.method(descriptorDelete, .{ .doc = "Descriptor delete" }),
});

fn descriptorGet(self: py.Object, obj: ?py.Object, owner: ?py.Object) !py.OwnedObject {
    _ = owner;
    if (obj == null) return self.incref();
    if (try self.getAttrOrNull("_value")) |value_obj| return value_obj;
    return .from("unset");
}

fn descriptorSet(self: py.Object, _: py.Object, value: py.Object) !void {
    try self.setAttr("_value", value);
}

fn descriptorDelete(self: py.Object, _: py.Object) !void {
    const name_obj: py.OwnedObject = try .from("_value");
    defer name_obj.deinit();
    try self.genericDelAttr(name_obj.borrow());
}

// __new__ methods
const NewBox = py.Class("NewBox", "Class for __new__ slot testing.", .{
    .__new__ = py.classmethod(newboxNew, .{ .doc = "Allocate and initialize instance", .args = &.{"value"} }),
});

fn newboxNew(cls: py.Object, value: i64) !py.OwnedObject {
    var instance = try cls.newInstance(null, null);
    errdefer instance.deinit();
    try instance.setAttr("value", value);
    return instance;
}

// __del__ methods
const DelBox = py.Class("DelBox", "Class for __del__ slot testing.", .{
    .__del__ = py.method(delboxDel, .{ .doc = "Track finalizer calls" }),
});

fn delboxDel(_: py.Object) void {
    del_count += 1;
}

// ============================================================================
// Buffer protocol slots
// ============================================================================

var buffer_deinit_count: usize = 0;

const BufferState = struct {
    data: [16]u8 = @splat(0),
    len: usize = 0,
    exports: usize = 0,
    releases: usize = 0,
    readonly: bool = false,
    fail_get: bool = false,
    fail_release: bool = false,
    ref: ?py.OwnedObject = null,

    pub fn deinit(self: *BufferState) void {
        py.clearOptional(&self.ref);
        buffer_deinit_count += 1;
        self.* = undefined;
    }

    pub fn traverse(self: *BufferState, visit: py.VisitProc, arg: py.VisitArg) c_int {
        return py.visitOptional(self.ref, visit, arg);
    }

    pub fn clear(self: *BufferState) void {
        py.clearOptional(&self.ref);
    }
};

const buffer_methods = .{
    .__init__ = py.method(bufferBytesInit, .{
        .doc = "Initialize buffer contents from bytes-like input",
        .args = &.{"data"},
    }),
    .get_byte = py.method(bufferBytesGetByte, .{ .doc = "Return a byte from the buffer", .args = &.{"index"} }),
    .set_byte = py.method(bufferBytesSetByte, .{
        .doc = "Set a byte in the buffer",
        .args = &.{ "index", "value" },
    }),
    .as_bytes = py.method(bufferBytesAsBytes, .{ .doc = "Return a copy of the buffer as bytes" }),
    .get_exports = py.method(bufferBytesGetExports, .{ .doc = "Return the number of active exports" }),
    .get_releases = py.method(bufferBytesGetReleases, .{ .doc = "Return the number of release callbacks" }),
    .set_readonly = py.method(bufferBytesSetReadonly, .{
        .doc = "Toggle whether the exported buffer is read-only",
        .args = &.{"flag"},
    }),
    .set_fail_get = py.method(bufferBytesSetFailGet, .{
        .doc = "Toggle getbuffer failure",
        .args = &.{"flag"},
    }),
    .set_fail_release = py.method(bufferBytesSetFailRelease, .{
        .doc = "Toggle releasebuffer failure",
        .args = &.{"flag"},
    }),
    .set_ref = py.method(bufferBytesSetRef, .{
        .doc = "Store an owned Python reference in the payload",
        .args = &.{"value"},
    }),
    .get_ref = py.method(bufferBytesGetRef, .{ .doc = "Return the stored Python reference or None" }),
    .__buffer__ = py.buffer(.{
        .get = bufferBytesGet,
        .release = bufferBytesRelease,
    }),
};

// ziglint-ignore: Z006
const BufferBytes: type = py.Class("BufferBytes", "Class exporting a mutable byte buffer.", buffer_methods)
    .withPayload(BufferState);

// ziglint-ignore: Z006
const NoDictBuffer: type = py.Class("NoDictBuffer", "No-dict class exporting a byte buffer.", buffer_methods)
    .withSlots()
    .withPayload(BufferState);

fn bufferBytesInit(state: *BufferState, data: py.BytesView) !void {
    var view = data;
    defer view.deinit();
    const bytes = try view.slice();
    if (bytes.len > state.data.len) {
        return py.raise(.ValueError, "buffer input exceeds fixed capacity");
    }
    @memcpy(state.data[0..bytes.len], bytes);
    state.len = bytes.len;
}

fn bufferBytesGet(state: *BufferState, flags: py.BufferFlags) py.PyError!py.BufferView {
    if (state.fail_get) return py.raise(.ValueError, "buffer export disabled");
    if (flags.isWritable() and state.readonly) {
        return py.raise(.BufferError, "Object is not writable.");
    }
    state.exports += 1;
    const view = if (state.readonly)
        py.BufferView.fromConstSlice(state.data[0..state.len])
    else
        py.BufferView.fromSlice(state.data[0..state.len]);
    return view.withInternal(state);
}

fn bufferBytesRelease(state: *BufferState, view: py.BufferRef) py.PyError!void {
    state.releases += 1;
    const internal = view.internal() orelse return py.raise(.RuntimeError, "missing buffer internal state");
    const owner: *BufferState = @ptrCast(@alignCast(internal));
    if (owner != state) return py.raise(.RuntimeError, "buffer internal state mismatch");
    if (view.len() != state.len) return py.raise(.RuntimeError, "buffer release length mismatch");
    if (state.fail_release) return py.raise(.ValueError, "buffer release failed");
}

fn bufferBytesGetByte(state: *BufferState, index: i64) !i64 {
    if (index < 0 or @as(usize, @intCast(index)) >= state.len) {
        return py.raise(.IndexError, "index out of range");
    }
    return state.data[@intCast(index)];
}

fn bufferBytesSetByte(state: *BufferState, index: i64, value: i64) !void {
    if (index < 0 or @as(usize, @intCast(index)) >= state.len) {
        return py.raise(.IndexError, "index out of range");
    }
    if (value < 0 or value > 255) return py.raise(.ValueError, "byte value out of range");
    state.data[@intCast(index)] = @intCast(value);
}

fn bufferBytesAsBytes(state: *BufferState) !py.OwnedBytes {
    return .fromSlice(state.data[0..state.len]);
}

fn bufferBytesGetExports(state: *BufferState) i64 {
    return @intCast(state.exports);
}

fn bufferBytesGetReleases(state: *BufferState) i64 {
    return @intCast(state.releases);
}

fn bufferBytesSetReadonly(state: *BufferState, flag: bool) void {
    state.readonly = flag;
}

fn bufferBytesSetFailGet(state: *BufferState, flag: bool) void {
    state.fail_get = flag;
}

fn bufferBytesSetFailRelease(state: *BufferState, flag: bool) void {
    state.fail_release = flag;
}

fn bufferBytesSetRef(state: *BufferState, value: py.Object) void {
    const next = value.incref();
    const old = state.ref;
    state.ref = next;
    if (old) |obj| obj.deinit();
}

fn bufferBytesGetRef(state: *BufferState) ?py.OwnedObject {
    if (state.ref) |obj| return obj.incref();
    return null;
}

// Multi-dimensional strided buffer.

const MatrixState = struct {
    data: [6]i32 = .{ 1, 2, 3, 4, 5, 6 },
    shape: [2]isize = .{ 2, 3 },
    strides: [2]isize = .{ 12, 4 },
    exports: usize = 0,
    releases: usize = 0,

    pub fn init(self: *MatrixState) void {
        self.* = .{};
    }
};

// ziglint-ignore: Z006
const BufferMatrix: type = py.BaseClass("BufferMatrix", "Class exporting a 2D int buffer.", .{
    .sum = py.method(matrixSum, .{ .doc = "Return the sum of all matrix elements" }),
    .get_exports = py.method(matrixGetExports, .{ .doc = "Return active export count" }),
    .get_releases = py.method(matrixGetReleases, .{ .doc = "Return release callback count" }),
    .__buffer__ = py.buffer(.{
        .get = matrixGetBuffer,
        .release = matrixRelease,
    }),
}).withPayload(MatrixState);

fn matrixGetBuffer(state: *MatrixState, _: py.BufferFlags) py.PyError!py.BufferView {
    state.exports += 1;
    const bytes = std.mem.sliceAsBytes(state.data[0..]);
    return py.BufferView.fromSlice(bytes)
        .withFormat("i")
        .withItemsize(@sizeOf(i32))
        .withShape(&state.shape)
        .withStrides(&state.strides)
        .withInternal(state);
}

fn matrixRelease(state: *MatrixState, _: py.BufferRef) void {
    state.releases += 1;
}

fn matrixSum(state: *MatrixState) i64 {
    var total: i64 = 0;
    for (state.data) |value| total += value;
    return total;
}

fn matrixGetExports(state: *MatrixState) i64 {
    return @intCast(state.exports);
}

fn matrixGetReleases(state: *MatrixState) i64 {
    return @intCast(state.releases);
}

// ============================================================================
// No-dict / slots-only classes
// ============================================================================

var nodict_init_count: usize = 0;
var nodict_deinit_count: usize = 0;
var nodict_clear_count: usize = 0;

const NoDictState = struct {
    value: i64 = 0,
    ref: ?py.OwnedObject = null,

    pub fn init(self: *NoDictState) void {
        self.* = .{};
        nodict_init_count += 1;
    }

    pub fn deinit(self: *NoDictState) void {
        py.clearOptional(&self.ref);
        nodict_deinit_count += 1;
        self.* = undefined;
    }

    pub fn traverse(self: *NoDictState, visit: py.VisitProc, arg: py.VisitArg) c_int {
        return py.visitOptional(self.ref, visit, arg);
    }

    pub fn clear(self: *NoDictState) void {
        py.clearOptional(&self.ref);
        nodict_clear_count += 1;
    }
};

const nodict_shared_methods = .{
    .__init__ = py.method(nodictInit, .{ .doc = "Initialize value", .args = &.{"value"} }),
    .get = py.method(nodictGet, .{ .doc = "Return stored value" }),
    .set = py.method(nodictSet, .{ .doc = "Set stored value", .args = &.{"value"} }),
    .value = py.property(.{
        .doc = "Stored value property.",
        .get = py.method(nodictValueGet, .{}),
        .set = py.method(nodictValueSet, .{}),
    }),
    .doubled = py.property(.{
        .doc = "Doubled stored value property.",
        .get = py.method(nodictDoubledGet, .{}),
    }),
    .set_ref = py.method(nodictSetRef, .{ .doc = "Store owned Python reference", .args = &.{"value"} }),
    .get_ref = py.method(nodictGetRef, .{ .doc = "Return stored Python reference or None" }),
};

// ziglint-ignore: Z006
const NoDictBox: type = py.BaseClass(
    "NoDictBox",
    "No-dict class with payload, properties, and GC hooks.",
    nodict_shared_methods,
).withNoDict().withPayload(NoDictState);

// ziglint-ignore: Z006
const DictBox: type = py.BaseClass(
    "DictBox",
    "Dict-enabled comparison class with the same payload and hooks.",
    nodict_shared_methods,
).withPayload(NoDictState);

fn nodictInit(state: *NoDictState, value: i64) void {
    state.value = value;
}

fn nodictGet(state: *NoDictState) i64 {
    return state.value;
}

fn nodictSet(state: *NoDictState, value: i64) void {
    state.value = value;
}

fn nodictValueGet(state: *NoDictState) i64 {
    return state.value;
}

fn nodictValueSet(state: *NoDictState, value: i64) void {
    state.value = value;
}

fn nodictDoubledGet(state: *NoDictState) i64 {
    return state.value * 2;
}

fn nodictSetRef(state: *NoDictState, value: py.Object) void {
    const next = value.incref();
    const old = state.ref;
    state.ref = next;
    if (old) |obj| obj.deinit();
}

fn nodictGetRef(state: *NoDictState) ?py.OwnedObject {
    if (state.ref) |obj| return obj.incref();
    return null;
}

// Non-GC no-dict class for testing deallocation and subclass cycles.

var nodict_plain_deinit_count: usize = 0;

const NoDictPlainState = struct {
    value: i64 = 0,

    pub fn deinit(self: *NoDictPlainState) void {
        nodict_plain_deinit_count += 1;
        self.* = undefined;
    }
};

// ziglint-ignore: Z006
const NoDictPlain: type = py.BaseClass("NoDictPlain", "Non-GC no-dict class with a plain payload.", .{
    .__init__ = py.method(nodictPlainInit, .{ .doc = "Initialize value", .args = &.{"value"} }),
    .get = py.method(nodictPlainGet, .{ .doc = "Return stored value" }),
}).withPayload(NoDictPlainState).withNoDict();

fn nodictPlainInit(state: *NoDictPlainState, value: i64) void {
    state.value = value;
}

fn nodictPlainGet(state: *NoDictPlainState) i64 {
    return state.value;
}

// ============================================================================
// Buffer and no-dict module helpers
// ============================================================================

fn bufferWithFlags(obj: py.Object, flags: i64) !usize {
    if (flags < 0 or flags > std.math.maxInt(c_int)) {
        return py.raise(.ValueError, "invalid buffer flags");
    }
    var buffer: py.Buffer = .{ .view = try py.ffi.PyBuffer.get(obj.ptr, @intCast(flags)) };
    defer buffer.release();
    return buffer.len();
}

fn isizeSliceTuple(ptr: [*c]const py.c.Py_ssize_t, count: c_int) !?py.OwnedTuple {
    if (ptr == null or count <= 0) return null;
    const n: usize = @intCast(count);
    const raw: [*]const isize = @ptrCast(ptr);
    const value: py.OwnedTuple = try .fromSlice(isize, raw[0..n]);
    return value;
}

fn bufferDescribe(obj: py.Object, flags: i64) !py.OwnedTuple {
    if (flags < 0 or flags > std.math.maxInt(c_int)) {
        return py.raise(.ValueError, "invalid buffer flags");
    }
    var buffer: py.Buffer = .{ .view = try py.ffi.PyBuffer.get(obj.ptr, @intCast(flags)) };
    defer buffer.release();
    const view = buffer.view;
    const format_text: ?[]const u8 = if (view.format != null)
        std.mem.span(@as([*:0]const u8, @ptrCast(view.format)))
    else
        null;
    const shape_tuple: ?py.OwnedTuple = try isizeSliceTuple(view.shape, view.ndim);
    errdefer if (shape_tuple) |tuple| tuple.deinit();
    const strides_tuple: ?py.OwnedTuple = try isizeSliceTuple(view.strides, view.ndim);
    errdefer if (strides_tuple) |tuple| tuple.deinit();
    const result: py.OwnedTuple = try .from(.{
        buffer.len(),
        view.itemsize,
        view.readonly != 0,
        view.ndim,
        format_text,
        shape_tuple,
        strides_tuple,
    });
    if (shape_tuple) |tuple| tuple.deinit();
    if (strides_tuple) |tuple| tuple.deinit();
    return result;
}

fn getBufferDeinitCount() usize {
    return buffer_deinit_count;
}

fn resetBufferCounts() void {
    buffer_deinit_count = 0;
}

fn makeNoDictNew() !py.OwnedObject {
    return NoDictBox.new();
}

fn makeNoDictWithPayload(value: i64) !py.OwnedObject {
    return NoDictBox.newWithPayload(.{ .value = value });
}

fn nodictPayloadFrom(obj: py.Object) !i64 {
    const state = try NoDictBox.payloadFrom(obj);
    return state.value;
}

fn nodictPayloadFromOrNull(obj: py.Object) ?i64 {
    const state = NoDictBox.payloadFromOrNull(obj) orelse return null;
    return state.value;
}

fn getNodictInitCount() usize {
    return nodict_init_count;
}

fn getNodictDeinitCount() usize {
    return nodict_deinit_count;
}

fn getNodictClearCount() usize {
    return nodict_clear_count;
}

fn resetNodictCounts() void {
    nodict_init_count = 0;
    nodict_deinit_count = 0;
    nodict_clear_count = 0;
}

fn getNodictPlainDeinitCount() usize {
    return nodict_plain_deinit_count;
}

fn resetNodictPlainCounts() void {
    nodict_plain_deinit_count = 0;
}

// ============================================================================
// Python memory allocators
// ============================================================================

fn fillAllocatorList(allocator: std.mem.Allocator) !i64 {
    var list: std.ArrayList(i64) = .empty;
    defer list.deinit(allocator);
    for (0..64) |i| {
        try list.append(allocator, @intCast(i));
    }
    var total: i64 = 0;
    for (list.items) |value| total += value;
    return total;
}

fn allocatorContainerSum() !py.OwnedTuple {
    const expected: i64 = 2016;
    const mem_sum = try fillAllocatorList(py.memAllocator);
    const raw_sum = try fillAllocatorList(py.rawAllocator);
    const obj_sum = try fillAllocatorList(py.objAllocator);
    if (mem_sum != expected or raw_sum != expected or obj_sum != expected) {
        return py.raise(.RuntimeError, "allocator container sum mismatch");
    }
    return py.Tuple.from(.{ mem_sum, raw_sum, obj_sum });
}

fn exerciseAlignedAllocator(allocator: std.mem.Allocator) py.PyError!void {
    const small = allocator.alignedAlloc(u8, .@"16", 1) catch return error.OutOfMemory;
    defer allocator.free(small);
    if (@intFromPtr(small.ptr) % 16 != 0) {
        return py.raise(.RuntimeError, "aligned allocation is not 16-byte aligned");
    }

    var allocation = allocator.alignedAlloc(u32, .@"64", 4) catch return error.OutOfMemory;
    defer allocator.free(allocation);

    if (@intFromPtr(allocation.ptr) % 64 != 0) {
        return py.raise(.RuntimeError, "aligned allocation is not 64-byte aligned");
    }
    for (allocation, 0..) |*slot, i| slot.* = @intCast(i + 10);

    allocation = allocator.realloc(allocation, 128) catch return error.OutOfMemory;
    if (@intFromPtr(allocation.ptr) % 64 != 0) {
        return py.raise(.RuntimeError, "realloc lost 64-byte alignment");
    }
    for (0..4) |i| {
        if (allocation[i] != @as(u32, @intCast(i + 10))) {
            return py.raise(.RuntimeError, "realloc lost data");
        }
    }

    if (!allocator.resize(allocation, 2)) {
        return py.raise(.RuntimeError, "shrink resize failed");
    }
    allocation = allocation[0..2];
    if (allocator.resize(allocation, 64)) {
        return py.raise(.RuntimeError, "growing resize unexpectedly succeeded in place");
    }

    allocation = allocator.realloc(allocation, 64) catch return error.OutOfMemory;
    if (@intFromPtr(allocation.ptr) % 64 != 0) {
        return py.raise(.RuntimeError, "shrink/regrow lost 64-byte alignment");
    }
    if (allocation[0] != 10 or allocation[1] != 11) {
        return py.raise(.RuntimeError, "shrink/regrow lost data");
    }
}

fn allocatorAlignmentCheck() !bool {
    try exerciseAlignedAllocator(py.memAllocator);
    try exerciseAlignedAllocator(py.rawAllocator);
    try exerciseAlignedAllocator(py.objAllocator);
    return true;
}

fn allocatorOomCheck() !bool {
    const allocators = [_]std.mem.Allocator{ py.memAllocator, py.rawAllocator, py.objAllocator };
    for (allocators) |allocator| {
        if (allocator.alloc(u8, std.math.maxInt(usize))) |slice| {
            allocator.free(slice);
            return py.raise(.RuntimeError, "huge allocation unexpectedly succeeded");
        } else |err| {
            if (err != error.OutOfMemory) return err;
        }
        if (allocator.alignedAlloc(u8, .@"64", std.math.maxInt(usize) - 1)) |slice| {
            allocator.free(slice);
            return py.raise(.RuntimeError, "huge aligned allocation unexpectedly succeeded");
        } else |err| {
            if (err != error.OutOfMemory) return err;
        }
    }
    return true;
}

fn allocatorRawWithoutGil() !i64 {
    var release = py.Gil.release();
    defer release.deinit();
    var list: std.ArrayList(i64) = .empty;
    defer list.deinit(py.rawAllocator);
    for (0..256) |i| {
        try list.append(py.rawAllocator, @intCast(i));
    }
    var total: i64 = 0;
    for (list.items) |value| total += value;
    return total;
}

// ============================================================================
// Set, FrozenSet, and ByteArray wrappers
// ============================================================================

fn isSet(obj: py.Object) bool {
    return obj.isSet();
}

fn isFrozenSet(obj: py.Object) bool {
    return obj.isFrozenSet();
}

fn isByteArray(obj: py.Object) bool {
    return obj.isByteArray();
}

fn setLen(set: py.Set) !usize {
    return set.len();
}

fn setContains(set: py.Set, key: py.Object) !bool {
    return set.contains(key);
}

fn setAdd(set: py.Set, key: py.Object) !py.Set {
    try set.add(key);
    return set;
}

fn setDiscard(set: py.Set, key: py.Object) !py.Set {
    try set.discard(key);
    return set;
}

fn setClear(set: py.Set) !py.Set {
    try set.clear();
    return set;
}

fn setCreate(a: i64, b: i64, c: i64) !py.OwnedSet {
    return py.Set.from(.{ a, b, c });
}

fn setOwnedAdd() !py.OwnedSet {
    var set: py.OwnedSet = try .init();
    errdefer set.deinit();
    const value: py.OwnedObject = try .from(@as(i64, 1_000_010));
    defer value.deinit();
    try set.add(value);
    try set.add(value);
    const preserved = try value.as(i64);
    if (preserved != 1_000_010) {
        return py.raise(.RuntimeError, "owned wrapper corrupted after set add");
    }
    return set;
}

fn setIterCollect(set: py.Set) !py.OwnedList {
    var iter = try set.iter();
    defer iter.deinit();
    var out: py.OwnedList = try .init(0);
    errdefer out.deinit();
    while (try iter.next()) |item| {
        defer item.deinit();
        try out.append(item);
    }
    return out;
}

fn setToSliceSum(set: py.Set) !i64 {
    const allocator = py.allocator;
    const values = try set.toSlice(i64, allocator);
    defer allocator.free(values);
    var total: i64 = 0;
    for (values) |value| total += value;
    return total;
}

fn setToObjectRef(value: py.Set) !py.OwnedObject {
    return value.toObject();
}

fn setIntoBorrowed(value: py.Set) !py.OwnedObject {
    return value.intoObject();
}

fn frozensetLen(set: py.FrozenSet) !usize {
    return set.len();
}

fn frozensetContains(set: py.FrozenSet, key: py.Object) !bool {
    return set.contains(key);
}

fn frozensetCreate(a: i64, b: i64, c: i64) !py.OwnedFrozenSet {
    return py.FrozenSet.from(.{ a, b, c });
}

fn frozensetIterCollect(set: py.FrozenSet) !py.OwnedList {
    var iter = try set.iter();
    defer iter.deinit();
    var out: py.OwnedList = try .init(0);
    errdefer out.deinit();
    while (try iter.next()) |item| {
        defer item.deinit();
        try out.append(item);
    }
    return out;
}

fn frozensetToSliceSum(set: py.FrozenSet) !i64 {
    const allocator = py.allocator;
    const values = try set.toSlice(i64, allocator);
    defer allocator.free(values);
    var total: i64 = 0;
    for (values) |value| total += value;
    return total;
}

fn frozensetIntoOwned() !py.OwnedObject {
    const set: py.OwnedFrozenSet = try .fromSlice(i64, &.{ 1, 2, 3 });
    return set.intoObject();
}

fn frozensetToObjectRef(value: py.FrozenSet) !py.OwnedObject {
    return value.toObject();
}

fn byteArrayCreate(data: []const u8) !py.OwnedByteArray {
    return .fromSlice(data);
}

fn byteArrayFromObject(obj: py.Object) !py.OwnedByteArray {
    return .fromObjectOwned(obj);
}

fn byteArrayLen(data: py.ByteArray) !usize {
    return data.len();
}

fn byteArraySum(data: py.ByteArray) !u64 {
    const bytes = try data.slice();
    var total: u64 = 0;
    for (bytes) |byte| total += byte;
    return total;
}

fn byteArrayMutate(data: py.ByteArray, index: i64, value: u8) !py.ByteArray {
    if (index < 0) return py.raise(.IndexError, "negative index");
    const bytes = try data.slice();
    const i: usize = @intCast(index);
    if (i >= bytes.len) return py.raise(.IndexError, "index out of range");
    bytes[i] = value;
    return data;
}

fn byteArrayResize(data: py.ByteArray, size: i64) !py.ByteArray {
    if (size < 0) return py.raise(.ValueError, "size must be non-negative");
    try data.resize(@intCast(size));
    return data;
}

fn byteArrayAppend(data: py.ByteArray, extra: []const u8) !py.ByteArray {
    try data.appendSlice(extra);
    return data;
}

fn byteArrayClear(data: py.ByteArray) !py.ByteArray {
    try data.clear();
    return data;
}

fn byteArrayIterCollect(data: py.ByteArray) !py.OwnedList {
    var iter = try data.iter();
    defer iter.deinit();
    var out: py.OwnedList = try .init(0);
    errdefer out.deinit();
    while (try iter.next()) |item| {
        defer item.deinit();
        try out.append(item);
    }
    return out;
}

fn byteArraySelfAppend() !py.OwnedByteArray {
    var data: py.OwnedByteArray = try .fromSlice("abc");
    errdefer data.deinit();
    const current = try data.slice();
    try data.appendSlice(current);
    return data;
}

fn byteArrayIntoOwned(data: []const u8) !py.OwnedObject {
    const array: py.OwnedByteArray = try .fromSlice(data);
    return array.intoObject();
}

fn byteArrayToObjectRef(value: py.ByteArray) !py.OwnedObject {
    return value.toObject();
}

// ============================================================================
// Tuple, array, slice, and struct conversions
// ============================================================================

const Pair = struct { i64, []const u8 };
const NestedPair = struct { Pair, Pair };

fn tupleTransform(value: Pair) Pair {
    return .{ value[0] * 2, value[1] };
}

fn tupleNestedSum(value: NestedPair) i64 {
    return value[0][0] + value[1][0];
}

fn arraySum(values: [4]i64) i64 {
    var total: i64 = 0;
    for (values) |value| total += value;
    return total;
}

fn arrayReverse(values: [4]i64) [4]i64 {
    return .{ values[3], values[2], values[1], values[0] };
}

fn arrayMatrixSum(values: [2][2]i64) i64 {
    var total: i64 = 0;
    for (values) |row| {
        for (row) |value| total += value;
    }
    return total;
}

fn arrayMake() [3]i64 {
    return .{ 7, 8, 9 };
}

fn arrayStrings(values: [2][]const u8) [2][]const u8 {
    return .{ values[1], values[0] };
}

var slice_storage: [4]i64 = .{ 1, 2, 3, 4 };

fn sliceReturnConst() []const i64 {
    return slice_storage[0..];
}

fn sliceReturnMutable() []i64 {
    return slice_storage[0..];
}

fn sliceFromPySum(obj: py.Object) !i64 {
    const values = try py.fromPyAlloc([]const i64, obj.ptr, py.memAllocator);
    defer py.memAllocator.free(values);
    var total: i64 = 0;
    for (values) |value| total += value;
    return total;
}

fn sliceFromPyDouble(obj: py.Object) !py.OwnedList {
    const values = try py.fromPyAlloc([]i64, obj.ptr, py.memAllocator);
    defer py.memAllocator.free(values);
    for (values) |*value| value.* *= 2;
    return py.List.fromSlice(i64, values);
}

fn byteSliceCopyUpper(obj: py.Object) !py.OwnedBytes {
    const data = try py.fromPyAlloc([]u8, obj.ptr, py.memAllocator);
    defer py.memAllocator.free(data);
    for (data) |*byte| {
        byte.* = std.ascii.toUpper(byte.*);
    }
    return py.Bytes.fromSlice(data);
}

fn sentinelByteCopyLen(obj: py.Object) !usize {
    const text = try py.fromPyAlloc([:0]const u8, obj.ptr, py.memAllocator);
    defer py.memAllocator.free(text);
    if (text[text.len] != 0) {
        return py.raise(.RuntimeError, "sentinel byte is not zero");
    }
    return text.len;
}

const Point = struct {
    x: i64,
    y: i64,
    label: []const u8 = "origin",
};

const Config = struct {
    name: []const u8,
    count: i64,
    values: [2]i64,
    pair: Pair,
    enabled: bool = true,
    note: ?[]const u8 = null,
};

fn pointEcho(point: Point) Point {
    return point;
}

fn pointSum(point: Point) i64 {
    return point.x + point.y + @as(i64, @intCast(point.label.len));
}

fn configEcho(config: Config) Config {
    return config;
}

var slice_struct_storage: [3]i64 = .{ 4, 5, 6 };

const SliceStruct = struct {
    items: []const i64,
    label: []const u8,
};

fn sliceStructReturn() SliceStruct {
    return .{ .items = slice_struct_storage[0..], .label = "view" };
}

fn pointObject() !py.OwnedObject {
    return py.Object.from(Point{ .x = 7, .y = 8 });
}

fn dictToPointSum(obj: py.Object) !i64 {
    const point = try obj.as(Point);
    return point.x + point.y;
}

const ObjectPair = struct { py.Object, py.Object };

fn tupleObjects(value: ObjectPair) !py.OwnedTuple {
    return py.Tuple.from(.{ value[0], value[1] });
}

fn arrayObjects(values: [2]py.Object) !py.OwnedTuple {
    return py.Tuple.from(.{ values[0], values[1] });
}

fn tupleLiteral() !py.OwnedTuple {
    return py.Tuple.from(.{ "hello", 42, true });
}

fn frozensetMixed() !py.OwnedFrozenSet {
    return py.FrozenSet.from(.{ 4, "five", true });
}

// ============================================================================
// Opt-in bytes mappings and recursive allocation
// ============================================================================

const BytesTuple = struct { []const u8, []const u8 };

const BytesStruct = struct {
    name: []const u8,
    label: ?[]const u8 = null,
    tags: [2][]const u8 = .{ "a", "b" },
};

const BytesOptions = struct {
    data: []const u8,
    label: ?[]const u8 = null,
    mode: []const u8 = "raw",
};

fn identityBinary(value: []const u8) []const u8 {
    return value;
}

fn binaryOptionalEcho(value: ?[:0]const u8) ?[:0]const u8 {
    return value;
}

fn binaryTupleEcho(pair: BytesTuple) BytesTuple {
    return .{ pair[0], pair[1] };
}

fn binaryArrayEcho(values: [2][]const u8) [2][]const u8 {
    return .{ values[1], values[0] };
}

fn binaryStructEcho(value: BytesStruct) BytesStruct {
    return value;
}

fn binaryDefault(data: []const u8) []const u8 {
    return data;
}

fn binaryExplicitDefault(data: []const u8) []const u8 {
    return data;
}

fn binaryOptionsEcho(opts: BytesOptions) BytesOptions {
    return opts;
}

fn bytesHelperFromPy(obj: py.Object) !py.OwnedBytes {
    const data = try py.fromPyBytes([]const u8, obj.ptr);
    return py.Bytes.fromSlice(data);
}

fn bytesHelperToPy(obj: py.Object) !py.OwnedObject {
    const data = try py.fromPyBytes([]const u8, obj.ptr);
    return .{ .ptr = try py.toPyBytes([]const u8, data) };
}

fn bytesHelperAlloc(obj: py.Object) !py.OwnedObject {
    const data = try py.fromPyAllocBytes([]const u8, obj.ptr, py.memAllocator);
    defer py.freePyAlloc([]const u8, data, py.memAllocator);
    return .{ .ptr = try py.toPyBytes([]const u8, data) };
}

fn bytesHelperAllocStruct(obj: py.Object) !py.OwnedObject {
    const value = try py.fromPyAllocBytes(BytesOptions, obj.ptr, py.memAllocator);
    defer py.freePyAlloc(BytesOptions, value, py.memAllocator);
    return .{ .ptr = try py.toPyBytes(BytesOptions, value) };
}

const BinaryDunder = py.Class("BinaryDunder", "Class exercising the opt-in bytes mapping on a fixed-arity dunder.", .{
    .__contains__ = py.method(binaryDunderContains, .{
        .doc = "Return true when the bytes input has length 3",
        .args = &.{"needle"},
        .bytes = true,
    }),
});

fn binaryDunderContains(_: py.Object, needle: []const u8) bool {
    return needle.len == 3;
}

const binary_property_value: []const u8 = "value";

const BinaryPropertyBox = py.Class(
    "BinaryPropertyBox",
    "Class exercising the opt-in bytes mapping on property handlers.",
    .{
        .value = py.property(.{
            .doc = "Bytes property backed by a static value.",
            .get = py.method(binaryPropertyGet, .{ .bytes = true }),
            .set = py.method(binaryPropertySet, .{ .bytes = true }),
        }),
    },
);

fn binaryPropertyGet(_: py.Object) []const u8 {
    return binary_property_value;
}

fn binaryPropertySet(_: py.Object, value: []const u8) void {
    _ = value;
}

const NestedAllocPair = struct { []const i64, []const u8 };

const NestedAllocConfig = struct {
    name: []const u8,
    tags: []const []const u8,
    matrix: [2][]const i64,
    pair: NestedAllocPair,
    note: ?[]const u8 = null,
};

fn recursiveAllocSliceSum(obj: py.Object) !i64 {
    const rows = try py.fromPyAlloc([][]const i64, obj.ptr, py.memAllocator);
    defer py.freePyAlloc([][]const i64, rows, py.memAllocator);
    var total: i64 = 0;
    for (rows) |row| {
        for (row) |value| total += value;
    }
    return total;
}

fn recursiveAllocPairEcho(obj: py.Object) !py.OwnedObject {
    const pair = try py.fromPyAlloc(NestedAllocPair, obj.ptr, py.memAllocator);
    defer py.freePyAlloc(NestedAllocPair, pair, py.memAllocator);
    return .{ .ptr = try py.toPy(NestedAllocPair, pair) };
}

fn recursiveAllocConfigEcho(obj: py.Object) !py.OwnedObject {
    const config = try py.fromPyAlloc(NestedAllocConfig, obj.ptr, py.memAllocator);
    defer py.freePyAlloc(NestedAllocConfig, config, py.memAllocator);
    return .{ .ptr = try py.toPy(NestedAllocConfig, config) };
}

// ============================================================================
// Submodule / nested module structure
// ============================================================================

const sub_module_version: []const u8 = "1.2.3";
const sub_module_count: i64 = 7;
const deep_module_version: []const u8 = "2.5.0";
const leaf_tag: i64 = 99;
const extra_tag: []const u8 = "extra";
const lazy_module_version: []const u8 = "3.1.4";
const lazy_module_count: i64 = 11;
const lazy_deep_tag: i64 = 77;
const nested_lazy_tag: i64 = 88;
const lazy_dotted_deep_tag: i64 = 55;
const lazy_leaf_tag: i64 = 66;

const sub_error = py.exception("SubError", "Exception defined in a child module.", .ValueError);
const deep_error = py.exception("DeepError", "Exception defined in a nested child module.", .RuntimeError);
const lazy_error = py.exception("LazyError", "Exception defined in a lazy child module.", .ValueError);

const SubBoxState = struct {
    value: i64 = 0,
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const SubBox: type = py.Class("SubBox", "Class defined in a child module.", .{
    .__init__ = py.method(subBoxInit, .{ .doc = "Initialize the child class", .args = &.{"value"} }),
    .get = py.method(subBoxGet, .{ .doc = "Return the stored value" }),
}).withPayload(SubBoxState);

const SubAdder = py.Class("SubAdder", "Simple class defined in a child module.", .{
    .add = py.method(subAdderAdd, .{ .doc = "Add two integers", .args = &.{ "a", "b" } }),
});

const LazyAdder = py.Class("LazyAdder", "Simple class defined in a lazy child module.", .{
    .add = py.method(lazyAdderAdd, .{ .doc = "Add two integers", .args = &.{ "a", "b" } }),
});

const LazyBoxState = struct {
    value: i64 = 0,
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const LazyBox: type = py.Class("LazyBox", "Class defined in a lazy child module.", .{
    .__init__ = py.method(lazyBoxInit, .{ .doc = "Initialize the lazy class", .args = &.{"value"} }),
    .get = py.method(lazyBoxGet, .{ .doc = "Return the stored value" }),
}).withPayload(LazyBoxState);

const DeepBoxState = struct {
    value: i64 = 0,
};

// py.Class returns a type; ziglint cannot see through the .withPayload call.
// ziglint-ignore: Z006
const DeepBox: type = py.Class("DeepBox", "Class defined in a nested child module.", .{
    .__init__ = py.method(deepBoxInit, .{ .doc = "Initialize the nested class", .args = &.{"value"} }),
    .double = py.method(deepBoxDouble, .{ .doc = "Return the doubled value" }),
}).withPayload(DeepBoxState);

fn subBoxInit(state: *SubBoxState, value: i64) void {
    state.value = value;
}

fn subBoxGet(state: *SubBoxState) i64 {
    return state.value;
}

fn subAdderAdd(_: py.Object, a: i64, b: i64) i64 {
    return a + b;
}

fn deepBoxInit(state: *DeepBoxState, value: i64) void {
    state.value = value;
}

fn deepBoxDouble(state: *DeepBoxState) i64 {
    return state.value * 2;
}

fn subAdd(a: i64, b: i64) i64 {
    return a + b;
}

fn subRaiseError(message: [:0]const u8) py.PyError {
    return sub_error.raise(message);
}

fn subErrorType() !py.OwnedObject {
    return sub_error.typeObject();
}

fn deepPing() []const u8 {
    return "deep-pong";
}

fn leafValue() i64 {
    return leaf_tag;
}

fn extraId() i64 {
    return 1234;
}

fn lazyAdd(a: i64, b: i64) i64 {
    return a + b;
}

fn lazyRaiseError(message: [:0]const u8) py.PyError {
    return lazy_error.raise(message);
}

fn lazyErrorType() !py.OwnedObject {
    return lazy_error.typeObject();
}

fn lazyDeepPing() []const u8 {
    return "lazy-deep-pong";
}

fn nestedLazyValue() i64 {
    return nested_lazy_tag;
}

fn lazyDottedAdd(a: i64, b: i64) i64 {
    return a + b;
}

fn lazyDottedDeepValue() i64 {
    return lazy_dotted_deep_tag;
}

fn lazyLeafValue() i64 {
    return lazy_leaf_tag;
}

fn lazyAdderAdd(_: py.Object, a: i64, b: i64) i64 {
    return a + b;
}

fn lazyBoxInit(state: *LazyBoxState, value: i64) void {
    state.value = value;
}

fn lazyBoxGet(state: *LazyBoxState) i64 {
    return state.value;
}
