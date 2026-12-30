const std = @import("std");
const fmt = std.fmt;
const Io = std.Io;
const mem = std.mem;
const Allocator = mem.Allocator;

const errors = @import("errors.zig");
const PyError = errors.PyError;
const raise = errors.raise;
const raiseFmt = errors.raiseFmt;
const ffi = @import("ffi.zig");
const c = ffi.c;
const LongOverflow = ffi.LongOverflow;
const PyBool = ffi.PyBool;
const PyBuffer = ffi.PyBuffer;
const PyByteArray = ffi.PyByteArray;
const PyBytes = ffi.PyBytes;
const PyDict = ffi.PyDict;
const PyErr = ffi.PyErr;
const PyFloat = ffi.PyFloat;
const PyImport = ffi.PyImport;
const PyIter = ffi.PyIter;
const PyList = ffi.PyList;
const PyLong = ffi.PyLong;
const PyMapping = ffi.PyMapping;
const PyMemoryView = ffi.PyMemoryView;
const PyObject = ffi.PyObject;
const PySequence = ffi.PySequence;
const PySet = ffi.PySet;
const PyTuple = ffi.PyTuple;
const PyType = ffi.PyType;
const PyUnicode = ffi.PyUnicode;
const VisitArg = ffi.VisitArg;
const VisitProc = ffi.VisitProc;
const math = @import("math.zig");

/// Object wrapper parameterized on compile-time ownership.
///
/// `ObjectBase(true)` (`OwnedObject`) owns a Python reference and must be
/// released with `deinit()`. `ObjectBase(false)` (`BorrowedObject`, re-exported
/// as `Object`) borrows a reference owned elsewhere; it has no runtime
/// ownership flag and calling `deinit()` on it is a compile error.
pub fn ObjectBase(comptime owns: bool) type {
    return struct {
        ptr: *c.PyObject,

        const Self = @This();

        /// Compile-time ownership flag: true for owned wrappers.
        pub const is_owned = owns;

        /// Borrow a PyObject without changing its refcount.
        pub fn borrowed(ptr: *c.PyObject) ObjectBase(false) {
            return .{ .ptr = ptr };
        }

        /// Take ownership of an existing PyObject reference (no incref).
        pub fn owned(ptr: *c.PyObject) ObjectBase(true) {
            return .{ .ptr = ptr };
        }

        /// Return a borrowed view of the same object without changing the
        /// refcount. The view is valid while the source reference is held.
        pub fn borrow(self: Self) ObjectBase(false) {
            return .{ .ptr = self.ptr };
        }

        /// Release the owned reference. Calling this on a borrowed wrapper is
        /// a compile error.
        pub fn deinit(self: Self) void {
            if (comptime !owns) {
                @compileError(
                    "cannot deinit a borrowed object; use toPyObject() or incref() to take a reference",
                );
            }
            PyObject.decRef(self.ptr);
        }

        /// Increment the reference count and return an owned Object.
        pub fn incref(self: Self) ObjectBase(true) {
            PyObject.incRef(self.ptr);
            return .{ .ptr = self.ptr };
        }

        /// Consume this wrapper and return an owned Object.
        ///
        /// An owned reference is transferred without an extra incref; a
        /// borrowed wrapper is incref'd. The source wrapper must not be used
        /// or `deinit`ed afterwards.
        pub fn intoObject(self: Self) ObjectBase(true) {
            if (comptime owns) return self;
            return self.incref();
        }

        /// Convert to a Zig value.
        pub fn as(self: Self, comptime T: type) PyError!T {
            return fromPy(T, self.ptr);
        }

        /// Extract a signed 64-bit integer and report overflow without raising.
        ///
        /// Returns `error.PythonError` with `TypeError` set for non-int values.
        /// For ints outside the `i64` range, `overflow` is positive or negative,
        /// `value` is -1, and no Python exception is set.
        pub fn asI64Overflow(self: Self) PyError!LongOverflow {
            return Long.asI64Overflow(self);
        }

        /// Convert a Zig value into a new owned Python object.
        ///
        /// Always returns a new reference; an owned wrapper argument is not
        /// consumed.
        pub fn from(value: anytype) PyError!ObjectBase(true) {
            const obj = try toPyNewRef(@TypeOf(value), value);
            return .{ .ptr = obj };
        }

        /// Return a raw pointer for returning this object to Python.
        ///
        /// Owned wrappers transfer their reference without an incref; borrowed
        /// wrappers are incref'd so the result is an owned reference.
        pub fn toPyObject(self: Self) PyError!*c.PyObject {
            if (comptime !owns) PyObject.incRef(self.ptr);
            return self.ptr;
        }

        /// Return an iterator over this object (`PyObject_GetIter`).
        ///
        /// The returned `Iterator` owns the iterator reference.
        pub fn iter(self: Self) PyError!Iterator {
            return Iterator.fromObject(self.borrow());
        }

        /// Step this generator, coroutine, async generator, or iterator with
        /// `PyIter_Send`, sending `value`.
        ///
        /// Returns a `SendOutcome`: `.yielded` for `PYGEN_NEXT` values and
        /// `.returned` for `PYGEN_RETURN` values, both owning new references.
        /// `value` is borrowed when it is a wrapper or raw pointer and is
        /// converted with a temporary reference otherwise; it is never
        /// consumed. Python exceptions propagate as `error.PythonError`.
        pub fn send(self: Self, value: anytype) PyError!SendOutcome {
            const T = @TypeOf(value);
            var converted: ?*c.PyObject = null;
            defer if (converted) |obj| PyObject.decRef(obj);
            const value_ptr: *c.PyObject = if (comptime isWrapperType(T) or T == *c.PyObject) blk: {
                if (comptime T == *c.PyObject) break :blk value;
                break :blk wrapperPtr(value);
            } else blk: {
                converted = try toPyNewRef(T, value);
                break :blk converted.?;
            };
            const result = try PyIter.send(self.ptr, value_ptr);
            return switch (result.kind) {
                .yielded => .{ .yielded = .{ .ptr = result.value } },
                .returned => .{ .returned = .{ .ptr = result.value } },
            };
        }

        /// Return true if this object is a Python async generator object
        /// (`isinstance(obj, types.AsyncGeneratorType)`).
        pub fn isAsyncGenerator(self: Self) bool {
            return checkAsyncGenerator(self.ptr);
        }

        /// Materialize this object as a sequence (`PySequence_Fast`).
        ///
        /// The returned `Sequence` owns the list or tuple reference.
        pub fn fastSequence(self: Self, message: [:0]const u8) PyError!Sequence {
            return Sequence.fast(self.borrow(), message);
        }

        /// Return a list of `(key, value)` pairs from `PyMapping_Items`.
        ///
        /// The returned `OwnedList` owns the new list reference.
        pub fn mappingItems(self: Self) PyError!OwnedList {
            return .{ .obj = .{ .ptr = try PyMapping.items(self.ptr) } };
        }

        /// Check if the object is callable.
        pub fn isCallable(self: Self) bool {
            return c.PyCallable_Check(self.ptr) != 0;
        }

        /// Check if the object is None.
        pub fn isNone(self: Self) bool {
            return checkNone(self.ptr);
        }

        /// Check if the object is a Unicode string.
        pub fn isUnicode(self: Self) bool {
            return checkUnicode(self.ptr);
        }

        /// Check if the object is a bytes object.
        pub fn isBytes(self: Self) bool {
            return checkBytes(self.ptr);
        }

        /// Check if the object is a bool.
        pub fn isBool(self: Self) bool {
            return checkBool(self.ptr);
        }

        /// Check if the object is an int.
        pub fn isLong(self: Self) bool {
            return checkLong(self.ptr);
        }

        /// Check if the object is a float.
        pub fn isFloat(self: Self) bool {
            return checkFloat(self.ptr);
        }

        /// Check if the object is a list.
        pub fn isList(self: Self) bool {
            return checkList(self.ptr);
        }

        /// Check if the object is a tuple.
        pub fn isTuple(self: Self) bool {
            return checkTuple(self.ptr);
        }

        /// Check if the object is a dict.
        pub fn isDict(self: Self) bool {
            return checkDict(self.ptr);
        }

        /// Check if the object is a set (including subclasses, excluding frozenset).
        pub fn isSet(self: Self) bool {
            return checkSet(self.ptr);
        }

        /// Check if the object is a frozenset (including subclasses).
        pub fn isFrozenSet(self: Self) bool {
            return checkFrozenSet(self.ptr);
        }

        /// Check if the object is a bytearray (including subclasses).
        pub fn isByteArray(self: Self) bool {
            return checkByteArray(self.ptr);
        }

        pub fn isBuffer(self: Self) bool {
            return checkBuffer(self.ptr);
        }

        /// Return true if this object is an instance of `py_type` or a subclass.
        ///
        /// `py_type` may be any runtime Python type object (or a tuple of types,
        /// as accepted by `isinstance`). Non-type arguments raise `TypeError`;
        /// errors from a custom `__instancecheck__` propagate.
        pub fn isInstance(self: Self, py_type: anytype) PyError!bool {
            return PyObject.isInstance(self.ptr, asObject(py_type).ptr);
        }

        /// Check if this object is a dataclass (type or instance).
        pub fn isDataclass(self: Self) PyError!bool {
            const dataclasses_mod = dataclasses();
            const is_dataclass_func = try dataclasses_mod.getAttr("is_dataclass");
            defer is_dataclass_func.deinit();
            const result = try is_dataclass_func.call(.{self});
            defer result.deinit();
            return result.isTrue();
        }

        /// Borrow the UTF-8 slice for a Unicode object.
        pub fn unicodeSlice(self: Self) PyError![]const u8 {
            return PyUnicode.slice(self.ptr);
        }

        /// Borrow the byte slice for a bytes object.
        pub fn bytesSlice(self: Self) PyError![]const u8 {
            return PyBytes.slice(self.ptr);
        }

        /// Convert the object to truthiness.
        pub fn isTrue(self: Self) PyError!bool {
            return PyObject.isTrue(self.ptr);
        }

        /// Return the string representation of an object (owned reference).
        pub fn str(self: Self) PyError!ObjectBase(true) {
            return .{ .ptr = try PyObject.str(self.ptr) };
        }

        /// Return the official representation of an object (`PyObject_Repr`).
        ///
        /// The returned `OwnedObject` is owned.
        pub fn repr(self: Self) PyError!ObjectBase(true) {
            return .{ .ptr = try PyObject.repr(self.ptr) };
        }

        /// Rich-compare this object with another using `==`
        /// (`PyObject_RichCompareBool` with `Py_EQ`).
        pub fn equals(self: Self, other: anytype) PyError!bool {
            return PyObject.richCompareBool(self.ptr, asObject(other).ptr, c.Py_EQ);
        }

        /// Call with arguments from a Zig tuple (use .{} for no arguments).
        pub fn call(self: Self, args: anytype) PyError!ObjectBase(true) {
            const Args = @TypeOf(args);
            const info = @typeInfo(Args);
            if (info != .@"struct" or !info.@"struct".is_tuple) {
                @compileError("call() expects a tuple of arguments");
            }
            const field_names = info.@"struct".field_names;
            const field_types = info.@"struct".field_types;
            if (field_names.len == 0) {
                return .{ .ptr = try PyObject.callNoArgs(self.ptr) };
            }
            const tuple = try PyTuple.new(field_names.len);
            defer PyObject.decRef(tuple);
            inline for (field_names, field_types, 0..) |field_name, field_type, i| {
                const obj = try toPyNewRef(field_type, @field(args, field_name));
                // PyTuple_SetItem steals the reference, including on error.
                try PyTuple.setItem(tuple, i, obj);
            }
            return .{ .ptr = try PyObject.callObject(self.ptr, tuple) };
        }

        /// Call with positional arguments from a Zig tuple and keyword arguments
        /// from a named struct literal or `py.Dict`.
        ///
        /// `args` must be a tuple literal (use `.{}` for no positional arguments).
        /// `kwargs` may be:
        /// - a named struct literal: field names become Python keyword names,
        ///   values convert through `toPyNewRef`, and optional (`?T`) fields whose
        ///   value is `null` are omitted from the keyword dict.
        /// - a `py.Dict`, `py.OwnedDict`, `py.Object`, or `py.OwnedObject` holding
        ///   a dict.
        /// - `.{}` (empty tuple) for no keyword arguments.
        ///
        /// Arguments are converted with new references and are never consumed.
        /// The returned `OwnedObject` is owned; Python exceptions propagate as
        /// `error.PythonError`.
        pub fn callKw(self: Self, args: anytype, kwargs: anytype) PyError!ObjectBase(true) {
            const tuple = try buildCallArgsTuple(args);
            defer PyObject.decRef(tuple);
            const kwargs_obj = try buildCallKwargs(kwargs);
            defer kwargs_obj.deinit();
            return .{ .ptr = try PyObject.call(self.ptr, tuple, kwargs_obj.ptr) };
        }

        /// Create a new instance of a type object via PyType_GenericNew.
        pub fn newInstance(self: Self, args: anytype, kwargs: anytype) PyError!ObjectBase(true) {
            const type_obj: *c.PyTypeObject = @ptrCast(@alignCast(self.ptr));
            return .{ .ptr = try PyType.genericNew(type_obj, optionalObjectPtr(args), optionalObjectPtr(kwargs)) };
        }

        /// Get an attribute by name (owned reference).
        pub fn getAttr(self: Self, name: [:0]const u8) PyError!ObjectBase(true) {
            return .{ .ptr = try PyObject.getAttrString(self.ptr, name) };
        }

        /// Get an attribute by name, clearing the PyErr on AttributeError.
        pub fn getAttrOrNull(self: Self, name: [:0]const u8) PyError!?ObjectBase(true) {
            return self.getAttr(name) catch |err| {
                if (PyErr.exceptionMatches(.AttributeError)) {
                    PyErr.clear();
                    return null;
                }
                return err;
            };
        }

        /// Set an attribute by name without consuming `value`.
        pub fn setAttr(self: Self, name: [:0]const u8, value: anytype) PyError!void {
            const value_obj = try toPyNewRef(@TypeOf(value), value);
            defer PyObject.decRef(value_obj);
            try PyObject.setAttrString(self.ptr, name, value_obj);
        }

        /// Use Python's generic attribute lookup on a raw attribute name object.
        pub fn genericGetAttr(self: Self, name: anytype) PyError!ObjectBase(true) {
            return .{ .ptr = try PyObject.genericGetAttr(self.ptr, asObject(name).ptr) };
        }

        /// Use Python's generic setattr on a raw attribute name object.
        pub fn genericSetAttr(self: Self, name: anytype, value: anytype) PyError!void {
            try PyObject.genericSetAttr(self.ptr, asObject(name).ptr, optionalObjectPtr(value));
        }

        /// Use Python's generic delattr on a raw attribute name object.
        pub fn genericDelAttr(self: Self, name: anytype) PyError!void {
            try self.genericSetAttr(name, null);
        }

        /// Call a method with arguments from a Zig tuple (use .{} for no arguments).
        pub fn callMethod(self: Self, name: [:0]const u8, args: anytype) PyError!ObjectBase(true) {
            const meth = try self.getAttr(name);
            defer meth.deinit();
            return meth.call(args);
        }

        /// Call a method with positional arguments from a Zig tuple and keyword
        /// arguments from a named struct literal or `py.Dict`.
        ///
        /// Behaves like `callMethod` with the keyword handling of `callKw`.
        pub fn callMethodKw(
            self: Self,
            name: [:0]const u8,
            args: anytype,
            kwargs: anytype,
        ) PyError!ObjectBase(true) {
            const meth = try self.getAttr(name);
            defer meth.deinit();
            return meth.callKw(args, kwargs);
        }

        /// Call a method using a pre-existing Python name object.
        ///
        /// `name` may be a `py.InternedName` (by value or pointer), a
        /// `py.Object`/`py.OwnedObject` holding a Python `str`, or a raw
        /// `*py.c.PyObject`; it is borrowed, not consumed. `args` is a Zig
        /// tuple literal like `callMethod`. The empty and single-argument
        /// forms dispatch through `callMethodObjNoArgs` and
        /// `callMethodObjOneArg`; other arities use `PyObject_GetAttr` and
        /// `Object.call`. No temporary Python string is allocated for the
        /// method name. The result is owned and Python exceptions propagate as
        /// `error.PythonError`.
        pub fn callMethodObj(self: Self, name: anytype, args: anytype) PyError!ObjectBase(true) {
            const Args = @TypeOf(args);
            const info = @typeInfo(Args);
            if (info != .@"struct" or !info.@"struct".is_tuple) {
                @compileError("callMethodObj() expects a tuple of arguments");
            }
            const field_names = info.@"struct".field_names;
            if (comptime field_names.len == 0) return self.callMethodObjNoArgs(name);
            if (comptime field_names.len == 1) {
                return self.callMethodObjOneArg(name, @field(args, field_names[0]));
            }
            const meth = try PyObject.getAttr(self.ptr, attributeNamePtr(name));
            defer PyObject.decRef(meth);
            return ObjectBase(false).borrowed(meth).call(args);
        }

        /// Call a method with no arguments using a pre-existing Python name
        /// object.
        ///
        /// `name` is borrowed, not consumed, and must hold a Python `str`; no
        /// temporary name string is allocated. The result is owned.
        pub fn callMethodObjNoArgs(self: Self, name: anytype) PyError!ObjectBase(true) {
            return .{ .ptr = try PyObject.callMethodNoArgs(self.ptr, attributeNamePtr(name)) };
        }

        /// Call a method with one positional argument using a pre-existing
        /// Python name object.
        ///
        /// `name` is borrowed and must hold a Python `str`; `arg` is not
        /// consumed. Wrapper arguments are passed by borrowed pointer and other
        /// Zig values are converted with a temporary reference. No temporary
        /// name string is allocated and the result is owned.
        pub fn callMethodObjOneArg(self: Self, name: anytype, arg: anytype) PyError!ObjectBase(true) {
            const name_ptr = attributeNamePtr(name);
            const T = @TypeOf(arg);
            if (comptime isWrapperType(T)) {
                return .{ .ptr = try PyObject.callMethodOneArg(self.ptr, name_ptr, wrapperPtr(arg)) };
            }
            if (comptime T == *c.PyObject) {
                return .{ .ptr = try PyObject.callMethodOneArg(self.ptr, name_ptr, arg) };
            }
            const arg_obj = try toPyNewRef(T, arg);
            defer PyObject.decRef(arg_obj);
            return .{ .ptr = try PyObject.callMethodOneArg(self.ptr, name_ptr, arg_obj) };
        }
    };
}

/// Owned object reference; call `deinit()` when done or return it to Python.
pub const OwnedObject = ObjectBase(true);

/// Borrowed object view; does not own a reference.
pub const BorrowedObject = ObjectBase(false);

/// Borrowed object wrapper used for Python parameters and borrowed views.
pub const Object = BorrowedObject;

/// Zig-friendly result type for a `Py_am_send` slot handler.
///
/// `.yielded` maps to `PYGEN_NEXT`; `.returned` maps to `PYGEN_RETURN`.
/// Return `py.PyError!SendResult(T)` to report Python exceptions
/// (`PYGEN_ERROR`). Both payload types convert to Python with the usual
/// `toPy` rules, which create a new reference for the slot's result
/// out-parameter.
///
/// Bind the handler with the slot-only `.__send__` field in a class methods
/// struct (see `py.Class`); it is not emitted as a Python method.
pub fn SendResult(comptime T: type) type {
    return union(enum) {
        /// `PYGEN_NEXT`: the iterator yielded a value.
        yielded: T,
        /// `PYGEN_RETURN`: the iterator returned a value.
        returned: T,

        /// Compile-time marker used by the slot validation helper.
        pub const is_send_result = true;
        /// Payload type of both union variants.
        pub const Payload = T;
    };
}

/// Result of `Object.send` / `PyIter_Send`.
///
/// Both variants own a new reference to the yielded (`PYGEN_NEXT`) or
/// returned (`PYGEN_RETURN`) value. Release the payload with `deinit()`.
pub const SendOutcome = SendResult(OwnedObject);

/// Return the payload type when `T` is `SendResult(P)`, or null otherwise.
pub fn sendResultPayload(comptime T: type) ?type {
    if (@typeInfo(T) != .@"union") return null;
    if (!@hasDecl(T, "is_send_result") or !T.is_send_result) return null;
    return T.Payload;
}

/// Sentinel type for the "not supplied" state of `Maybe(T)`.
///
/// `py.unset` is the singleton value of this type. Most code matches the
/// `.unset` tag of a `py.Maybe(T)` directly; `py.Unset` is exported for manual
/// binders that need a standalone sentinel type.
pub const Unset = enum { unset };

/// Singleton value of `py.Unset`.
pub const unset: Unset = .unset;

/// Three-state wrapper that distinguishes omitted, explicit Python `None`, and
/// supplied values.
///
/// `Maybe(T)` is a tagged union with three states:
/// - `.unset`: the argument or keyword was not supplied (or a manual
///   `py.fromPy`/`py.fromPyAlloc` call passed a null object pointer).
/// - `.none`: Python `None` was supplied explicitly.
/// - `.value`: a non-`None` Python value was converted to `T`.
///
/// Use `py.Maybe(T)` as a fixed binding parameter type, an options-struct
/// field type, or with `py.fromPy`/`py.fromPyAlloc`/`py.toPy` in manual
/// binders. When a binding parameter or options field has no default, omission
/// produces `.unset`; when it has a default, omission applies the default
/// while an explicit Python `None` still produces `.none`. Converting a
/// `Maybe(T)` back to Python maps both `.unset` and `.none` to `None`, and
/// `.value` to the converted payload.
///
/// The payload type `T` is normally non-optional. An optional payload is
/// accepted, but conversion still classifies explicit `None` as `.none` and
/// maps non-`None` values to `.value`.
pub fn Maybe(comptime T: type) type {
    if (comptime T == void) {
        @compileError("py.Maybe(T) requires a payload type");
    }
    return union(enum) {
        unset,
        none,
        value: T,

        const Self = @This();

        /// Marker/accessors used by alloconda's conversion and stub helpers.
        pub const is_maybe = true;
        pub const Payload = T;

        /// Return true when the value represents an omitted argument.
        pub fn isUnset(self: Self) bool {
            return switch (self) {
                .unset => true,
                else => false,
            };
        }

        /// Return true when the value represents explicit Python `None`.
        pub fn isNone(self: Self) bool {
            return switch (self) {
                .none => true,
                else => false,
            };
        }

        /// Return the supplied payload, or null for `.unset` and `.none`.
        pub fn get(self: Self) ?T {
            return switch (self) {
                .value => |payload| payload,
                else => null,
            };
        }

        /// Return the supplied payload or `fallback`.
        pub fn getOr(self: Self, fallback: T) T {
            return switch (self) {
                .value => |payload| payload,
                else => fallback,
            };
        }

        /// Convert an optional value to `Maybe(T)`: null becomes `.none`.
        pub fn fromOptional(value: ?T) Self {
            return if (value) |payload| .{ .value = payload } else .none;
        }

        /// Convert to an optional value; `.unset` and `.none` both become null.
        pub fn toOptional(self: Self) ?T {
            return self.get();
        }
    };
}

/// A strong reference to an interned Python `str` used as a method name.
///
/// `InternedName` owns one strong reference to the interned string. Treat it
/// as move-only: call `deinit()` exactly once and do not copy the handle.
/// `init()` and `deinit()` call the Python C API and require the GIL. A handle
/// is tied to the interpreter that created it: it must not outlive that
/// interpreter or be shared with another interpreter (for example a
/// subinterpreter). Store long-lived names in module state or another owning
/// payload that is cleared before interpreter shutdown.
///
/// The `callMethodObj*` helpers borrow a name for the duration of a call and
/// never consume or incref it.
pub const InternedName = struct {
    ptr: *c.PyObject,

    /// Owning wrapper marker used by ownership helpers such as
    /// `py.clearOptional`.
    pub const is_owned = true;

    /// Intern `name` and return an owning handle.
    ///
    /// Requires the GIL. The handle holds one strong reference to the interned
    /// Python `str`; release it with `deinit()`. Python exceptions propagate as
    /// `error.PythonError`.
    pub fn init(name: [:0]const u8) PyError!InternedName {
        return .{ .ptr = try PyUnicode.internFromString(name) };
    }

    /// Release the strong reference to the interned string.
    ///
    /// Requires the GIL. Do not use or `deinit()` the handle again.
    pub fn deinit(self: InternedName) void {
        PyObject.decRef(self.ptr);
    }

    /// Return a borrowed `Object` view of the interned string.
    ///
    /// The view is valid while this handle is alive; it does not incref or
    /// consume the handle.
    pub fn borrow(self: InternedName) Object {
        return .borrowed(self.ptr);
    }

    /// Return a new owned reference to the interned string.
    pub fn incref(self: InternedName) OwnedObject {
        PyObject.incRef(self.ptr);
        return .{ .ptr = self.ptr };
    }

    /// Consume this handle and transfer its reference to an `OwnedObject`.
    ///
    /// No incref occurs; do not use or `deinit()` this handle afterwards.
    pub fn intoObject(self: InternedName) OwnedObject {
        return .{ .ptr = self.ptr };
    }
};

/// Resolve a method-name argument to its borrowed Python `str` object.
///
/// Accepts a `py.InternedName` (by value or pointer), a
/// `py.Object`/`py.OwnedObject`, or a raw `*py.c.PyObject`. The name object is
/// borrowed and never consumed.
fn attributeNamePtr(name: anytype) *c.PyObject {
    const T = @TypeOf(name);
    if (comptime T == InternedName) return name.ptr;
    if (comptime T == *InternedName or T == *const InternedName) return name.ptr;
    if (comptime T == *c.PyObject) return name;
    if (comptime isObjectBaseType(T)) return name.ptr;
    @compileError(fmt.comptimePrint(
        "expected py.InternedName, py.Object, py.OwnedObject, or *py.c.PyObject as method name, got {s}",
        .{@typeName(T)},
    ));
}

/// Normalize an owned or borrowed object wrapper (or raw pointer) to a
/// borrowed `Object` view without changing refcounts.
pub fn asObject(value: anytype) Object {
    const T = @TypeOf(value);
    if (comptime T == *c.PyObject) return .{ .ptr = value };
    if (comptime isObjectBaseType(T)) return value.borrow();
    @compileError(fmt.comptimePrint(
        "expected Object, OwnedObject, or *c.PyObject, got {s}",
        .{@typeName(T)},
    ));
}

fn wrapperPtrOrRaw(value: anytype) *c.PyObject {
    if (comptime @TypeOf(value) == *c.PyObject) return value;
    return wrapperPtr(value);
}

fn optionalObjectPtr(value: anytype) ?*c.PyObject {
    const T = @TypeOf(value);
    if (comptime T == @TypeOf(null)) return null;
    if (comptime isOptionalType(T)) {
        if (value) |inner| return wrapperPtrOrRaw(inner);
        return null;
    }
    return wrapperPtrOrRaw(value);
}

/// Bytes wrapper parameterized on compile-time ownership.
pub fn BytesBase(comptime owns: bool) type {
    return struct {
        obj: ObjectBase(owns),

        const Self = @This();

        /// Compile-time ownership flag: true for owned wrappers.
        pub const is_owned = owns;

        /// Create a new bytes object by copying slice data (owned wrapper).
        pub fn fromSlice(data: []const u8) PyError!BytesBase(true) {
            return .{ .obj = .{ .ptr = try PyBytes.fromSlice(data) } };
        }

        /// Borrow a bytes object without changing refcount.
        pub fn fromObject(obj: anytype) PyError!BytesBase(false) {
            if (comptime owns) @compileError("fromObject returns a borrowed wrapper; use fromObjectOwned");
            const view = asObject(obj);
            if (!view.isBytes()) return raise(.TypeError, "expected bytes");
            return .{ .obj = .{ .ptr = view.ptr } };
        }

        /// Ensure an owned bytes object, copying from a buffer-capable object if needed.
        pub fn fromObjectOwned(obj: anytype) PyError!BytesBase(true) {
            const view = asObject(obj);
            if (view.isBytes()) return .{ .obj = view.incref() };
            var buffer: Buffer = try .fromObject(view);
            defer buffer.release();
            return .{ .obj = .{ .ptr = try PyBytes.fromSlice(buffer.slice()) } };
        }

        /// Return a raw pointer for returning this wrapper to Python.
        ///
        /// Owned wrappers transfer their reference; borrowed wrappers are incref'd.
        pub fn toPyObject(self: Self) PyError!*c.PyObject {
            return self.obj.toPyObject();
        }

        /// Return a new owned Object referencing the same bytes object.
        ///
        /// Increments the refcount; this wrapper remains valid and an owned
        /// wrapper must still be released with `deinit()`.
        pub fn toObject(self: Self) PyError!OwnedObject {
            return self.obj.incref();
        }

        /// Increment the refcount and return an owned Object.
        pub fn incref(self: Self) OwnedObject {
            return self.obj.incref();
        }

        /// Consume this wrapper and return an owned Object.
        ///
        /// Transfers an owned reference without incref, or increfs a borrowed
        /// wrapper. The source wrapper must not be used or `deinit`ed afterwards.
        pub fn intoObject(self: Self) OwnedObject {
            return self.obj.intoObject();
        }

        /// Return a borrowed view of the same wrapper without changing refcounts.
        pub fn borrow(self: Self) BytesBase(false) {
            return .{ .obj = self.obj.borrow() };
        }

        /// Borrow a bytes object without changing refcount.
        pub fn borrowed(ptr: *c.PyObject) BytesBase(false) {
            if (comptime owns) @compileError("borrowed() is only available on borrowed wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Take ownership of a bytes object reference (no incref).
        pub fn owned(ptr: *c.PyObject) BytesBase(true) {
            if (comptime !owns) @compileError("owned() is only available on owned wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Release the owned reference. Calling this on a borrowed wrapper is
        /// a compile error.
        pub fn deinit(self: Self) void {
            if (comptime !owns) @compileError("cannot deinit a borrowed bytes wrapper");
            self.obj.deinit();
        }

        /// Return the byte length.
        pub fn len(self: Self) PyError!usize {
            return PyBytes.size(self.obj.ptr);
        }

        /// Borrow the underlying bytes as a slice (valid while the bytes object lives).
        pub fn slice(self: Self) PyError![]const u8 {
            return PyBytes.slice(self.obj.ptr);
        }
    };
}

/// Borrowed bytes wrapper (`fromPy` parameter type).
pub const Bytes = BytesBase(false);
/// Owned bytes wrapper.
pub const OwnedBytes = BytesBase(true);
/// Wrapper for bytes-like objects (bytes or buffer) without copying.
pub const BytesView = struct {
    len_value: usize,
    storage: Storage,

    const Storage = union(enum) {
        bytes: OwnedObject,
        buffer: Buffer,
    };

    /// Create a bytes view from bytes or a buffer-capable object.
    pub fn fromObject(obj: anytype) PyError!BytesView {
        const view = asObject(obj);
        if (view.isBytes()) {
            const owned = view.incref();
            const len_value = try PyBytes.size(owned.ptr);
            return .{ .len_value = len_value, .storage = .{ .bytes = owned } };
        }

        var buffer: Buffer = try .fromObject(view);
        const len_value = buffer.len();
        return .{ .len_value = len_value, .storage = .{ .buffer = buffer } };
    }

    /// Return true if this view wraps a bytes object.
    pub fn isBytes(self: *const BytesView) bool {
        return self.storage == .bytes;
    }

    /// Return true if this view wraps a buffer.
    pub fn isBuffer(self: *const BytesView) bool {
        return self.storage == .buffer;
    }

    /// Return the byte length.
    pub fn len(self: *const BytesView) usize {
        return self.len_value;
    }

    /// Borrow the underlying bytes as a slice (valid while the view lives).
    pub fn slice(self: *const BytesView) PyError![]const u8 {
        switch (self.storage) {
            .bytes => |obj| return PyBytes.slice(obj.ptr),
            .buffer => |buf| return buf.slice(),
        }
    }

    /// Clone this view, retaining ownership of the underlying storage.
    pub fn clone(self: *const BytesView) PyError!BytesView {
        switch (self.storage) {
            .bytes => |obj| return .{
                .len_value = self.len_value,
                .storage = .{ .bytes = obj.incref() },
            },
            .buffer => |buf| {
                var cloned = try buf.clone();
                return .{
                    .len_value = cloned.len(),
                    .storage = .{ .buffer = cloned },
                };
            },
        }
    }

    /// Release owned references.
    pub fn deinit(self: *BytesView) void {
        switch (self.storage) {
            .bytes => |obj| obj.deinit(),
            .buffer => |*buf| buf.release(),
        }
        self.* = undefined;
    }
};

/// Wrapper for `str | bytes | bytearray | memoryview` inputs as bytes.
///
/// Unicode strings are borrowed as UTF-8 slices (the Python object must
/// outlive the wrapper). Bytes-like objects are held through a `BytesView`
/// that owns an incremented reference or an exported buffer view.
pub const StrOrBytes = struct {
    len_value: usize,
    storage: Storage,

    const Storage = union(enum) {
        unicode: []const u8,
        view: BytesView,
    };

    /// Wrap a unicode string or bytes-like object.
    pub fn fromObject(obj: anytype) PyError!StrOrBytes {
        const object_view = asObject(obj);
        if (object_view.isUnicode()) {
            const bytes = try PyUnicode.slice(object_view.ptr);
            return .{ .len_value = bytes.len, .storage = .{ .unicode = bytes } };
        }
        if (!object_view.isBytes() and !object_view.isBuffer()) {
            return raise(.TypeError, "expected str, bytes, bytearray, or memoryview");
        }
        var view: BytesView = try .fromObject(object_view);
        errdefer view.deinit();
        return .{ .len_value = view.len(), .storage = .{ .view = view } };
    }

    /// Return the byte length.
    pub fn len(self: *const StrOrBytes) usize {
        return self.len_value;
    }

    /// Borrow the underlying bytes as a slice (valid while the wrapper lives).
    pub fn slice(self: *const StrOrBytes) PyError![]const u8 {
        return switch (self.storage) {
            .unicode => |bytes| bytes,
            .view => |view| view.slice(),
        };
    }

    /// Release owned bytes or buffer-view references; no-op for strings.
    pub fn deinit(self: StrOrBytes) void {
        switch (self.storage) {
            .unicode => {},
            .view => |view| {
                var owned = view;
                owned.deinit();
            },
        }
    }
};

/// Wrapper for Python binary reader objects via std.Io.Reader.
pub const IoReader = struct {
    obj: OwnedObject,
    interface: Io.Reader,

    /// Owned buffer with the number of bytes read.
    pub const Slice = struct {
        buf: []u8,
        len: usize,

        /// Free the owned buffer.
        pub fn deinit(self: *Slice, allocator: Allocator) void {
            allocator.free(self.buf);
            self.* = undefined;
        }

        /// Return the valid data slice.
        pub fn slice(self: *const Slice) []const u8 {
            return self.buf[0..self.len];
        }
    };

    /// Create a new IO reader from a Python object with readinto().
    pub fn init(obj: anytype, buffer: []u8) PyError!IoReader {
        const view = asObject(obj);
        return .{
            .obj = view.incref(),
            .interface = initInterface(buffer),
        };
    }

    /// Create an unbuffered IO reader (no internal buffer).
    pub fn initUnbuffered(obj: anytype) PyError!IoReader {
        return init(obj, &.{});
    }

    pub fn initInterface(buffer: []u8) Io.Reader {
        return .{
            .vtable = &.{ .stream = IoReader.stream },
            .buffer = buffer,
            .seek = 0,
            .end = 0,
        };
    }

    /// Release the held reference.
    pub fn deinit(self: *IoReader) void {
        self.obj.deinit();
        self.* = undefined;
    }

    /// Read up to buffer.len bytes into buffer.
    pub fn readAll(self: *IoReader, buffer: []u8) PyError![]const u8 {
        const n = self.interface.readSliceShort(buffer) catch |err| switch (err) {
            error.ReadFailed => {
                try errors.reraise();
                return raise(.RuntimeError, "read failed");
            },
        };
        return buffer[0..n];
    }

    /// Allocate a buffer of len and read up to len bytes into it.
    /// Caller owns the returned buffer and must free it with allocator.free.
    pub fn readAllAlloc(self: *IoReader, allocator: Allocator, len: usize) PyError!Slice {
        const buf = try allocator.alloc(u8, len);
        errdefer allocator.free(buf);
        const data = try self.readAll(buf);
        return .{ .buf = buf, .len = data.len };
    }

    /// Append all remaining bytes into list until EOF.
    pub fn appendRemainingUnlimited(
        self: *IoReader,
        allocator: Allocator,
        list: *std.ArrayList(u8),
    ) PyError!void {
        self.interface.appendRemainingUnlimited(allocator, list) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.ReadFailed => {
                try errors.reraise();
                return raise(.RuntimeError, "read failed");
            },
        };
    }

    fn stream(r: *Io.Reader, w: *Io.Writer, limit: Io.Limit) Io.Reader.StreamError!usize {
        const self: *IoReader = @alignCast(@fieldParentPtr("interface", r));
        const dest = limit.slice(try w.writableSliceGreedy(1));
        if (dest.len == 0) return 0;

        const memview = PyMemoryView.fromMemory(dest.ptr, dest.len, c.PyBUF_WRITE) catch return error.ReadFailed;
        defer PyObject.decRef(memview);

        const result = self.obj.callMethod("readinto", .{memview}) catch return error.ReadFailed;
        defer result.deinit();

        const n_signed = result.as(i64) catch return error.ReadFailed;
        if (n_signed < 0) return error.ReadFailed;
        const n: usize = @intCast(n_signed);
        if (n == 0) return error.EndOfStream;
        if (n > dest.len) return error.ReadFailed;
        w.advance(n);
        return n;
    }
};

/// Wrapper for Python binary writer objects via std.Io.Writer.
pub const IoWriter = struct {
    obj: OwnedObject,
    interface: Io.Writer,

    /// Create a new IO writer from a Python object with write().
    pub fn init(obj: anytype, buffer: []u8) PyError!IoWriter {
        const view = asObject(obj);
        return .{
            .obj = view.incref(),
            .interface = initInterface(buffer),
        };
    }

    /// Create an unbuffered IO writer (no internal buffer).
    pub fn initUnbuffered(obj: anytype) PyError!IoWriter {
        return init(obj, &.{});
    }

    pub fn initInterface(buffer: []u8) Io.Writer {
        return .{
            .vtable = &.{ .drain = IoWriter.drain },
            .buffer = buffer,
            .end = 0,
        };
    }

    /// Write all bytes to the underlying stream.
    pub fn writeAll(self: *IoWriter, bytes: []const u8) PyError!void {
        const writer = &self.interface;
        writer.writeAll(bytes) catch |err| switch (err) {
            error.WriteFailed => {
                try errors.reraise();
                return raise(.RuntimeError, "write failed");
            },
        };
    }

    /// Flush buffered data to the underlying stream.
    pub fn flush(self: *IoWriter) PyError!void {
        const writer = &self.interface;
        writer.flush() catch |err| switch (err) {
            error.WriteFailed => {
                try errors.reraise();
                return raise(.RuntimeError, "flush failed");
            },
        };
    }

    /// Release the held reference.
    pub fn deinit(self: *IoWriter) void {
        self.obj.deinit();
        self.* = undefined;
    }

    fn drain(w: *Io.Writer, data: []const []const u8, splat: usize) Io.Writer.Error!usize {
        const self: *IoWriter = @alignCast(@fieldParentPtr("interface", w));
        if (w.end != 0) {
            const buffered = w.buffered();
            const n = try self.writeSlice(buffered);
            _ = w.consume(n);
            if (n < buffered.len) return 0;
        }

        if (data.len == 0) return 0;
        var written: usize = 0;
        for (data[0 .. data.len - 1]) |slice| {
            if (slice.len == 0) continue;
            const n = try self.writeSlice(slice);
            written += n;
            if (n < slice.len) return written;
        }

        const pattern = data[data.len - 1];
        if (pattern.len == 0 or splat == 0) return written;
        var i: usize = 0;
        while (i < splat) : (i += 1) {
            const n = try self.writeSlice(pattern);
            written += n;
            if (n < pattern.len) return written;
        }
        return written;
    }

    fn writeSlice(self: *IoWriter, bytes: []const u8) Io.Writer.Error!usize {
        if (bytes.len == 0) return 0;
        const ptr: [*]u8 = @ptrCast(@constCast(bytes.ptr));
        const memview = PyMemoryView.fromMemory(ptr, bytes.len, c.PyBUF_READ) catch return error.WriteFailed;
        defer PyObject.decRef(memview);

        const result = self.obj.callMethod("write", .{memview}) catch return error.WriteFailed;
        defer result.deinit();

        const n_signed = result.as(i64) catch return error.WriteFailed;
        if (n_signed < 0) return error.WriteFailed;
        const n: usize = @intCast(n_signed);
        if (n > bytes.len) return error.WriteFailed;
        if (n == 0) return error.WriteFailed;
        return n;
    }
};

/// Default internal buffer size for buffered IO adapters (8 KiB).
pub const default_io_buffer_size: usize = 8 * 1024;

const IoReaderState = struct {
    inner: IoReader,
    buffer: []u8,
    owns_buffer: bool,
    managed: bool = false,
    released: bool = false,
};

const IoWriterState = struct {
    inner: IoWriter,
    buffer: []u8,
    owns_buffer: bool,
    managed: bool = false,
    released: bool = false,
};

fn allocateIoBuffer(size: usize) PyError![]u8 {
    if (size == 0) return &.{};
    return ffi.allocator.alloc(u8, size) catch return raise(.MemoryError, "out of memory");
}

fn createIoReaderState(obj: Object, buffer: []u8, owns_buffer: bool) PyError!*IoReaderState {
    const state = ffi.allocator.create(IoReaderState) catch return raise(.MemoryError, "out of memory");
    state.* = .{
        .inner = .{
            .obj = obj.incref(),
            .interface = IoReader.initInterface(buffer),
        },
        .buffer = buffer,
        .owns_buffer = owns_buffer,
    };
    return state;
}

fn createOwnedIoReaderState(obj: Object, buffer_size: usize) PyError!*IoReaderState {
    const buffer = try allocateIoBuffer(buffer_size);
    errdefer if (buffer.len != 0) ffi.allocator.free(buffer);
    return createIoReaderState(obj, buffer, buffer.len != 0);
}

fn releaseIoReaderState(state: *IoReaderState) void {
    if (state.released) return;
    state.released = true;
    const obj = state.inner.obj;
    state.inner.obj = .{ .ptr = ffi.pyNone() };
    state.inner.interface = Io.Reader.failing;
    obj.deinit();
    if (state.owns_buffer and state.buffer.len != 0) {
        ffi.allocator.free(state.buffer);
    }
    state.buffer = &.{};
    state.owns_buffer = false;
}

fn createIoWriterState(obj: Object, buffer: []u8, owns_buffer: bool) PyError!*IoWriterState {
    const state = ffi.allocator.create(IoWriterState) catch return raise(.MemoryError, "out of memory");
    state.* = .{
        .inner = .{
            .obj = obj.incref(),
            .interface = IoWriter.initInterface(buffer),
        },
        .buffer = buffer,
        .owns_buffer = owns_buffer,
    };
    return state;
}

fn createOwnedIoWriterState(obj: Object, buffer_size: usize) PyError!*IoWriterState {
    const buffer = try allocateIoBuffer(buffer_size);
    errdefer if (buffer.len != 0) ffi.allocator.free(buffer);
    return createIoWriterState(obj, buffer, buffer.len != 0);
}

fn releaseIoWriterState(state: *IoWriterState) void {
    if (state.released) return;
    state.released = true;
    const obj = state.inner.obj;
    state.inner.obj = .{ .ptr = ffi.pyNone() };
    state.inner.interface = Io.Writer.failing;
    obj.deinit();
    if (state.owns_buffer and state.buffer.len != 0) {
        ffi.allocator.free(state.buffer);
    }
    state.buffer = &.{};
    state.owns_buffer = false;
}

/// Typed buffered reader parameter for call boundaries.
///
/// Wrap a Python binary-reader object (`readinto`) with an owned 8 KiB
/// buffer. When used as a binding parameter, the dispatcher marks the adapter
/// as managed and releases it automatically after the call, including on
/// errors. Handlers may still call `deinit()` explicitly; the shared state
/// makes that safe and prevents a double release.
pub const IoBufferedReader = struct {
    state: *IoReaderState,

    /// Default buffer size allocated by `init` and binding parameter conversion.
    pub const default_buffer_size: usize = default_io_buffer_size;

    /// Wrap a Python binary reader with a default-sized internal buffer.
    /// Takes its own reference to `obj`.
    pub fn init(obj: anytype) PyError!IoBufferedReader {
        return .{ .state = try createOwnedIoReaderState(asObject(obj), default_buffer_size) };
    }

    /// Wrap a Python binary reader using a borrowed caller-provided buffer.
    /// The buffer must outlive the adapter. Takes its own reference to `obj`.
    pub fn initWithBuffer(obj: anytype, buffer: []u8) PyError!IoBufferedReader {
        return .{ .state = try createIoReaderState(asObject(obj), buffer, false) };
    }

    /// Create an owning adapter from a Python object (`py.fromPy` entry point).
    pub fn fromObject(obj: anytype) PyError!IoBufferedReader {
        return init(obj);
    }

    /// Release the held Python reference and internal buffer. Safe when called
    /// from a handler; managed binding parameters are finalized by dispatch.
    pub fn deinit(self: *IoBufferedReader) void {
        const state = self.state;
        releaseIoReaderState(state);
        if (!state.managed) ffi.allocator.destroy(state);
        self.* = undefined;
    }

    /// Internal: release a managed binding parameter. Called by method dispatch.
    pub fn deinitManaged(self: *IoBufferedReader) void {
        const state = self.state;
        releaseIoReaderState(state);
        ffi.allocator.destroy(state);
        self.* = undefined;
    }

    /// Internal: mark this adapter as owned by binding auto-cleanup.
    pub fn markManaged(self: *IoBufferedReader) void {
        self.state.managed = true;
    }

    /// Borrow the underlying Zig `std.Io.Reader` interface.
    pub fn reader(self: IoBufferedReader) *Io.Reader {
        return &self.state.inner.interface;
    }

    /// Read up to `buffer.len` bytes.
    pub fn readAll(self: IoBufferedReader, buffer: []u8) PyError![]const u8 {
        return self.state.inner.readAll(buffer);
    }

    /// Allocate `len` bytes and read up to `len` bytes into them.
    pub fn readAllAlloc(
        self: IoBufferedReader,
        allocator: Allocator,
        len: usize,
    ) PyError!IoReader.Slice {
        return self.state.inner.readAllAlloc(allocator, len);
    }

    /// Append all remaining bytes into `list` until EOF.
    pub fn appendRemainingUnlimited(
        self: IoBufferedReader,
        allocator: Allocator,
        list: *std.ArrayList(u8),
    ) PyError!void {
        return self.state.inner.appendRemainingUnlimited(allocator, list);
    }
};

/// Typed unbuffered reader parameter for call boundaries.
///
/// Like `IoBufferedReader`, but performs `readinto` directly into the caller's
/// destination slice without read-ahead buffering. Automatically released
/// when used as a binding parameter.
pub const IoUnbufferedReader = struct {
    state: *IoReaderState,

    /// Wrap a Python binary reader without an internal buffer.
    /// Takes its own reference to `obj`.
    pub fn init(obj: anytype) PyError!IoUnbufferedReader {
        return .{ .state = try createIoReaderState(asObject(obj), &.{}, false) };
    }

    /// Create an owning adapter from a Python object (`py.fromPy` entry point).
    pub fn fromObject(obj: anytype) PyError!IoUnbufferedReader {
        return init(obj);
    }

    /// Release the held Python reference. Safe when called from a handler;
    /// managed binding parameters are finalized by dispatch.
    pub fn deinit(self: *IoUnbufferedReader) void {
        const state = self.state;
        releaseIoReaderState(state);
        if (!state.managed) ffi.allocator.destroy(state);
        self.* = undefined;
    }

    /// Internal: release a managed binding parameter. Called by method dispatch.
    pub fn deinitManaged(self: *IoUnbufferedReader) void {
        const state = self.state;
        releaseIoReaderState(state);
        ffi.allocator.destroy(state);
        self.* = undefined;
    }

    /// Internal: mark this adapter as owned by binding auto-cleanup.
    pub fn markManaged(self: *IoUnbufferedReader) void {
        self.state.managed = true;
    }

    /// Borrow the underlying Zig `std.Io.Reader` interface.
    pub fn reader(self: IoUnbufferedReader) *Io.Reader {
        return &self.state.inner.interface;
    }

    /// Read up to `buffer.len` bytes.
    pub fn readAll(self: IoUnbufferedReader, buffer: []u8) PyError![]const u8 {
        return self.state.inner.readAll(buffer);
    }

    /// Allocate `len` bytes and read up to `len` bytes into them.
    pub fn readAllAlloc(
        self: IoUnbufferedReader,
        allocator: Allocator,
        len: usize,
    ) PyError!IoReader.Slice {
        return self.state.inner.readAllAlloc(allocator, len);
    }

    /// Append all remaining bytes into `list` until EOF.
    pub fn appendRemainingUnlimited(
        self: IoUnbufferedReader,
        allocator: Allocator,
        list: *std.ArrayList(u8),
    ) PyError!void {
        return self.state.inner.appendRemainingUnlimited(allocator, list);
    }
};

/// Typed buffered writer parameter for call boundaries.
///
/// Wrap a Python binary-writer object (`write`) with an owned 8 KiB buffer.
/// When used as a binding parameter, the dispatcher marks the adapter as
/// managed, flushes buffered bytes on successful return, and releases it
/// automatically on success and error. Handlers may call `deinit()`
/// explicitly; the shared state prevents a double release.
pub const IoBufferedWriter = struct {
    state: *IoWriterState,

    /// Default buffer size allocated by `init` and binding parameter conversion.
    pub const default_buffer_size: usize = default_io_buffer_size;

    /// Wrap a Python binary writer with a default-sized internal buffer.
    /// Takes its own reference to `obj`.
    pub fn init(obj: anytype) PyError!IoBufferedWriter {
        return .{ .state = try createOwnedIoWriterState(asObject(obj), default_buffer_size) };
    }

    /// Wrap a Python binary writer using a borrowed caller-provided buffer.
    /// The buffer must outlive the adapter. Takes its own reference to `obj`.
    pub fn initWithBuffer(obj: anytype, buffer: []u8) PyError!IoBufferedWriter {
        return .{ .state = try createIoWriterState(asObject(obj), buffer, false) };
    }

    /// Create an owning adapter from a Python object (`py.fromPy` entry point).
    pub fn fromObject(obj: anytype) PyError!IoBufferedWriter {
        return init(obj);
    }

    /// Release the held Python reference and internal buffer. Buffered bytes
    /// are not flushed by `deinit`; call `flush()` first when needed.
    pub fn deinit(self: *IoBufferedWriter) void {
        const state = self.state;
        releaseIoWriterState(state);
        if (!state.managed) ffi.allocator.destroy(state);
        self.* = undefined;
    }

    /// Internal: release a managed binding parameter. Called by method dispatch.
    pub fn deinitManaged(self: *IoBufferedWriter) void {
        const state = self.state;
        releaseIoWriterState(state);
        ffi.allocator.destroy(state);
        self.* = undefined;
    }

    /// Internal: mark this adapter as owned by binding auto-cleanup.
    pub fn markManaged(self: *IoBufferedWriter) void {
        self.state.managed = true;
    }

    /// Borrow the underlying Zig `std.Io.Writer` interface.
    pub fn writer(self: IoBufferedWriter) *Io.Writer {
        return &self.state.inner.interface;
    }

    /// Write all bytes to the underlying stream, buffering where possible.
    pub fn writeAll(self: IoBufferedWriter, bytes: []const u8) PyError!void {
        return self.state.inner.writeAll(bytes);
    }

    /// Flush buffered data to the underlying stream.
    pub fn flush(self: IoBufferedWriter) PyError!void {
        return self.state.inner.flush();
    }

    /// Internal: flush on successful binding return. No-op after explicit deinit.
    pub fn flushForFinish(self: *IoBufferedWriter) PyError!void {
        if (self.state.released) return;
        return self.flush();
    }
};

/// Typed unbuffered writer parameter for call boundaries.
///
/// Like `IoBufferedWriter`, but forwards `write` calls immediately without an
/// internal buffer. Automatically released when used as a binding parameter.
pub const IoUnbufferedWriter = struct {
    state: *IoWriterState,

    /// Wrap a Python binary writer without an internal buffer.
    /// Takes its own reference to `obj`.
    pub fn init(obj: anytype) PyError!IoUnbufferedWriter {
        return .{ .state = try createIoWriterState(asObject(obj), &.{}, false) };
    }

    /// Create an owning adapter from a Python object (`py.fromPy` entry point).
    pub fn fromObject(obj: anytype) PyError!IoUnbufferedWriter {
        return init(obj);
    }

    /// Release the held Python reference. Safe when called from a handler;
    /// managed binding parameters are finalized by dispatch.
    pub fn deinit(self: *IoUnbufferedWriter) void {
        const state = self.state;
        releaseIoWriterState(state);
        if (!state.managed) ffi.allocator.destroy(state);
        self.* = undefined;
    }

    /// Internal: release a managed binding parameter. Called by method dispatch.
    pub fn deinitManaged(self: *IoUnbufferedWriter) void {
        const state = self.state;
        releaseIoWriterState(state);
        ffi.allocator.destroy(state);
        self.* = undefined;
    }

    /// Internal: mark this adapter as owned by binding auto-cleanup.
    pub fn markManaged(self: *IoUnbufferedWriter) void {
        self.state.managed = true;
    }

    /// Borrow the underlying Zig `std.Io.Writer` interface.
    pub fn writer(self: IoUnbufferedWriter) *Io.Writer {
        return &self.state.inner.interface;
    }

    /// Write all bytes to the underlying stream immediately.
    pub fn writeAll(self: IoUnbufferedWriter, bytes: []const u8) PyError!void {
        return self.state.inner.writeAll(bytes);
    }

    /// Flush the underlying stream (a no-op for the unbuffered adapter).
    pub fn flush(self: IoUnbufferedWriter) PyError!void {
        return self.state.inner.flush();
    }
};

/// Wrapper for Python buffer protocol.
pub const Buffer = struct {
    view: c.Py_buffer,

    /// Request a buffer view (read-only); release when done.
    pub fn init(obj: anytype) PyError!Buffer {
        const view = try PyBuffer.get(asObject(obj).ptr, c.PyBUF_SIMPLE);
        return .{ .view = view };
    }

    /// Request a buffer view from a buffer-capable object; release when done.
    pub fn fromObject(obj: anytype) PyError!Buffer {
        const object_view = asObject(obj);
        if (!object_view.isBuffer()) return raise(.TypeError, "expected buffer");
        return init(object_view);
    }

    /// Release the buffer view.
    pub fn release(self: *Buffer) void {
        PyBuffer.release(&self.view);
    }

    /// Clone this buffer view by requesting a new view from the exporter.
    pub fn clone(self: *const Buffer) PyError!Buffer {
        const obj = self.view.obj orelse return raise(.RuntimeError, "buffer missing owner");
        return init(.borrowed(obj));
    }

    /// Return the byte length.
    pub fn len(self: *const Buffer) usize {
        return @intCast(self.view.len);
    }

    /// Borrow the underlying bytes as a slice (valid until released).
    pub fn slice(self: *const Buffer) []const u8 {
        const ptr: [*]const u8 = @ptrCast(self.view.buf);
        return ptr[0..self.len()];
    }
};

/// Flags passed to a `bf_getbuffer` export handler.
pub const BufferFlags = struct {
    raw: c_int,

    /// True when the consumer requests a writable view (`PyBUF_WRITABLE`).
    pub fn isWritable(self: BufferFlags) bool {
        return (self.raw & c.PyBUF_WRITABLE) != 0;
    }

    /// True when the consumer requests a format string (`PyBUF_FORMAT`).
    pub fn hasFormat(self: BufferFlags) bool {
        return (self.raw & c.PyBUF_FORMAT) == c.PyBUF_FORMAT;
    }

    /// True when the consumer requests shape information (`PyBUF_ND`).
    pub fn hasNd(self: BufferFlags) bool {
        return (self.raw & c.PyBUF_ND) == c.PyBUF_ND;
    }

    /// True when the consumer requests strides (`PyBUF_STRIDES`).
    pub fn hasStrides(self: BufferFlags) bool {
        return (self.raw & c.PyBUF_STRIDES) == c.PyBUF_STRIDES;
    }

    /// True when the consumer requests indirect suboffsets (`PyBUF_INDIRECT`).
    pub fn hasIndirect(self: BufferFlags) bool {
        return (self.raw & c.PyBUF_INDIRECT) == c.PyBUF_INDIRECT;
    }

    /// True when C-contiguous layout is requested (`PyBUF_C_CONTIGUOUS`).
    pub fn isCContiguous(self: BufferFlags) bool {
        return (self.raw & c.PyBUF_C_CONTIGUOUS) == c.PyBUF_C_CONTIGUOUS;
    }

    /// True when Fortran-contiguous layout is requested (`PyBUF_F_CONTIGUOUS`).
    pub fn isFContiguous(self: BufferFlags) bool {
        return (self.raw & c.PyBUF_F_CONTIGUOUS) == c.PyBUF_F_CONTIGUOUS;
    }

    /// True when any contiguous layout is requested (`PyBUF_ANY_CONTIGUOUS`).
    pub fn isAnyContiguous(self: BufferFlags) bool {
        return (self.raw & c.PyBUF_ANY_CONTIGUOUS) == c.PyBUF_ANY_CONTIGUOUS;
    }
};

/// Exported buffer descriptor returned by a `bf_getbuffer` handler.
///
/// All pointers and slices must remain valid until the matching release
/// handler runs (or until the object is released if no release handler is
/// installed). Slices stored in object payload storage or module-level
/// constants are safe because the export holds an owned reference to the
/// exporting object. The wrapper sets `Py_buffer.obj` and increments its
/// reference count when the export succeeds.
pub const BufferView = struct {
    buf: ?*anyopaque = null,
    len: usize = 0,
    itemsize: usize = 1,
    readonly: bool = false,
    format: ?[:0]const u8 = null,
    ndim: usize = 1,
    shape: ?[]const isize = null,
    strides: ?[]const isize = null,
    suboffsets: ?[]const isize = null,
    internal: ?*anyopaque = null,

    /// Create a writable byte view over `data`.
    pub fn fromSlice(data: []u8) BufferView {
        return .{
            .buf = @ptrCast(data.ptr),
            .len = data.len,
        };
    }

    /// Create a read-only byte view over `data`.
    pub fn fromConstSlice(data: []const u8) BufferView {
        return .{
            .buf = @ptrCast(@constCast(data.ptr)),
            .len = data.len,
            .readonly = true,
        };
    }

    /// Return a copy with the readonly flag set.
    pub fn withReadonly(self: BufferView, readonly: bool) BufferView {
        var next = self;
        next.readonly = readonly;
        return next;
    }

    /// Return a copy with the format string set.
    pub fn withFormat(self: BufferView, format: [:0]const u8) BufferView {
        var next = self;
        next.format = format;
        return next;
    }

    /// Return a copy with the item size set.
    pub fn withItemsize(self: BufferView, itemsize: usize) BufferView {
        var next = self;
        next.itemsize = itemsize;
        return next;
    }

    /// Return a copy with shape metadata and matching ndim.
    pub fn withShape(self: BufferView, shape: []const isize) BufferView {
        var next = self;
        next.shape = shape;
        next.ndim = shape.len;
        return next;
    }

    /// Return a copy with strides metadata.
    pub fn withStrides(self: BufferView, strides: []const isize) BufferView {
        var next = self;
        next.strides = strides;
        return next;
    }

    /// Return a copy with suboffsets metadata.
    pub fn withSuboffsets(self: BufferView, suboffsets: []const isize) BufferView {
        var next = self;
        next.suboffsets = suboffsets;
        return next;
    }

    /// Return a copy with an opaque per-export internal pointer.
    pub fn withInternal(self: BufferView, internal: ?*anyopaque) BufferView {
        var next = self;
        next.internal = internal;
        return next;
    }

    /// Validate and write this descriptor into a CPython `Py_buffer`.
    ///
    /// On success the view owns a new reference to `obj`. On error no
    /// reference is taken and the caller must return -1 to CPython.
    pub fn fillPyBuffer(
        self: BufferView,
        out: *c.Py_buffer,
        obj: *c.PyObject,
        raw_flags: c_int,
    ) PyError!void {
        out.* = mem.zeroes(c.Py_buffer);
        const flags: BufferFlags = .{ .raw = raw_flags };
        try validateBufferView(self, flags);
        out.buf = self.buf;
        out.len = @intCast(self.len);
        out.itemsize = @intCast(self.itemsize);
        out.readonly = @intFromBool(self.readonly);
        out.ndim = @intCast(self.ndim);
        out.internal = self.internal;
        out.format = try resolveBufferFormat(self, flags);
        out.shape = try resolveBufferShape(self, flags, out);
        out.strides = try resolveBufferStrides(self, flags, out);
        out.suboffsets = resolveBufferSuboffsets(self, flags);
        out.obj = obj;
        c.Py_IncRef(obj);
    }
};

/// Read-only snapshot of an exported `Py_buffer` passed to a release handler.
pub const BufferRef = struct {
    raw: *const c.Py_buffer,

    /// Return the underlying CPython view for escape-hatch access.
    pub fn rawPtr(self: BufferRef) *const c.Py_buffer {
        return self.raw;
    }

    /// Return the data pointer.
    pub fn buf(self: BufferRef) ?*anyopaque {
        return self.raw.buf;
    }

    /// Return the byte length.
    pub fn len(self: BufferRef) usize {
        const value = self.raw.len;
        return if (value <= 0) 0 else @intCast(value);
    }

    /// Return the item size in bytes.
    pub fn itemsize(self: BufferRef) usize {
        const value = self.raw.itemsize;
        return if (value <= 0) 0 else @intCast(value);
    }

    /// Return whether the exported view is read-only.
    pub fn readonly(self: BufferRef) bool {
        return self.raw.readonly != 0;
    }

    /// Return the number of dimensions.
    pub fn ndim(self: BufferRef) usize {
        const value = self.raw.ndim;
        return if (value <= 0) 0 else @intCast(value);
    }

    /// Return the format string, if one was exported.
    pub fn format(self: BufferRef) ?[:0]const u8 {
        if (self.raw.format == null) return null;
        const ptr: [*:0]const u8 = @ptrCast(self.raw.format);
        return mem.span(ptr);
    }

    /// Return the shape slice, if one was exported.
    pub fn shape(self: BufferRef) ?[]const isize {
        return sliceFromRaw(self.raw.shape, self.ndim());
    }

    /// Return the strides slice, if one was exported.
    pub fn strides(self: BufferRef) ?[]const isize {
        return sliceFromRaw(self.raw.strides, self.ndim());
    }

    /// Return the suboffsets slice, if one was exported.
    pub fn suboffsets(self: BufferRef) ?[]const isize {
        return sliceFromRaw(self.raw.suboffsets, self.ndim());
    }

    /// Return the opaque per-export internal pointer.
    pub fn internal(self: BufferRef) ?*anyopaque {
        return self.raw.internal;
    }

    /// Reconstruct a `BufferView` from the exported fields.
    pub fn toView(self: BufferRef) BufferView {
        return .{
            .buf = self.raw.buf,
            .len = self.len(),
            .itemsize = self.itemsize(),
            .readonly = self.readonly(),
            .format = self.format(),
            .ndim = self.ndim(),
            .shape = self.shape(),
            .strides = self.strides(),
            .suboffsets = self.suboffsets(),
            .internal = self.raw.internal,
        };
    }

    fn sliceFromRaw(ptr: [*c]c.Py_ssize_t, count: usize) ?[]const isize {
        if (ptr == null or count == 0) return null;
        const raw: [*]const isize = @ptrCast(ptr);
        return raw[0..count];
    }
};

const buffer_format_byte: [:0]const u8 = "B";

fn validateBufferView(view: BufferView, flags: BufferFlags) PyError!void {
    const max_size: usize = @intCast(std.math.maxInt(c.Py_ssize_t));
    if (flags.isWritable() and view.readonly) {
        return raise(.BufferError, "Object is not writable.");
    }
    if (view.itemsize == 0) {
        return raise(.ValueError, "buffer itemsize must be positive");
    }
    if (view.len > max_size) {
        return raise(.OverflowError, "buffer length exceeds Py_ssize_t");
    }
    if (view.itemsize > max_size) {
        return raise(.OverflowError, "buffer itemsize exceeds Py_ssize_t");
    }
    if (view.ndim == 0 or view.ndim > @as(usize, @intCast(c.PyBUF_MAX_NDIM))) {
        return raise(.BufferError, "buffer ndim is out of range");
    }
    if (view.buf == null and view.len != 0) {
        return raise(.BufferError, "buffer pointer is null");
    }
    if (view.shape) |shape| {
        if (shape.len != view.ndim) {
            return raise(.BufferError, "buffer shape length does not match ndim");
        }
    }
    if (view.strides) |strides| {
        if (strides.len != view.ndim) {
            return raise(.BufferError, "buffer strides length does not match ndim");
        }
    }
    if (view.suboffsets) |suboffsets| {
        if (suboffsets.len != view.ndim) {
            return raise(.BufferError, "buffer suboffsets length does not match ndim");
        }
    }
}

fn resolveBufferFormat(view: BufferView, flags: BufferFlags) PyError![*c]u8 {
    if (!flags.hasFormat()) return null;
    if (view.format) |format| return @ptrCast(@constCast(format.ptr));
    if (view.itemsize == 1) return @ptrCast(@constCast(buffer_format_byte.ptr));
    return raise(.BufferError, "buffer format is required when PyBUF_FORMAT is requested");
}

fn resolveBufferShape(
    view: BufferView,
    flags: BufferFlags,
    out: *c.Py_buffer,
) PyError![*c]c.Py_ssize_t {
    if (!flags.hasNd()) return null;
    if (view.shape) |shape| return @ptrCast(@constCast(shape.ptr));
    if (view.ndim != 1) {
        return raise(.BufferError, "buffer shape is required for multidimensional views");
    }
    if (view.itemsize != 1) {
        return raise(.BufferError, "buffer shape is required for itemsize > 1");
    }
    return &out.len;
}

fn resolveBufferStrides(
    view: BufferView,
    flags: BufferFlags,
    out: *c.Py_buffer,
) PyError![*c]c.Py_ssize_t {
    if (!flags.hasStrides()) return null;
    if (view.strides) |strides| return @ptrCast(@constCast(strides.ptr));
    if (view.ndim == 1) return &out.itemsize;
    return raise(.BufferError, "buffer strides are required for multidimensional views");
}

fn resolveBufferSuboffsets(view: BufferView, flags: BufferFlags) [*c]c.Py_ssize_t {
    if (!flags.hasIndirect()) return null;
    if (view.suboffsets) |suboffsets| return @ptrCast(@constCast(suboffsets.ptr));
    return null;
}

// TODO: Bring BigInt/Int back once allocator story is explicit at the API boundary.
// /// Wrapper for arbitrary-precision Python integers.
// pub const BigInt = struct {
//     value: big_int.Managed,
//
//     pub fn deinit(self: *BigInt) void {
//         self.value.deinit();
//     }
//
//     pub fn fromObject(obj: Object, allocator: Allocator) PyError!BigInt {
//         if (!obj.isLong()) return raise(.TypeError, "expected int");
//
//         const text_obj = try PyObject.str(obj.ptr);
//         defer PyObject.decRef(text_obj);
//         const text = try PyUnicode.slice(text_obj);
//         var managed: big_int.Managed = try .init(allocator);
//
//         errdefer managed.deinit();
//         managed.setString(10, text) catch |err| {
//             return switch (err) {
//                 error.OutOfMemory => error.OutOfMemory,
//                 error.InvalidCharacter, error.InvalidBase => raise(.ValueError, "invalid integer string"),
//             };
//         };
//         return .{ .value = managed };
//     }
//
//     pub fn toPyObject(self: BigInt, allocator: Allocator) PyError!*c.PyObject {
//         const text = try self.value.toConst().toStringAlloc(allocator, 10, .lower);
//         defer allocator.free(text);
//         const buf = try allocator.alloc(u8, text.len + 1);
//         defer allocator.free(buf);
//         @memcpy(buf[0..text.len], text);
//         buf[text.len] = 0;
//         const text_z: [:0]const u8 = buf[0..text.len :0];
//         return PyLong.fromString(text_z);
//     }
//
//     /// Return an owned Object (increments if needed).
//     pub fn toObject(self: BigInt, allocator: Allocator) PyError!Object {
//         const obj = try self.toPyObject(allocator);
//         return .owned(obj);
//     }
// };
//
// /// Unified Python int representation: fast 64-bit or allocated bigint.
// pub const Int = union(enum) {
//     small: Long,
//     big: BigInt,
//
//     pub fn deinit(self: *Int) void {
//         switch (self.*) {
//             .big => |*big| big.deinit(),
//             .small => {},
//         }
//     }
//
//     pub fn fromObject(obj: Object) PyError!Int {
//         if (!obj.isLong()) return raise(.TypeError, "expected int");
//         const parsed = try PyLong.asLongLongAndOverflow(obj.ptr);
//         if (parsed.overflow == 0) {
//             return .{ .small = .{ .signed = @intCast(parsed.value) } };
//         }
//         if (parsed.overflow > 0) {
//             const unsigned_value = PyLong.asUnsignedLongLong(obj.ptr) catch {
//                 PyErr.clear();
//                 return .{ .big = try .fromObject(obj) };
//             };
//             return .{ .small = .{ .unsigned = unsigned_value } };
//         }
//         return .{ .big = try .fromObject(obj) };
//     }
//
//     pub fn toPyObject(value: Int) PyError!*c.PyObject {
//         return switch (value) {
//             .small => |small| Long.toPyObject(small),
//             .big => |big| big.toPyObject(),
//         };
//     }
//
//     /// Return an owned Object (increments if needed).
//     pub fn toObject(value: Int) PyError!Object {
//         const obj = try value.toPyObject();
//         return .owned(obj);
//     }
// };

/// Result of parsing a Python int into a 64-bit signed/unsigned value.
pub const Long = union(enum) {
    signed: i64,
    unsigned: u64,

    pub fn fromObject(obj: anytype) PyError!Long {
        const object_view = asObject(obj);
        if (!object_view.isLong()) return raise(.TypeError, "expected int");
        const parsed = try PyLong.asLongLongAndOverflow(object_view.ptr);
        if (parsed.overflow == 0) {
            return .{ .signed = @intCast(parsed.value) };
        }
        if (parsed.overflow > 0) {
            const unsigned_value = try PyLong.asUnsignedLongLong(object_view.ptr);
            return .{ .unsigned = unsigned_value };
        }
        return raise(.OverflowError, "integer out of range");
    }

    pub fn unsignedMask(obj: anytype) PyError!u64 {
        const object_view = asObject(obj);
        if (!object_view.isLong()) return raise(.TypeError, "expected int");
        return PyLong.asUnsignedLongLongMask(object_view.ptr);
    }

    /// Parse a Python int as a signed 64-bit value, reporting overflow instead
    /// of raising `OverflowError`.
    ///
    /// Non-int inputs raise `TypeError`. Ints outside the `i64` range return a
    /// `LongOverflow` with a nonzero `overflow`, `value` set to -1, and no
    /// Python exception set.
    pub fn asI64Overflow(obj: anytype) PyError!LongOverflow {
        const object_view = asObject(obj);
        if (!object_view.isLong()) return raise(.TypeError, "expected int");
        return PyLong.asLongLongAndOverflow(object_view.ptr);
    }

    pub fn toPyObject(value: Long) PyError!*c.PyObject {
        return switch (value) {
            .signed => |v| PyLong.fromLongLong(v),
            .unsigned => |v| PyLong.fromUnsignedLongLong(v),
        };
    }

    /// Return an owned Object holding a new reference.
    pub fn toObject(value: Long) PyError!OwnedObject {
        const obj = try value.toPyObject();
        return .{ .ptr = obj };
    }

    pub fn fromString(text: [:0]const u8) PyError!OwnedObject {
        return .{ .ptr = try PyLong.fromString(text) };
    }
};

/// List wrapper parameterized on compile-time ownership.
pub fn ListBase(comptime owns: bool) type {
    return struct {
        obj: ObjectBase(owns),

        const Self = @This();

        /// Compile-time ownership flag: true for owned wrappers.
        pub const is_owned = owns;

        /// Borrow a list without changing refcount.
        pub fn borrowed(ptr: *c.PyObject) ListBase(false) {
            if (comptime owns) @compileError("borrowed() is only available on borrowed wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Take ownership of a list reference (no incref).
        pub fn owned(ptr: *c.PyObject) ListBase(true) {
            if (comptime !owns) @compileError("owned() is only available on owned wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Borrow a list without changing refcount.
        pub fn fromObject(obj: anytype) PyError!ListBase(false) {
            if (comptime owns) @compileError("fromObject returns a borrowed wrapper; use fromObjectOwned");
            const view = asObject(obj);
            if (!view.isList()) return raise(.TypeError, "expected list");
            return .{ .obj = .{ .ptr = view.ptr } };
        }

        /// Ensure an owned list wrapper, incref'ing an existing list.
        pub fn fromObjectOwned(obj: anytype) PyError!ListBase(true) {
            const view = asObject(obj);
            if (!view.isList()) return raise(.TypeError, "expected list");
            return .{ .obj = view.incref() };
        }

        /// Return a raw pointer for returning this wrapper to Python.
        pub fn toPyObject(self: Self) PyError!*c.PyObject {
            return self.obj.toPyObject();
        }

        /// Return a new owned Object referencing the same list.
        pub fn toObject(self: Self) PyError!OwnedObject {
            return self.obj.incref();
        }

        /// Increment the refcount and return an owned Object.
        pub fn incref(self: Self) OwnedObject {
            return self.obj.incref();
        }

        /// Consume this wrapper and return an owned Object.
        pub fn intoObject(self: Self) OwnedObject {
            return self.obj.intoObject();
        }

        /// Return a borrowed view of the same wrapper without changing refcounts.
        pub fn borrow(self: Self) ListBase(false) {
            return .{ .obj = self.obj.borrow() };
        }

        /// Release the owned reference. Calling this on a borrowed wrapper is
        /// a compile error.
        pub fn deinit(self: Self) void {
            if (comptime !owns) @compileError("cannot deinit a borrowed list wrapper");
            self.obj.deinit();
        }

        /// Create a new list with `size` preallocated NULL slots.
        ///
        /// This is fixed-size construction: fill every slot with `set` before the
        /// list is visible to Python. To build a list by appending, use `init(0)`
        /// with `append`, or use `fromSlice`/`from`.
        pub fn init(size: usize) PyError!ListBase(true) {
            return .{ .obj = .{ .ptr = try PyList.new(size) } };
        }

        /// Create a new list by converting each element; the list takes its own
        /// references and caller wrappers are not consumed.
        pub fn fromSlice(comptime T: type, values: []const T) PyError!ListBase(true) {
            var list: ListBase(true) = try .init(values.len);
            errdefer list.deinit();
            for (values, 0..) |v, i| try list.set(i, v);
            return list;
        }

        /// Create a new list from a Zig tuple literal.
        pub fn from(values: anytype) PyError!ListBase(true) {
            const T = @TypeOf(values);
            const info = @typeInfo(T);
            if (info != .@"struct" or !info.@"struct".is_tuple) {
                @compileError("List.from() expects a tuple literal");
            }
            const field_names = info.@"struct".field_names;
            var list: ListBase(true) = try .init(field_names.len);
            errdefer list.deinit();
            inline for (field_names, 0..) |field_name, i| {
                try list.set(i, @field(values, field_name));
            }
            return list;
        }

        /// Get the list length.
        pub fn len(self: Self) PyError!usize {
            return PyList.size(self.obj.ptr);
        }

        /// Borrow the item at the given index.
        pub fn get(self: Self, index: usize) PyError!Object {
            const item = try PyList.getItem(self.obj.ptr, index);
            return .borrowed(item);
        }

        /// Set the item at the given index without consuming `value`.
        /// The list takes its own reference, even when `set` fails.
        pub fn set(self: Self, index: usize, value: anytype) PyError!void {
            const value_obj = try toPyNewRef(@TypeOf(value), value);
            // PyList_SetItem steals value_obj even when it fails (e.g. out of range).
            try PyList.setItem(self.obj.ptr, index, value_obj);
        }

        /// Consuming variant of `set`: transfer `value` into the slot.
        ///
        /// Wrapper arguments follow `intoObject()` semantics: an owned wrapper
        /// transfers its reference without an extra incref and must not be used
        /// or `deinit()`ed afterwards, while a borrowed wrapper is incref'd
        /// once. Non-wrapper values are converted with a fresh reference.
        /// CPython's `PyList_SetItem` steals the reference even when the index
        /// is out of range, so the reference/value is consumed on both success
        /// and error. `set` remains the non-consuming variant.
        pub fn setOwned(self: Self, index: usize, value: anytype) PyError!void {
            const value_obj = try ownedSetValuePtr(value);
            // PyList_SetItem steals value_obj even when it fails (e.g. out of range).
            try PyList.setItem(self.obj.ptr, index, value_obj);
        }

        /// Append an item without consuming `value`.
        pub fn append(self: Self, value: anytype) PyError!void {
            const value_obj = try toPyNewRef(@TypeOf(value), value);
            defer PyObject.decRef(value_obj);
            try PyList.append(self.obj.ptr, value_obj);
        }

        /// Convert this list into an owned Zig slice; caller must free the buffer.
        pub fn toSlice(self: Self, comptime T: type, allocator: Allocator) PyError![]T {
            const size = try self.len();
            const buffer = try allocator.alloc(T, size);
            errdefer allocator.free(buffer);
            for (0..size) |i| {
                const item = try self.get(i);
                const value = try fromPy(T, item.ptr);
                buffer[i] = value;
            }
            return buffer;
        }
    };
}

/// Borrowed list wrapper (`fromPy` parameter type).
pub const List = ListBase(false);
/// Owned list wrapper.
pub const OwnedList = ListBase(true);

/// Dict wrapper parameterized on compile-time ownership.
pub fn DictBase(comptime owns: bool) type {
    return struct {
        obj: ObjectBase(owns),

        const Self = @This();

        /// Compile-time ownership flag: true for owned wrappers.
        pub const is_owned = owns;

        /// Borrow a dict without changing refcount.
        pub fn borrowed(ptr: *c.PyObject) DictBase(false) {
            if (comptime owns) @compileError("borrowed() is only available on borrowed wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Take ownership of a dict reference (no incref).
        pub fn owned(ptr: *c.PyObject) DictBase(true) {
            if (comptime !owns) @compileError("owned() is only available on owned wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Borrow a dict without changing refcount.
        pub fn fromObject(obj: anytype) PyError!DictBase(false) {
            if (comptime owns) @compileError("fromObject returns a borrowed wrapper; use fromObjectOwned");
            const view = asObject(obj);
            if (!view.isDict()) return raise(.TypeError, "expected dict");
            return .{ .obj = .{ .ptr = view.ptr } };
        }

        /// Ensure an owned dict wrapper, incref'ing an existing dict.
        pub fn fromObjectOwned(obj: anytype) PyError!DictBase(true) {
            const view = asObject(obj);
            if (!view.isDict()) return raise(.TypeError, "expected dict");
            return .{ .obj = view.incref() };
        }

        /// Return a raw pointer for returning this wrapper to Python.
        pub fn toPyObject(self: Self) PyError!*c.PyObject {
            return self.obj.toPyObject();
        }

        /// Return a new owned Object referencing the same dict.
        pub fn toObject(self: Self) PyError!OwnedObject {
            return self.obj.incref();
        }

        /// Increment the refcount and return an owned Object.
        pub fn incref(self: Self) OwnedObject {
            return self.obj.incref();
        }

        /// Consume this wrapper and return an owned Object.
        pub fn intoObject(self: Self) OwnedObject {
            return self.obj.intoObject();
        }

        /// Return a borrowed view of the same wrapper without changing refcounts.
        pub fn borrow(self: Self) DictBase(false) {
            return .{ .obj = self.obj.borrow() };
        }

        /// Release the owned reference. Calling this on a borrowed wrapper is
        /// a compile error.
        pub fn deinit(self: Self) void {
            if (comptime !owns) @compileError("cannot deinit a borrowed dict wrapper");
            self.obj.deinit();
        }

        /// Create a new dict.
        pub fn init() PyError!DictBase(true) {
            return .{ .obj = .{ .ptr = try PyDict.new() } };
        }

        /// Create a dict from key/value entries.
        pub fn fromEntries(
            comptime K: type,
            comptime V: type,
            entries: []const struct { key: K, value: V },
        ) PyError!DictBase(true) {
            var dict: DictBase(true) = try .init();
            errdefer dict.deinit();
            for (entries) |entry| {
                try dict.setItem(entry.key, entry.value);
            }
            return dict;
        }

        /// Get the dict length.
        pub fn len(self: Self) PyError!usize {
            return PyDict.size(self.obj.ptr);
        }

        /// Borrow a value by key without consuming `key`.
        pub fn getItem(self: Self, key: anytype) PyError!?Object {
            const key_obj = try toPyNewRef(@TypeOf(key), key);
            defer PyObject.decRef(key_obj);
            const item = try PyDict.getItemWithError(self.obj.ptr, key_obj);
            if (item == null) return null;
            return .borrowed(item.?);
        }

        /// Set a key to a value without consuming `key` or `value`.
        pub fn setItem(self: Self, key: anytype, value: anytype) PyError!void {
            const key_obj = try toPyNewRef(@TypeOf(key), key);
            defer PyObject.decRef(key_obj);
            const value_obj = try toPyNewRef(@TypeOf(value), value);
            defer PyObject.decRef(value_obj);
            try PyDict.setItem(self.obj.ptr, key_obj, value_obj);
        }

        /// Create an iterator over dict entries (borrowed references).
        pub fn iter(self: Self) DictIter {
            return .{ .dict = self.obj.ptr };
        }

        fn Entry(comptime K: type, comptime V: type) type {
            return struct { key: K, value: V };
        }

        /// Convert this dict into an owned slice of key/value pairs; caller must free the buffer.
        pub fn toEntries(
            self: Self,
            comptime K: type,
            comptime V: type,
            gpa: Allocator,
        ) PyError![]Entry(K, V) {
            const size = try self.len();
            const buffer = gpa.alloc(Entry(K, V), size) catch {
                return raise(.MemoryError, "out of memory");
            };
            errdefer gpa.free(buffer);

            var it = self.iter();
            var i: usize = 0;
            while (it.next()) |entry| {
                if (i >= size) break;
                const key = try fromPy(K, entry.key.ptr);
                const value = try fromPy(V, entry.value.ptr);
                buffer[i] = .{ .key = key, .value = value };
                i += 1;
            }
            return buffer[0..i];
        }
    };
}

/// Borrowed dict wrapper (`fromPy` parameter type).
pub const Dict = DictBase(false);
/// Owned dict wrapper.
pub const OwnedDict = DictBase(true);

/// Iterator over dict entries using PyDict_Next.
pub const DictIter = struct {
    dict: *c.PyObject,
    pos: c.Py_ssize_t = 0,

    /// Borrowed dict key/value pair.
    pub const Entry = struct {
        key: Object,
        value: Object,
    };

    /// Borrow a dict without changing refcount.
    pub fn fromObject(obj: anytype) PyError!DictIter {
        const view = asObject(obj);
        if (!view.isDict()) return raise(.TypeError, "expected dict");
        return .{ .dict = view.ptr };
    }

    pub fn fromPtr(ptr: *c.PyObject) PyError!DictIter {
        return .fromObject(ptr);
    }

    /// Return the next borrowed entry, or null when complete.
    pub fn next(self: *DictIter) ?Entry {
        const entry = PyDict.next(self.dict, &self.pos) orelse return null;
        return .{
            .key = Object.borrowed(entry.key),
            .value = Object.borrowed(entry.value),
        };
    }
};

/// Tuple wrapper parameterized on compile-time ownership.
pub fn TupleBase(comptime owns: bool) type {
    return struct {
        obj: ObjectBase(owns),

        const Self = @This();

        /// Compile-time ownership flag: true for owned wrappers.
        pub const is_owned = owns;

        /// Borrow a tuple without changing refcount.
        pub fn borrowed(ptr: *c.PyObject) TupleBase(false) {
            if (comptime owns) @compileError("borrowed() is only available on borrowed wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Take ownership of a tuple reference (no incref).
        pub fn owned(ptr: *c.PyObject) TupleBase(true) {
            if (comptime !owns) @compileError("owned() is only available on owned wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Borrow a tuple without changing refcount.
        pub fn fromObject(obj: anytype) PyError!TupleBase(false) {
            if (comptime owns) @compileError("fromObject returns a borrowed wrapper; use fromObjectOwned");
            const view = asObject(obj);
            if (!view.isTuple()) return raise(.TypeError, "expected tuple");
            return .{ .obj = .{ .ptr = view.ptr } };
        }

        /// Ensure an owned tuple wrapper, incref'ing an existing tuple.
        pub fn fromObjectOwned(obj: anytype) PyError!TupleBase(true) {
            const view = asObject(obj);
            if (!view.isTuple()) return raise(.TypeError, "expected tuple");
            return .{ .obj = view.incref() };
        }

        /// Return a raw pointer for returning this wrapper to Python.
        pub fn toPyObject(self: Self) PyError!*c.PyObject {
            return self.obj.toPyObject();
        }

        /// Return a new owned Object referencing the same tuple.
        pub fn toObject(self: Self) PyError!OwnedObject {
            return self.obj.incref();
        }

        /// Increment the refcount and return an owned Object.
        pub fn incref(self: Self) OwnedObject {
            return self.obj.incref();
        }

        /// Consume this wrapper and return an owned Object.
        pub fn intoObject(self: Self) OwnedObject {
            return self.obj.intoObject();
        }

        /// Return a borrowed view of the same wrapper without changing refcounts.
        pub fn borrow(self: Self) TupleBase(false) {
            return .{ .obj = self.obj.borrow() };
        }

        /// Release the owned reference. Calling this on a borrowed wrapper is
        /// a compile error.
        pub fn deinit(self: Self) void {
            if (comptime !owns) @compileError("cannot deinit a borrowed tuple wrapper");
            self.obj.deinit();
        }

        /// Create a new tuple with `size` preallocated NULL slots for `set`.
        pub fn init(size: usize) PyError!TupleBase(true) {
            return .{ .obj = .{ .ptr = try PyTuple.new(size) } };
        }

        /// Create a new tuple by converting each element; the tuple takes its own
        /// references and caller wrappers are not consumed.
        pub fn fromSlice(comptime T: type, values: []const T) PyError!TupleBase(true) {
            const tuple_obj = try PyTuple.new(values.len);
            errdefer PyObject.decRef(tuple_obj);
            for (values, 0..) |v, i| {
                const item_obj = try toPyNewRef(T, v);
                // PyTuple_SetItem steals the reference, including on error.
                try PyTuple.setItem(tuple_obj, i, item_obj);
            }
            return .{ .obj = .{ .ptr = tuple_obj } };
        }

        /// Create a new tuple from a Zig tuple literal.
        pub fn from(values: anytype) PyError!TupleBase(true) {
            const T = @TypeOf(values);
            const info = @typeInfo(T);
            if (info != .@"struct" or !info.@"struct".is_tuple) {
                @compileError("Tuple.from() expects a tuple literal");
            }
            const field_names = info.@"struct".field_names;
            const field_types = info.@"struct".field_types;
            const tuple_obj = try PyTuple.new(field_names.len);
            errdefer PyObject.decRef(tuple_obj);
            inline for (field_names, field_types, 0..) |field_name, field_type, i| {
                const item_obj = try toPyNewRef(field_type, @field(values, field_name));
                // PyTuple_SetItem steals the reference, including on error.
                try PyTuple.setItem(tuple_obj, i, item_obj);
            }
            return .{ .obj = .{ .ptr = tuple_obj } };
        }

        /// Get the tuple length.
        pub fn len(self: Self) PyError!usize {
            return PyTuple.size(self.obj.ptr);
        }

        /// Borrow the item at the given index.
        pub fn get(self: Self, index: usize) PyError!Object {
            const item = try PyTuple.getItem(self.obj.ptr, index);
            return .borrowed(item);
        }

        /// Set the item at the given index without consuming `value`.
        /// Intended for tuples created with `Tuple.init`; the tuple takes its own
        /// reference, even when `set` fails.
        pub fn set(self: Self, index: usize, value: anytype) PyError!void {
            const value_obj = try toPyNewRef(@TypeOf(value), value);
            // PyTuple_SetItem steals value_obj even when it fails (e.g. out of range).
            try PyTuple.setItem(self.obj.ptr, index, value_obj);
        }

        /// Consuming variant of `set`: transfer `value` into the slot.
        ///
        /// Wrapper arguments follow `intoObject()` semantics: an owned wrapper
        /// transfers its reference without an extra incref and must not be used
        /// or `deinit()`ed afterwards, while a borrowed wrapper is incref'd
        /// once. Non-wrapper values are converted with a fresh reference.
        /// Intended for tuples created with `Tuple.init`; CPython's
        /// `PyTuple_SetItem` steals the reference even when the index is out of
        /// range, so the reference/value is consumed on both success and error.
        /// `set` remains the non-consuming variant.
        pub fn setOwned(self: Self, index: usize, value: anytype) PyError!void {
            const value_obj = try ownedSetValuePtr(value);
            // PyTuple_SetItem steals value_obj even when it fails (e.g. out of range).
            try PyTuple.setItem(self.obj.ptr, index, value_obj);
        }

        /// Convert this tuple into an owned Zig slice; caller must free the buffer.
        pub fn toSlice(self: Self, comptime T: type, allocator: Allocator) PyError![]T {
            const size = try self.len();
            const buffer = allocator.alloc(T, size) catch return raise(.MemoryError, "out of memory");
            errdefer allocator.free(buffer);
            for (0..size) |i| {
                const item = try self.get(i);
                const value = try fromPy(T, item.ptr);
                buffer[i] = value;
            }
            return buffer;
        }
    };
}

/// Borrowed tuple wrapper (`fromPy` parameter type).
pub const Tuple = TupleBase(false);
/// Owned tuple wrapper.
pub const OwnedTuple = TupleBase(true);

/// Set wrapper parameterized on compile-time ownership.
pub fn SetBase(comptime owns: bool) type {
    return struct {
        obj: ObjectBase(owns),

        const Self = @This();

        /// Compile-time ownership flag: true for owned wrappers.
        pub const is_owned = owns;

        /// Borrow a set without changing refcount.
        pub fn borrowed(ptr: *c.PyObject) SetBase(false) {
            if (comptime owns) @compileError("borrowed() is only available on borrowed wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Take ownership of a set reference (no incref).
        pub fn owned(ptr: *c.PyObject) SetBase(true) {
            if (comptime !owns) @compileError("owned() is only available on owned wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Borrow a set without changing refcount.
        pub fn fromObject(obj: anytype) PyError!SetBase(false) {
            if (comptime owns) @compileError("fromObject returns a borrowed wrapper; use fromObjectOwned");
            const view = asObject(obj);
            if (!view.isSet()) return raise(.TypeError, "expected set");
            return .{ .obj = .{ .ptr = view.ptr } };
        }

        /// Ensure an owned set wrapper, incref'ing an existing set.
        pub fn fromObjectOwned(obj: anytype) PyError!SetBase(true) {
            const view = asObject(obj);
            if (!view.isSet()) return raise(.TypeError, "expected set");
            return .{ .obj = view.incref() };
        }

        /// Return a raw pointer for returning this wrapper to Python.
        pub fn toPyObject(self: Self) PyError!*c.PyObject {
            return self.obj.toPyObject();
        }

        /// Return a new owned Object referencing the same set.
        pub fn toObject(self: Self) PyError!OwnedObject {
            return self.obj.incref();
        }

        /// Increment the refcount and return an owned Object.
        pub fn incref(self: Self) OwnedObject {
            return self.obj.incref();
        }

        /// Consume this wrapper and return an owned Object.
        pub fn intoObject(self: Self) OwnedObject {
            return self.obj.intoObject();
        }

        /// Return a borrowed view of the same wrapper without changing refcounts.
        pub fn borrow(self: Self) SetBase(false) {
            return .{ .obj = self.obj.borrow() };
        }

        /// Release the owned reference. Calling this on a borrowed wrapper is
        /// a compile error.
        pub fn deinit(self: Self) void {
            if (comptime !owns) @compileError("cannot deinit a borrowed set wrapper");
            self.obj.deinit();
        }

        /// Create a new empty set.
        pub fn init() PyError!SetBase(true) {
            return .{ .obj = .{ .ptr = try PySet.new(null) } };
        }

        /// Create a set from a slice of Zig values.
        pub fn fromSlice(comptime T: type, values: []const T) PyError!SetBase(true) {
            var set: SetBase(true) = try .init();
            errdefer set.deinit();
            for (values) |value| try set.add(value);
            return set;
        }

        /// Create a set from a Zig tuple literal.
        pub fn from(values: anytype) PyError!SetBase(true) {
            const T = @TypeOf(values);
            const info = @typeInfo(T);
            if (info != .@"struct" or !info.@"struct".is_tuple) {
                @compileError("Set.from() expects a tuple literal");
            }
            const field_names = info.@"struct".field_names;
            var set: SetBase(true) = try .init();
            errdefer set.deinit();
            inline for (field_names) |field_name| {
                try set.add(@field(values, field_name));
            }
            return set;
        }

        /// Get the set length.
        pub fn len(self: Self) PyError!usize {
            return PySet.size(self.obj.ptr);
        }

        /// Return true if `key` is a member of the set.
        pub fn contains(self: Self, key: anytype) PyError!bool {
            const key_obj = try toPyNewRef(@TypeOf(key), key);
            defer PyObject.decRef(key_obj);
            return PySet.contains(self.obj.ptr, key_obj);
        }

        /// Add a key without consuming `key`.
        pub fn add(self: Self, key: anytype) PyError!void {
            const key_obj = try toPyNewRef(@TypeOf(key), key);
            defer PyObject.decRef(key_obj);
            try PySet.add(self.obj.ptr, key_obj);
        }

        /// Remove `key` if present; missing keys are ignored.
        pub fn discard(self: Self, key: anytype) PyError!void {
            const key_obj = try toPyNewRef(@TypeOf(key), key);
            defer PyObject.decRef(key_obj);
            try PySet.discard(self.obj.ptr, key_obj);
        }

        /// Remove all items from the set.
        pub fn clear(self: Self) PyError!void {
            try PySet.clear(self.obj.ptr);
        }

        /// Return a new iterator over the set items.
        pub fn iter(self: Self) PyError!Iterator {
            return self.obj.iter();
        }

        /// Copy the set items into an owned Zig slice; caller must free the buffer.
        pub fn toSlice(self: Self, comptime T: type, allocator: Allocator) PyError![]T {
            return iterateToSlice(T, self.obj.ptr, allocator);
        }
    };
}

/// Borrowed set wrapper (`fromPy` parameter type).
pub const Set = SetBase(false);
/// Owned set wrapper.
pub const OwnedSet = SetBase(true);

/// FrozenSet wrapper parameterized on compile-time ownership.
pub fn FrozenSetBase(comptime owns: bool) type {
    return struct {
        obj: ObjectBase(owns),

        const Self = @This();

        /// Compile-time ownership flag: true for owned wrappers.
        pub const is_owned = owns;

        /// Borrow a frozenset without changing refcount.
        pub fn borrowed(ptr: *c.PyObject) FrozenSetBase(false) {
            if (comptime owns) @compileError("borrowed() is only available on borrowed wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Take ownership of a frozenset reference (no incref).
        pub fn owned(ptr: *c.PyObject) FrozenSetBase(true) {
            if (comptime !owns) @compileError("owned() is only available on owned wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Borrow a frozenset without changing refcount.
        pub fn fromObject(obj: anytype) PyError!FrozenSetBase(false) {
            if (comptime owns) @compileError("fromObject returns a borrowed wrapper; use fromObjectOwned");
            const view = asObject(obj);
            if (!view.isFrozenSet()) return raise(.TypeError, "expected frozenset");
            return .{ .obj = .{ .ptr = view.ptr } };
        }

        /// Ensure an owned frozenset wrapper, incref'ing an existing frozenset.
        pub fn fromObjectOwned(obj: anytype) PyError!FrozenSetBase(true) {
            const view = asObject(obj);
            if (!view.isFrozenSet()) return raise(.TypeError, "expected frozenset");
            return .{ .obj = view.incref() };
        }

        /// Return a raw pointer for returning this wrapper to Python.
        pub fn toPyObject(self: Self) PyError!*c.PyObject {
            return self.obj.toPyObject();
        }

        /// Return a new owned Object referencing the same frozenset.
        pub fn toObject(self: Self) PyError!OwnedObject {
            return self.obj.incref();
        }

        /// Increment the refcount and return an owned Object.
        pub fn incref(self: Self) OwnedObject {
            return self.obj.incref();
        }

        /// Consume this wrapper and return an owned Object.
        pub fn intoObject(self: Self) OwnedObject {
            return self.obj.intoObject();
        }

        /// Return a borrowed view of the same wrapper without changing refcounts.
        pub fn borrow(self: Self) FrozenSetBase(false) {
            return .{ .obj = self.obj.borrow() };
        }

        /// Release the owned reference. Calling this on a borrowed wrapper is
        /// a compile error.
        pub fn deinit(self: Self) void {
            if (comptime !owns) @compileError("cannot deinit a borrowed frozenset wrapper");
            self.obj.deinit();
        }

        /// Create a new empty frozenset.
        pub fn init() PyError!FrozenSetBase(true) {
            return .{ .obj = .{ .ptr = try PySet.frozenNew(null) } };
        }

        /// Create a frozenset from a slice of Zig values.
        pub fn fromSlice(comptime T: type, values: []const T) PyError!FrozenSetBase(true) {
            var set: SetBase(true) = try Set.fromSlice(T, values);
            defer set.deinit();
            return .{ .obj = .{ .ptr = try PySet.frozenNew(set.obj.ptr) } };
        }

        /// Create a frozenset from a Zig tuple literal.
        pub fn from(values: anytype) PyError!FrozenSetBase(true) {
            var set: SetBase(true) = try Set.from(values);
            defer set.deinit();
            return .{ .obj = .{ .ptr = try PySet.frozenNew(set.obj.ptr) } };
        }

        /// Get the frozenset length.
        pub fn len(self: Self) PyError!usize {
            return PySet.size(self.obj.ptr);
        }

        /// Return true if `key` is a member of the frozenset.
        pub fn contains(self: Self, key: anytype) PyError!bool {
            const key_obj = try toPyNewRef(@TypeOf(key), key);
            defer PyObject.decRef(key_obj);
            return PySet.contains(self.obj.ptr, key_obj);
        }

        /// Return a new iterator over the frozenset items.
        pub fn iter(self: Self) PyError!Iterator {
            return self.obj.iter();
        }

        /// Copy the frozenset items into an owned Zig slice; caller must free the buffer.
        pub fn toSlice(self: Self, comptime T: type, allocator: Allocator) PyError![]T {
            return iterateToSlice(T, self.obj.ptr, allocator);
        }
    };
}

/// Borrowed frozenset wrapper (`fromPy` parameter type).
pub const FrozenSet = FrozenSetBase(false);
/// Owned frozenset wrapper.
pub const OwnedFrozenSet = FrozenSetBase(true);

/// ByteArray wrapper parameterized on compile-time ownership.
pub fn ByteArrayBase(comptime owns: bool) type {
    return struct {
        obj: ObjectBase(owns),

        const Self = @This();

        /// Compile-time ownership flag: true for owned wrappers.
        pub const is_owned = owns;

        /// Borrow a bytearray without changing refcount.
        pub fn borrowed(ptr: *c.PyObject) ByteArrayBase(false) {
            if (comptime owns) @compileError("borrowed() is only available on borrowed wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Take ownership of a bytearray reference (no incref).
        pub fn owned(ptr: *c.PyObject) ByteArrayBase(true) {
            if (comptime !owns) @compileError("owned() is only available on owned wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Borrow a bytearray without changing refcount.
        pub fn fromObject(obj: anytype) PyError!ByteArrayBase(false) {
            if (comptime owns) @compileError("fromObject returns a borrowed wrapper; use fromObjectOwned");
            const view = asObject(obj);
            if (!view.isByteArray()) return raise(.TypeError, "expected bytearray");
            return .{ .obj = .{ .ptr = view.ptr } };
        }

        /// Ensure an owned bytearray, copying bytes-like objects when needed.
        pub fn fromObjectOwned(obj: anytype) PyError!ByteArrayBase(true) {
            const view = asObject(obj);
            if (view.isByteArray()) return .{ .obj = view.incref() };
            return .{ .obj = .{ .ptr = try PyByteArray.fromObject(view.ptr) } };
        }

        /// Create a new bytearray by copying slice data.
        pub fn fromSlice(data: []const u8) PyError!ByteArrayBase(true) {
            return .{ .obj = .{ .ptr = try PyByteArray.fromSlice(data) } };
        }

        /// Return a raw pointer for returning this wrapper to Python.
        pub fn toPyObject(self: Self) PyError!*c.PyObject {
            return self.obj.toPyObject();
        }

        /// Return a new owned Object referencing the same bytearray.
        pub fn toObject(self: Self) PyError!OwnedObject {
            return self.obj.incref();
        }

        /// Increment the refcount and return an owned Object.
        pub fn incref(self: Self) OwnedObject {
            return self.obj.incref();
        }

        /// Consume this wrapper and return an owned Object.
        pub fn intoObject(self: Self) OwnedObject {
            return self.obj.intoObject();
        }

        /// Return a borrowed view of the same wrapper without changing refcounts.
        pub fn borrow(self: Self) ByteArrayBase(false) {
            return .{ .obj = self.obj.borrow() };
        }

        /// Release the owned reference. Calling this on a borrowed wrapper is
        /// a compile error.
        pub fn deinit(self: Self) void {
            if (comptime !owns) @compileError("cannot deinit a borrowed bytearray wrapper");
            self.obj.deinit();
        }

        /// Get the bytearray length.
        pub fn len(self: Self) PyError!usize {
            return PyByteArray.size(self.obj.ptr);
        }

        /// Borrow the mutable byte buffer.
        ///
        /// The slice is valid until the bytearray is resized or deinit'ed.
        pub fn slice(self: Self) PyError![]u8 {
            const byte_len = try self.len();
            if (byte_len == 0) {
                const empty: []const u8 = "";
                return @constCast(empty)[0..0];
            }
            const raw = try PyByteArray.asString(self.obj.ptr);
            return raw[0..byte_len];
        }

        /// Resize the bytearray to `new_len` bytes.
        pub fn resize(self: Self, new_len: usize) PyError!void {
            try PyByteArray.resize(self.obj.ptr, new_len);
        }

        /// Remove all bytes from the bytearray.
        pub fn clear(self: Self) PyError!void {
            try self.resize(0);
        }

        /// Append bytes to the bytearray.
        ///
        /// `data` may borrow from this bytearray; the source offset is preserved
        /// across the resize.
        pub fn appendSlice(self: Self, data: []const u8) PyError!void {
            if (data.len == 0) return;
            const old_len = try self.len();
            const new_len = std.math.add(usize, old_len, data.len) catch {
                return raise(.OverflowError, "bytearray size out of range");
            };

            var source_offset: ?usize = null;
            if (old_len != 0) {
                const current = try self.slice();
                const base_addr = @intFromPtr(current.ptr);
                const data_addr = @intFromPtr(data.ptr);
                if (data_addr >= base_addr) {
                    const offset = data_addr - base_addr;
                    if (offset <= current.len and data.len <= current.len - offset) {
                        source_offset = offset;
                    }
                }
            }

            try self.resize(new_len);
            const bytes = try self.slice();
            if (source_offset) |offset| {
                @memcpy(bytes[old_len..new_len], bytes[offset .. offset + data.len]);
            } else {
                @memcpy(bytes[old_len..new_len], data);
            }
        }

        /// Return a new iterator over the bytearray's integer items.
        pub fn iter(self: Self) PyError!Iterator {
            return self.obj.iter();
        }
    };
}

/// Borrowed bytearray wrapper (`fromPy` parameter type).
pub const ByteArray = ByteArrayBase(false);
/// Owned bytearray wrapper.
pub const OwnedByteArray = ByteArrayBase(true);

/// Wrapper for a Python sequence materialized with `PySequence_Fast`.
pub const Sequence = struct {
    obj: OwnedObject,

    /// Materialize `obj` as a list or tuple via `PySequence_Fast`.
    ///
    /// Exact lists and tuples are returned as-is with an incremented
    /// reference; other iterables are converted to a new list. Owns the
    /// result.
    pub fn fast(obj: anytype, message: [:0]const u8) PyError!Sequence {
        return .{ .obj = .{ .ptr = try PySequence.fast(asObject(obj).ptr, message) } };
    }

    /// Release the owned reference.
    pub fn deinit(self: Sequence) void {
        self.obj.deinit();
    }

    /// Return the sequence length.
    pub fn len(self: Sequence) PyError!usize {
        return PySequence.size(self.obj.ptr);
    }

    /// Return an owned item at `index`.
    ///
    /// `PySequence_GetItem` returns a new reference, so the result is owned.
    pub fn get(self: Sequence, index: usize) PyError!OwnedObject {
        return .{ .ptr = try PySequence.getItem(self.obj.ptr, index) };
    }
};

/// Wrapper for a Python iterator obtained with `PyObject_GetIter`.
pub const Iterator = struct {
    obj: OwnedObject,

    /// Create an iterator over `obj` (`PyObject_GetIter`).
    ///
    /// The returned `Iterator` owns the iterator reference.
    pub fn fromObject(obj: anytype) PyError!Iterator {
        return .{ .obj = .{ .ptr = try PyIter.iter(asObject(obj).ptr) } };
    }

    /// Release the owned reference.
    pub fn deinit(self: Iterator) void {
        self.obj.deinit();
    }

    /// Return the next owned item, or null at exhaustion.
    ///
    /// Pending Python exceptions raised by the iterator are propagated.
    pub fn next(self: Iterator) PyError!?OwnedObject {
        const item = try PyIter.next(self.obj.ptr);
        if (item == null) return null;
        return .{ .ptr = item.? };
    }
};

/// Wrapper for a Python async generator object (`types.AsyncGeneratorType`),
/// parameterized on compile-time ownership.
///
/// The wrapper is interop/plumbing only: `asend`, `athrow`, `aclose`, `aiter`,
/// and `anext` call the async generator's Python methods and return the
/// resulting awaitable (a new owned reference). Alloconda does not run an
/// event loop or drive awaitables; schedule and await the returned object with
/// Python `asyncio` (or another Python event loop) from the caller.
pub fn AsyncGeneratorBase(comptime owns: bool) type {
    return struct {
        obj: ObjectBase(owns),

        const Self = @This();

        /// Compile-time ownership flag: true for owned wrappers.
        pub const is_owned = owns;

        /// Borrow an async generator without changing refcount.
        pub fn borrowed(ptr: *c.PyObject) AsyncGeneratorBase(false) {
            if (comptime owns) @compileError("borrowed() is only available on borrowed wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Take ownership of an async generator reference (no incref).
        pub fn owned(ptr: *c.PyObject) AsyncGeneratorBase(true) {
            if (comptime !owns) @compileError("owned() is only available on owned wrappers");
            return .{ .obj = .{ .ptr = ptr } };
        }

        /// Borrow an async generator without changing refcount.
        pub fn fromObject(obj: anytype) PyError!AsyncGeneratorBase(false) {
            if (comptime owns) @compileError("fromObject returns a borrowed wrapper; use fromObjectOwned");
            const view = asObject(obj);
            if (!view.isAsyncGenerator()) return raise(.TypeError, "expected async generator");
            return .{ .obj = .{ .ptr = view.ptr } };
        }

        /// Ensure an owned async generator wrapper, incref'ing an existing
        /// async generator.
        pub fn fromObjectOwned(obj: anytype) PyError!AsyncGeneratorBase(true) {
            const view = asObject(obj);
            if (!view.isAsyncGenerator()) return raise(.TypeError, "expected async generator");
            return .{ .obj = view.incref() };
        }

        /// Return a raw pointer for returning this wrapper to Python.
        pub fn toPyObject(self: Self) PyError!*c.PyObject {
            return self.obj.toPyObject();
        }

        /// Return a new owned Object referencing the same async generator.
        pub fn toObject(self: Self) PyError!OwnedObject {
            return self.obj.incref();
        }

        /// Increment the refcount and return an owned Object.
        pub fn incref(self: Self) OwnedObject {
            return self.obj.incref();
        }

        /// Consume this wrapper and return an owned Object.
        pub fn intoObject(self: Self) OwnedObject {
            return self.obj.intoObject();
        }

        /// Return a borrowed view of the same wrapper without changing refcounts.
        pub fn borrow(self: Self) AsyncGeneratorBase(false) {
            return .{ .obj = self.obj.borrow() };
        }

        /// Release the owned reference. Calling this on a borrowed wrapper is
        /// a compile error.
        pub fn deinit(self: Self) void {
            if (comptime !owns) @compileError("cannot deinit a borrowed async generator wrapper");
            self.obj.deinit();
        }

        /// Call `asend(value)` and return the owned awaitable.
        ///
        /// `value` is not consumed and converts like a normal method argument.
        /// The caller must arrange for the returned awaitable to be awaited by
        /// a Python event loop.
        pub fn asend(self: Self, value: anytype) PyError!OwnedObject {
            return self.obj.callMethod("asend", .{value});
        }

        /// Call `athrow(exception)` and return the owned awaitable.
        ///
        /// `exception` is an exception instance or type and is not consumed.
        /// Modern single-argument `athrow` works on Python 3.11–3.15; use
        /// `athrowWithTraceback` for the legacy three-argument form when
        /// needed.
        pub fn athrow(self: Self, exc: anytype) PyError!OwnedObject {
            return self.obj.callMethod("athrow", .{exc});
        }

        /// Call the legacy three-argument `athrow(typ, value, traceback)` form
        /// and return the owned awaitable.
        pub fn athrowWithTraceback(
            self: Self,
            exception_type: anytype,
            value: anytype,
            traceback: anytype,
        ) PyError!OwnedObject {
            return self.obj.callMethod("athrow", .{ exception_type, value, traceback });
        }

        /// Call `aclose()` and return the owned awaitable that closes the async
        /// generator when awaited.
        pub fn aclose(self: Self) PyError!OwnedObject {
            return self.obj.callMethod("aclose", .{});
        }

        /// Call `__aiter__()` and return the owned async iterator.
        pub fn aiter(self: Self) PyError!OwnedObject {
            return self.obj.callMethod("__aiter__", .{});
        }

        /// Call `__anext__()` and return the owned awaitable for the next
        /// yielded value.
        pub fn anext(self: Self) PyError!OwnedObject {
            return self.obj.callMethod("__anext__", .{});
        }
    };
}

/// Borrowed async generator wrapper (`fromPy` parameter type).
pub const AsyncGenerator = AsyncGeneratorBase(false);
/// Owned async generator wrapper.
pub const OwnedAsyncGenerator = AsyncGeneratorBase(true);
/// RAII guard for the Python GIL.
pub const Gil = struct {
    state: c.PyGILState_STATE,

    /// Guard that keeps the GIL released until the section ends.
    ///
    /// While this guard is active the current thread must not touch Python
    /// objects, call CPython APIs, or read borrowed Python slices. Reacquire
    /// the GIL with `restore()` or `deinit()` before doing any of those.
    pub const Release = struct {
        thread_state: ?*c.PyThreadState,

        /// Reacquire the GIL and consume the saved thread state.
        ///
        /// Calling `deinit()` afterwards does not restore the GIL again, so
        /// explicit `restore()` is safe alongside a deferred `deinit()`.
        pub fn restore(self: *Release) void {
            const thread_state = self.thread_state orelse return;
            self.thread_state = null;
            c.PyEval_RestoreThread(thread_state);
        }

        /// Reacquire the GIL if it is still released and invalidate the guard.
        pub fn deinit(self: *Release) void {
            defer self.* = undefined;
            self.restore();
        }
    };

    /// Acquire the GIL and return a guard.
    pub fn acquire() Gil {
        return .{ .state = c.PyGILState_Ensure() };
    }

    /// Release the GIL for this guard.
    pub fn deinit(self: *Gil) void {
        c.PyGILState_Release(self.state);
        self.* = undefined;
    }

    /// Release the GIL and return a guard that restores it.
    ///
    /// Use this around blocking or CPU-heavy native work. The released section
    /// must not touch Python objects; call `restore()` (or let `deinit()` run)
    /// before returning to Python or calling `py.checkSignals()`.
    pub fn release() Release {
        const thread_state = c.PyEval_SaveThread() orelse {
            @panic("PyEval_SaveThread returned null; the GIL must be held before releasing");
        };
        return .{ .thread_state = thread_state };
    }
};

/// Definition of a custom Python exception type.
///
/// Create with `py.exception` and register it on a module with
/// `Module.withExceptions`. Calling methods before registration sets a
/// RuntimeError instead of touching an uninitialized type pointer.
pub const ExceptionDef = struct {
    name: [:0]const u8,
    doc: [:0]const u8,
    base: errors.Exception,
    definition_key: u64,

    /// Create the exception type, add it to a module under `attr_name`, and
    /// register it in the current interpreter's type registry.
    pub fn addToModule(
        self: ExceptionDef,
        module_obj: *c.PyObject,
        full_name: [:0]const u8,
        attr_name: [:0]const u8,
    ) PyError!void {
        const doc_ptr: [*c]const u8 = if (self.doc.len == 0) null else @ptrCast(self.doc.ptr);
        const raw_type = c.PyErr_NewExceptionWithDoc(
            @ptrCast(full_name.ptr),
            doc_ptr,
            errors.exceptionPtr(self.base),
            null,
        );
        if (raw_type == null) return error.PythonError;
        const type_ptr: *c.PyObject = @ptrCast(raw_type);
        errdefer PyObject.decRef(type_ptr);

        // The module and the per-interpreter registry each keep their own
        // reference so methods stay valid for the interpreter's lifetime while
        // the module object can still be collected/re-imported independently.
        try ffi.PyModule.addObjectRef(module_obj, attr_name, type_ptr);
        try registerType(self.definition_key, type_ptr);
        PyObject.decRef(type_ptr);
    }

    /// Create a new instance of this exception with the given args tuple.
    pub fn new(self: ExceptionDef, args: anytype) PyError!OwnedObject {
        const type_ptr = self.registeredPtr() orelse return self.raiseUnregistered();
        defer PyObject.decRef(type_ptr);
        return Object.borrowed(type_ptr).call(args);
    }

    /// Raise this exception with a message.
    ///
    /// Accepts any UTF-8 slice, including dynamic slices without a trailing NUL.
    pub fn raise(self: ExceptionDef, msg: []const u8) PyError {
        const type_ptr = self.registeredPtr() orelse return self.raiseUnregistered();
        defer PyObject.decRef(type_ptr);
        errors.setErrorOnExceptionType(type_ptr, msg);
        return error.PythonError;
    }

    /// Raise this exception with a runtime-formatted message.
    pub fn raiseFmt(
        self: ExceptionDef,
        comptime format: []const u8,
        args: anytype,
    ) PyError {
        const type_ptr = self.registeredPtr() orelse return self.raiseUnregistered();
        defer PyObject.decRef(type_ptr);
        errors.setErrorFmtOnExceptionType(type_ptr, format, args);
        return error.PythonError;
    }

    /// Raise an existing exception instance (or value) with this exception type.
    pub fn raiseObject(self: ExceptionDef, obj: anytype) PyError {
        const type_ptr = self.registeredPtr() orelse return self.raiseUnregistered();
        defer PyObject.decRef(type_ptr);
        c.PyErr_SetObject(type_ptr, asObject(obj).ptr);
        return error.PythonError;
    }

    /// Return an owned reference to the registered exception type object.
    pub fn typeObject(self: ExceptionDef) PyError!OwnedObject {
        const type_ptr = self.registeredPtr() orelse return self.raiseUnregistered();
        return .{ .ptr = type_ptr };
    }

    fn registeredPtr(self: ExceptionDef) ?*c.PyObject {
        return registeredType(self.definition_key);
    }

    fn raiseUnregistered(self: ExceptionDef) PyError {
        var buf: [160]u8 = undefined;
        const msg = mem.printSentinel(
            &buf,
            "exception {s} is not registered; add it with Module.withExceptions",
            .{self.name[0..self.name.len]},
            0,
        ) catch "exception type is not registered";
        errors.setError(.RuntimeError, msg);
        return error.PythonError;
    }
};

/// Define a custom Python exception type for `Module.withExceptions`.
///
/// The `name` may be plain (`"MyError"`) or already prefixed with the module
/// name. Registration creates the type with the fully qualified name
/// `<module>.<Name>` and records it in the current interpreter's type registry.
pub fn exception(
    comptime name: [:0]const u8,
    comptime doc: [:0]const u8,
    comptime base: errors.Exception,
) ExceptionDef {
    return .{
        .name = name,
        .doc = doc,
        .base = base,
        .definition_key = ExceptionStorage(name, doc, base).definition_key,
    };
}

/// Stable per-definition key derived from a comptime definition type.
///
/// Distinct comptime definitions get distinct Zig types, so hashing the fully
/// qualified type name identifies each definition without storing a
/// process-wide Python pointer. Keys are namespaced by the per-library
/// interpreter-state prefix when stored in an interpreter dictionary.
pub fn definitionKey(comptime T: type) u64 {
    return std.hash.Wyhash.hash(0, @typeName(T));
}

/// Per-definition identity. The comptime parameters give each distinct
/// exception definition its own type and key; runtime type objects live in
/// per-interpreter storage instead of static variables.
fn ExceptionStorage(
    comptime name: [:0]const u8,
    comptime doc: [:0]const u8,
    comptime base: errors.Exception,
) type {
    return struct {
        const Self = @This();
        const definition_key: u64 = blk: {
            var hash: std.hash.Wyhash = .init(0);
            hash.update(@typeName(Self));
            hash.update(name);
            hash.update("\x00");
            hash.update(doc);
            hash.update("\x00");
            hash.update(@tagName(base));
            break :blk hash.final();
        };
    };
}

/// Return true if the object is Python None.
inline fn checkNone(obj: *c.PyObject) bool {
    return c.Py_IsNone(obj) != 0;
}

/// Return true if the object is a Unicode string.
inline fn checkUnicode(obj: *c.PyObject) bool {
    return c.PyUnicode_Check(obj) != 0;
}

/// Return true if the object is a bytes object.
inline fn checkBytes(obj: *c.PyObject) bool {
    return c.PyBytes_Check(obj) != 0;
}

/// Return true if the object is a bool.
inline fn checkBool(obj: *c.PyObject) bool {
    // Avoid using PyBool_Check macro which relies on _PyObject_CAST_CONST
    // that Zig can't translate on Python 3.10. Instead, compare type directly.
    const obj_type = c.Py_TYPE(obj);
    return obj_type == &c.PyBool_Type;
}

/// Return true if the object is an int.
inline fn checkLong(obj: *c.PyObject) bool {
    return c.PyLong_Check(obj) != 0;
}

/// Return true if the object is a Buffer.
inline fn checkBuffer(obj: *c.PyObject) bool {
    return c.PyObject_CheckBuffer(obj) != 0;
}

/// Return true if the object is a float.
inline fn checkFloat(obj: *c.PyObject) bool {
    return c.PyFloat_Check(obj) != 0;
}

/// Return true if the object is a list.
inline fn checkList(obj: *c.PyObject) bool {
    return c.PyList_Check(obj) != 0;
}

/// Return true if the object is a tuple.
inline fn checkTuple(obj: *c.PyObject) bool {
    return c.PyTuple_Check(obj) != 0;
}

/// Return true if the object is a dict.
inline fn checkDict(obj: *c.PyObject) bool {
    return c.PyDict_Check(obj) != 0;
}

/// Return true if the object is a set (including subclasses, excluding frozenset).
inline fn checkSet(obj: *c.PyObject) bool {
    const obj_type = c.Py_TYPE(obj);
    return obj_type == &c.PySet_Type or c.PyType_IsSubtype(obj_type, &c.PySet_Type) != 0;
}

/// Return true if the object is a frozenset (including subclasses).
inline fn checkFrozenSet(obj: *c.PyObject) bool {
    const obj_type = c.Py_TYPE(obj);
    return obj_type == &c.PyFrozenSet_Type or c.PyType_IsSubtype(obj_type, &c.PyFrozenSet_Type) != 0;
}

/// Return true if the object is a bytearray (including subclasses).
inline fn checkByteArray(obj: *c.PyObject) bool {
    const obj_type = c.Py_TYPE(obj);
    return obj_type == &c.PyByteArray_Type or c.PyType_IsSubtype(obj_type, &c.PyByteArray_Type) != 0;
}

/// Return true if the object is a Python async generator
/// (`types.AsyncGeneratorType`). Uses the cached Python type both for regular
/// and ABI3 builds so the limited API does not need `PyAsyncGen_Type`.
fn checkAsyncGenerator(obj: *c.PyObject) bool {
    const type_obj = asyncGeneratorType() orelse return false;
    const async_gen_type: *c.PyTypeObject = @ptrCast(@alignCast(type_obj));
    return PyType.isSubtype(obj, async_gen_type);
}

/// Import a module by name (new reference, returned as an owned wrapper).
pub fn importModule(name: [:0]const u8) PyError!OwnedObject {
    return .{ .ptr = try PyImport.importModule(name) };
}

// ============================================================================
// Per-interpreter state
// ============================================================================
//
// Python object references must never live in process-wide static variables:
// subinterpreters have independent module/class/exception objects and cached
// modules. Alloconda stores per-interpreter type objects and cached module
// references in the dictionary exposed by `PyInterpreterState_GetDict`.
//
// `PyInterpreterState_GetDict` returns a borrowed reference owned by the
// interpreter. Values inserted with `PyDict_SetItemString` are owned by that
// dictionary and released by CPython when the interpreter state is cleared, so
// every interpreter gets isolated caches with automatic teardown cleanup.
// Keys are namespaced with the runtime address of a non-exported function so
// separately compiled alloconda extensions sharing an interpreter never
// collide, while the same extension in different interpreters uses separate
// dictionaries.

fn interpreterStateKeyAnchor() callconv(.c) void {}

fn interpreterStateKey(buf: []u8, comptime suffix: []const u8) [:0]const u8 {
    return mem.printSentinel(
        buf,
        "__alloconda__.{x}.{s}",
        .{ @intFromPtr(&interpreterStateKeyAnchor), suffix },
        0,
    ) catch unreachable;
}

fn typeStateKey(buf: []u8, definition_key: u64) [:0]const u8 {
    return mem.printSentinel(
        buf,
        "__alloconda__.{x}.type.{x}",
        .{ @intFromPtr(&interpreterStateKeyAnchor), definition_key },
        0,
    ) catch unreachable;
}

fn interpreterDict() ?*c.PyObject {
    const interp = ffi.PyInterpreterState.get() orelse return null;
    return ffi.PyInterpreterState.getDict(interp);
}

fn interpreterDictOrPanic() *c.PyObject {
    return interpreterDict() orelse
        @panic("alloconda: current interpreter does not expose a per-interpreter dictionary");
}

/// Look up a Python type object registered for `definition_key` in the current
/// interpreter. Returns a new (owned) reference, or null when the definition
/// has not been registered in this interpreter (or no dictionary is
/// available). The caller must release the returned reference with decRef().
pub fn registeredType(definition_key: u64) ?*c.PyObject {
    const dict = interpreterDict() orelse return null;
    var buf: [96]u8 = undefined;
    const key = typeStateKey(&buf, definition_key);
    const raw = PyDict.getItemString(dict, key) orelse return null;
    PyObject.incRef(raw);
    return raw;
}

/// Register `type_obj` for `definition_key` in the current interpreter.
///
/// The interpreter dictionary takes a new reference to `type_obj` and releases
/// any previously registered type for the same definition. The caller keeps
/// its own reference until it drops or transfers it.
pub fn registerType(definition_key: u64, type_obj: *c.PyObject) PyError!void {
    const dict = interpreterDict() orelse
        return raise(.RuntimeError, "current interpreter does not expose a per-interpreter dictionary");
    var buf: [96]u8 = undefined;
    const key = typeStateKey(&buf, definition_key);
    try PyDict.setItemString(dict, key, type_obj);
}

/// Return a borrowed reference to a cached Python module for the current
/// interpreter, importing and caching it on first use.
fn cachedImport(comptime key_suffix: []const u8, comptime module_name: [:0]const u8) Object {
    const dict = interpreterDictOrPanic();
    var buf: [96]u8 = undefined;
    const key = interpreterStateKey(&buf, key_suffix);
    if (PyDict.getItemString(dict, key)) |cached| return .borrowed(cached);
    const mod = importModule(module_name) catch unreachable;
    defer mod.deinit();
    PyDict.setItemString(dict, key, mod.ptr) catch unreachable;
    return .borrowed(mod.ptr);
}

/// Get cached builtins module for the current interpreter (borrowed reference).
pub fn builtins() Object {
    return cachedImport("builtins", "builtins");
}

/// Get cached typing module for the current interpreter (borrowed reference).
pub fn typing() Object {
    return cachedImport("typing", "typing");
}

/// Get cached dataclasses module for the current interpreter (borrowed reference).
pub fn dataclasses() Object {
    return cachedImport("dataclasses", "dataclasses");
}

/// Get cached type(None) for the current interpreter (borrowed reference).
pub fn noneType() Object {
    const dict = interpreterDictOrPanic();
    var buf: [96]u8 = undefined;
    const key = interpreterStateKey(&buf, "none_type");
    if (PyDict.getItemString(dict, key)) |cached| return .borrowed(cached);
    const builtins_mod = builtins();
    const type_func = builtins_mod.getAttr("type") catch unreachable;
    defer type_func.deinit();
    const result = type_func.call(.{none()}) catch unreachable;
    defer result.deinit();
    PyDict.setItemString(dict, key, result.ptr) catch unreachable;
    return .borrowed(result.ptr);
}

/// Get cached `types.AsyncGeneratorType` for the current interpreter as a
/// borrowed reference, or null when the interpreter's `types` module does not
/// expose it. Uses cached per-interpreter storage so regular and ABI3 builds
/// avoid a dependency on `PyAsyncGen_Type`, and interpreter teardown releases
/// both the cached module and type references.
fn asyncGeneratorType() ?*c.PyObject {
    const dict = interpreterDictOrPanic();
    var buf: [96]u8 = undefined;
    const key = interpreterStateKey(&buf, "async_generator_type");
    if (PyDict.getItemString(dict, key)) |cached| return cached;
    const types_mod = cachedImport("types", "types");
    const attr = types_mod.getAttr("AsyncGeneratorType") catch {
        PyErr.clear();
        return null;
    };
    defer attr.deinit();
    PyDict.setItemString(dict, key, attr.ptr) catch unreachable;
    return attr.ptr;
}

/// Check if type_obj is Optional[T] and return the inner type T (owned).
/// Returns null if not an Optional type.
pub fn unwrapOptional(type_obj: anytype) PyError!?OwnedObject {
    const type_view = asObject(type_obj);
    const origin = type_view.getAttrOrNull("__origin__") catch return null;
    if (origin == null) return null;
    defer origin.?.deinit();

    const typing_mod = typing();
    const union_type = try typing_mod.getAttr("Union");
    defer union_type.deinit();

    if (origin.?.ptr != union_type.ptr) return null;

    const args = type_view.getAttrOrNull("__args__") catch return null;
    if (args == null) return null;
    defer args.?.deinit();

    const tuple: Tuple = try .fromObject(args.?.borrow());
    if (try tuple.len() != 2) return null;

    const none_t = noneType();
    const arg0 = try tuple.get(0);
    const arg1 = try tuple.get(1);

    if (arg1.ptr == none_t.ptr) return arg0.incref();
    if (arg0.ptr == none_t.ptr) return arg1.incref();
    return null;
}

/// How byte slices (`[]u8`, `[]const u8`, and their sentinel variants) convert
/// to and from Python. `str` is the default; `bytes` is opted into per binding
/// with `MethodOptions.bytes = true` or through the `*Bytes` helpers.
pub const ByteMode = enum { str, bytes };

pub fn conversionMode(comptime bytes: bool) ByteMode {
    return if (bytes) .bytes else .str;
}

fn isByteSliceType(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .pointer) return false;
    return info.pointer.size == .slice and info.pointer.child == u8;
}

fn isSentinelSliceType(comptime T: type) bool {
    const info = @typeInfo(T);
    if (info != .pointer) return false;
    return info.pointer.sentinel_ptr != null;
}

/// Convert a Python object to a Zig value.
///
/// Supports wrapper types, scalars, optionals, Zig enums (from Python `str`
/// tag names), Zig tuple structs (from Python tuples), fixed arrays (from
/// Python sequences), and named structs (from Python dicts). Slices require an
/// allocator; use `fromPyAlloc` for those.
/// Byte slices map to Python `str` by default; use `fromPyBytes` or the mode
/// helpers for the opt-in `bytes` mapping.
pub fn fromPy(comptime T: type, obj: ?*c.PyObject) PyError!T {
    return fromPyMode(T, obj, .str);
}

/// Convert a Python object to a Zig value using the opt-in `bytes` mapping for
/// byte slices (`[]const u8`, `[:0]const u8`).
pub fn fromPyBytes(comptime T: type, obj: ?*c.PyObject) PyError!T {
    return fromPyMode(T, obj, .bytes);
}

/// Convert a Python object to a Zig value with an explicit byte-slice mode.
pub fn fromPyMode(comptime T: type, obj: ?*c.PyObject, comptime mode: ByteMode) PyError!T {
    if (comptime isMaybeType(T)) {
        const ptr = obj orelse return @as(T, .unset);
        if (checkNone(ptr)) return @as(T, .none);
        const Payload = MaybePayload(T);
        return @as(T, .{ .value = try fromPyMode(Payload, ptr, mode) });
    }

    // Non-optional types require a valid object.
    const ptr = obj orelse {
        if (comptime isOptionalType(T)) return @as(T, null);
        return raise(.TypeError, "missing argument");
    };

    // None maps to null for optional types.
    if (comptime isOptionalType(T)) {
        if (checkNone(ptr)) return @as(T, null);
        const Child = @typeInfo(T).optional.child;
        const value = try fromPyMode(Child, ptr, mode);
        return @as(T, value);
    }

    return switch (T) {
        // Wrapper types: borrowed wrappers are zero-cost views; owned wrappers
        // take a new reference that the receiver must release.
        OwnedObject => Object.borrowed(ptr).incref(),
        Object => Object.borrowed(ptr),
        OwnedAsyncGenerator => try AsyncGenerator.fromObjectOwned(ptr),
        AsyncGenerator => try AsyncGenerator.fromObject(ptr),
        OwnedBytes => try Bytes.fromObjectOwned(ptr),
        Bytes => try Bytes.fromObject(ptr),
        OwnedByteArray => try ByteArray.fromObjectOwned(ptr),
        ByteArray => try ByteArray.fromObject(ptr),
        OwnedList => try List.fromObjectOwned(ptr),
        List => try List.fromObject(ptr),
        OwnedTuple => try Tuple.fromObjectOwned(ptr),
        Tuple => try Tuple.fromObject(ptr),
        OwnedDict => try Dict.fromObjectOwned(ptr),
        Dict => try Dict.fromObject(ptr),
        OwnedSet => try Set.fromObjectOwned(ptr),
        Set => try Set.fromObject(ptr),
        OwnedFrozenSet => try FrozenSet.fromObjectOwned(ptr),
        FrozenSet => try FrozenSet.fromObject(ptr),
        BytesView => try BytesView.fromObject(ptr),
        StrOrBytes => try StrOrBytes.fromObject(ptr),
        IoBufferedReader => try IoBufferedReader.fromObject(ptr),
        IoUnbufferedReader => try IoUnbufferedReader.fromObject(ptr),
        IoBufferedWriter => try IoBufferedWriter.fromObject(ptr),
        IoUnbufferedWriter => try IoUnbufferedWriter.fromObject(ptr),
        Long => try Long.fromObject(ptr),
        // BigInt/Int disabled for now; revisit once allocator boundary is explicit.
        Buffer => try Buffer.fromObject(ptr),
        // String slices; sentinel variants use Python's trailing NUL.
        []const u8 => blk: {
            if (comptime mode == .bytes) {
                if (!checkBytes(ptr)) return raise(.TypeError, "expected bytes");
                break :blk try PyBytes.slice(ptr);
            }
            break :blk try Object.borrowed(ptr).unicodeSlice();
        },
        [:0]const u8 => blk: {
            if (comptime mode == .bytes) {
                if (!checkBytes(ptr)) return raise(.TypeError, "expected bytes");
                const slice = try PyBytes.slice(ptr);
                break :blk slice[0..slice.len :0];
            }
            const slice = try Object.borrowed(ptr).unicodeSlice();
            break :blk slice[0..slice.len :0];
        },
        // Boolean
        bool => try Object.borrowed(ptr).isTrue(),
        // Numeric and container types fall through to typeInfo-based handling.
        else => switch (@typeInfo(T)) {
            .int => |info| switch (info.signedness) {
                .signed => {
                    const value = try PyLong.asLongLong(ptr);
                    return math.castOverflow(T, value);
                },
                .unsigned => {
                    const value = try PyLong.asUnsignedLongLong(ptr);
                    return math.castOverflow(T, value);
                },
            },
            .float => {
                return @floatCast(try PyFloat.asDouble(ptr));
            },
            .@"enum" => {
                if (!checkUnicode(ptr)) return raise(.TypeError, "expected str for enum value");
                const text = try PyUnicode.slice(ptr);
                return std.meta.stringToEnum(T, text) orelse
                    raiseFmt(.TypeError, "invalid value '{s}' for enum {s}", .{ text, @typeName(T) });
            },
            .array => |arr| {
                return try arrayFromPyMode(arr.child, arr.len, ptr, mode);
            },
            .@"struct" => |st| {
                if (st.is_tuple) return try tupleFromPyMode(T, ptr, mode);
                return try structFromPyMode(T, ptr, mode);
            },
            .pointer => |ptr_info| {
                if (ptr_info.size == .slice) {
                    @compileError(fmt.comptimePrint(
                        "cannot convert {s} from Python without an allocator; " ++
                            "use py.fromPyAlloc({s}, obj, allocator)",
                        .{ @typeName(T), @typeName(T) },
                    ));
                }
                @compileError(fmt.comptimePrint(
                    "unsupported parameter type: {s}",
                    .{@typeName(T)},
                ));
            },
            else => @compileError(fmt.comptimePrint(
                "unsupported parameter type: {s}",
                .{@typeName(T)},
            )),
        },
    };
}

/// Convert a Python object into a Zig value, allocating slices when needed.
///
/// This is the allocator-aware companion to `fromPy`. Slices are allocated
/// recursively, including slices of slices and slices nested in fixed arrays,
/// tuple structs, named structs, and optionals. The caller owns the result and
/// must release it with `freePyAlloc(T, value, allocator)`.
///
/// Byte slices (`[]u8`, `[]const u8`, and sentinel forms) copy from a Python
/// `str` or bytes-like object (bytes, bytearray, memoryview) by default, and
/// copy from a Python `bytes` object with `fromPyAllocBytes`.
pub fn fromPyAlloc(comptime T: type, obj: ?*c.PyObject, allocator: Allocator) PyError!T {
    return fromPyAllocMode(T, obj, allocator, .str);
}

/// Convert a Python object into a Zig value using the opt-in `bytes` mapping
/// for byte slices. See `fromPyAlloc` for allocation and freeing rules.
pub fn fromPyAllocBytes(comptime T: type, obj: ?*c.PyObject, allocator: Allocator) PyError!T {
    return fromPyAllocMode(T, obj, allocator, .bytes);
}

/// Convert a Python object into a Zig value with an explicit byte-slice mode.
pub fn fromPyAllocMode(
    comptime T: type,
    obj: ?*c.PyObject,
    allocator: Allocator,
    comptime mode: ByteMode,
) PyError!T {
    if (comptime isMaybeType(T)) {
        const ptr = obj orelse return @as(T, .unset);
        if (checkNone(ptr)) return @as(T, .none);
        const Payload = MaybePayload(T);
        return @as(T, .{ .value = try fromPyAllocMode(Payload, ptr, allocator, mode) });
    }

    const ptr = obj orelse {
        if (comptime isOptionalType(T)) return @as(T, null);
        return raise(.TypeError, "missing argument");
    };

    if (comptime isOptionalType(T)) {
        if (checkNone(ptr)) return @as(T, null);
        const Child = @typeInfo(T).optional.child;
        const value = try fromPyAllocMode(Child, ptr, allocator, mode);
        return @as(T, value);
    }

    if (comptime isByteSliceType(T)) {
        const value = try copyBytesFromPyMode(T, ptr, allocator, mode);
        return value;
    }

    return switch (@typeInfo(T)) {
        .pointer => |ptr_info| blk: {
            if (comptime ptr_info.size != .slice) {
                @compileError(fmt.comptimePrint(
                    "unsupported parameter type: {s}",
                    .{@typeName(T)},
                ));
            }
            if (comptime ptr_info.sentinel_ptr != null) {
                @compileError(fmt.comptimePrint(
                    "unsupported sentinel slice type: {s}",
                    .{@typeName(T)},
                ));
            }
            break :blk try sliceFromPyAllocMode(T, ptr_info.child, ptr, allocator, mode);
        },
        .array => |arr| try arrayFromPyAllocMode(arr.child, arr.len, ptr, allocator, mode),
        .@"struct" => |st| {
            if (st.is_tuple) return try tupleFromPyAllocMode(T, ptr, allocator, mode);
            return try structFromPyAllocMode(T, ptr, allocator, mode);
        },
        else => try fromPyMode(T, ptr, mode),
    };
}

/// Recursively free slices allocated by `fromPyAlloc`/`fromPyAllocBytes` and
/// release owned wrappers or adapters produced during conversion.
///
/// Pass the same `T` and allocator used for conversion. Null optionals and
/// scalar fields are no-ops. Byte slices are freed without visiting elements.
pub fn freePyAlloc(comptime T: type, value: T, allocator: Allocator) void {
    cleanupAlloc(T, value, allocator);
}

fn cleanupAlloc(comptime T: type, value: T, allocator: Allocator) void {
    if (comptime isMaybeType(T)) {
        switch (value) {
            .value => |inner| cleanupAlloc(MaybePayload(T), inner, allocator),
            else => {},
        }
        return;
    }
    if (comptime isOptionalType(T)) {
        if (value) |inner| cleanupAlloc(@typeInfo(T).optional.child, inner, allocator);
        return;
    }
    if (comptime isByteSliceType(T)) {
        allocator.free(value);
        return;
    }
    switch (@typeInfo(T)) {
        .pointer => |ptr_info| {
            if (comptime ptr_info.size == .slice) {
                for (value) |item| cleanupAlloc(ptr_info.child, item, allocator);
                allocator.free(value);
                return;
            }
            deinitConverted(T, value);
        },
        .array => |arr| {
            for (value) |item| cleanupAlloc(arr.child, item, allocator);
        },
        .@"struct" => |st| {
            if (comptime @hasDecl(T, "is_owned")) {
                deinitConverted(T, value);
                return;
            }
            if (st.is_tuple) {
                inline for (st.field_names, st.field_types, st.field_attrs) |name, FT, attrs| {
                    if (comptime !attrs.@"comptime") cleanupAlloc(FT, @field(value, name), allocator);
                }
            } else if (@hasDecl(T, "deinit") or @hasDecl(T, "release")) {
                deinitConverted(T, value);
            } else {
                inline for (st.field_names, st.field_types, st.field_attrs) |name, FT, attrs| {
                    if (comptime !attrs.@"comptime") cleanupAlloc(FT, @field(value, name), allocator);
                }
            }
        },
        else => deinitConverted(T, value),
    }
}

/// Convert a Zig value to a Python object for returning it to Python.
///
/// Owned wrapper types transfer their reference; borrowed wrappers are incref'd.
/// Raw `*c.PyObject` values pass through as owned references. Helpers that keep
/// a reference should use `toPyNewRef` so the caller's wrapper is not consumed.
///
/// Zig tuple structs become Python tuples, fixed arrays and non-byte slices
/// become Python lists, named structs become Python dicts, and Zig enums
/// become Python strings using their tag names. Byte slices
/// (`[]const u8`, `[]u8`, and sentinel variants) keep their default `str`
/// mapping; use `toPyBytes` or the mode helpers for the opt-in `bytes` mapping.
pub fn toPy(comptime T: type, value: T) PyError!*c.PyObject {
    return toPyMode(T, value, .str);
}

/// Convert a Zig value to Python using the opt-in `bytes` mapping for byte
/// slices and nested byte-slice fields.
pub fn toPyBytes(comptime T: type, value: T) PyError!*c.PyObject {
    return toPyMode(T, value, .bytes);
}

/// Convert a Zig value to Python with an explicit byte-slice mode.
pub fn toPyMode(comptime T: type, value: T, comptime mode: ByteMode) PyError!*c.PyObject {
    // Maybe: unset/none -> None, otherwise unwrap the payload.
    if (comptime isMaybeType(T)) {
        return switch (value) {
            .value => |payload| toPyMode(MaybePayload(T), payload, mode),
            .unset, .none => blk: {
                PyObject.incRef(ffi.pyNone());
                break :blk ffi.pyNone();
            },
        };
    }

    // Handle optional: null -> None, otherwise unwrap.
    if (comptime isOptionalType(T)) {
        if (value) |v| {
            const Child = @typeInfo(T).optional.child;
            return toPyMode(Child, v, mode);
        }
        PyObject.incRef(ffi.pyNone());
        return ffi.pyNone();
    }

    return switch (T) {
        // Raw PyObject pointers pass through.
        *c.PyObject => value,
        // Wrapper types: owned wrappers transfer their reference, borrowed
        // wrappers are incref'd.
        OwnedObject,
        BorrowedObject,
        OwnedAsyncGenerator,
        AsyncGenerator,
        OwnedBytes,
        Bytes,
        OwnedByteArray,
        ByteArray,
        OwnedList,
        List,
        OwnedDict,
        Dict,
        OwnedTuple,
        Tuple,
        OwnedSet,
        Set,
        OwnedFrozenSet,
        FrozenSet,
        Long,
        => value.toPyObject(),
        // Byte slices default to str; opt-in mode maps them to bytes.
        []const u8, [:0]const u8, []u8, [:0]u8 => switch (mode) {
            .str => PyUnicode.fromSlice(value),
            .bytes => PyBytes.fromSlice(value),
        },
        // Boolean.
        bool => PyBool.fromBool(value),
        // Numeric, pointer, array, tuple, and struct types.
        else => switch (@typeInfo(T)) {
            .comptime_int => {
                if (comptime value < 0) return PyLong.fromLongLong(@intCast(value));
                return PyLong.fromUnsignedLongLong(@intCast(value));
            },
            .comptime_float => return PyFloat.fromDouble(@floatCast(value)),
            .int => |info| switch (info.signedness) {
                .signed => PyLong.fromLongLong(@intCast(value)),
                .unsigned => PyLong.fromUnsignedLongLong(@intCast(value)),
            },
            .float => PyFloat.fromDouble(@floatCast(value)),
            .@"enum" => PyUnicode.fromSlice(@tagName(value)),
            .pointer => |ptr| {
                if (ptr.size == .one) {
                    const child = @typeInfo(ptr.child);
                    if (child == .array and child.array.child == u8) {
                        return switch (mode) {
                            .str => PyUnicode.fromSlice(value),
                            .bytes => PyBytes.fromSlice(value),
                        };
                    }
                    @compileError(fmt.comptimePrint(
                        "unsupported pointer type: {s}",
                        .{@typeName(T)},
                    ));
                } else if (ptr.size == .slice) {
                    if (ptr.child == u8) {
                        return switch (mode) {
                            .str => PyUnicode.fromSlice(value),
                            .bytes => PyBytes.fromSlice(value),
                        };
                    }
                    const list: OwnedList = try listFromSliceMode(ptr.child, value, mode);
                    return list.toPyObject();
                } else {
                    @compileError(fmt.comptimePrint(
                        "unsupported pointer type: {s}",
                        .{@typeName(T)},
                    ));
                }
            },
            .array => |arr| {
                const list: OwnedList = try listFromSliceMode(arr.child, value[0..], mode);
                return list.toPyObject();
            },
            .@"struct" => |st| {
                if (st.is_tuple) {
                    const tuple: OwnedTuple = try tupleFromStructMode(T, value, mode);
                    return tuple.toPyObject();
                }
                return try structToPyMode(T, value, mode);
            },
            else => @compileError(fmt.comptimePrint(
                "unsupported return type: {s}",
                .{@typeName(T)},
            )),
        },
    };
}

/// Return true for `Object`/`OwnedObject` wrappers.
pub fn isObjectBaseType(comptime T: type) bool {
    return T == OwnedObject or T == BorrowedObject;
}

/// Return true for borrowed or owned container wrappers.
pub fn isContainerWrapperType(comptime T: type) bool {
    return T == Bytes or T == OwnedBytes or
        T == ByteArray or T == OwnedByteArray or
        T == AsyncGenerator or T == OwnedAsyncGenerator or
        T == List or T == OwnedList or
        T == Dict or T == OwnedDict or
        T == Tuple or T == OwnedTuple or
        T == Set or T == OwnedSet or
        T == FrozenSet or T == OwnedFrozenSet;
}

/// Return true for any object or container wrapper type.
pub fn isWrapperType(comptime T: type) bool {
    return isObjectBaseType(T) or isContainerWrapperType(T);
}

/// Return the raw `*c.PyObject` held by a wrapper value.
pub fn wrapperPtr(value: anytype) *c.PyObject {
    const T = @TypeOf(value);
    if (comptime isObjectBaseType(T)) return value.ptr;
    if (comptime isContainerWrapperType(T)) return value.obj.ptr;
    @compileError(fmt.comptimePrint("expected a Python wrapper type, got {s}", .{@typeName(T)}));
}

/// Convert a Zig value to a PyObject, always creating a NEW reference.
///
/// Never consumes the caller's wrapper: owned wrapper arguments are incref'd.
/// This is intended for helpers that hand a temporary reference to CPython
/// APIs that steal it (such as `PyList_SetItem`).
pub fn toPyNewRef(comptime T: type, value: T) PyError!*c.PyObject {
    return toPyNewRefMode(T, value, .str);
}

/// Convert a value for a consuming container slot transfer.
///
/// Wrapper values are consumed through `intoObject()`: an owned wrapper
/// transfers its reference without an incref, while a borrowed wrapper is
/// incref'd once. Non-wrapper values convert with a fresh reference like
/// `toPyNewRef`.
fn ownedSetValuePtr(value: anytype) PyError!*c.PyObject {
    const T = @TypeOf(value);
    if (comptime isOptionalType(T)) {
        if (value) |inner| return ownedSetValuePtr(inner);
        PyObject.incRef(ffi.pyNone());
        return ffi.pyNone();
    }
    if (comptime isWrapperType(T)) {
        const owned = value.intoObject();
        return owned.ptr;
    }
    if (comptime T == InternedName) {
        const owned = value.intoObject();
        return owned.ptr;
    }
    return toPyNewRef(T, value);
}

fn toPyNewRefMode(comptime T: type, value: T, comptime mode: ByteMode) PyError!*c.PyObject {
    if (comptime isMaybeType(T)) {
        return switch (value) {
            .value => |payload| toPyNewRefMode(MaybePayload(T), payload, mode),
            .unset, .none => blk: {
                PyObject.incRef(ffi.pyNone());
                break :blk ffi.pyNone();
            },
        };
    }

    // Handle optional: null -> None, otherwise unwrap recursively so optional
    // owned wrappers also get a fresh reference.
    if (comptime isOptionalType(T)) {
        if (value) |v| {
            const Child = @typeInfo(T).optional.child;
            return toPyNewRefMode(Child, v, mode);
        }
        PyObject.incRef(ffi.pyNone());
        return ffi.pyNone();
    }

    return switch (T) {
        // Raw pointers are shared with a new reference so callers keep theirs.
        *c.PyObject => blk: {
            PyObject.incRef(value);
            break :blk value;
        },
        OwnedObject,
        BorrowedObject,
        OwnedAsyncGenerator,
        AsyncGenerator,
        OwnedBytes,
        Bytes,
        OwnedByteArray,
        ByteArray,
        OwnedList,
        List,
        OwnedDict,
        Dict,
        OwnedTuple,
        Tuple,
        OwnedSet,
        Set,
        OwnedFrozenSet,
        FrozenSet,
        => blk: {
            const ptr = wrapperPtr(value);
            PyObject.incRef(ptr);
            break :blk ptr;
        },
        else => toPyMode(T, value, mode),
    };
}

/// Release resources held by a converted value after a partial conversion
/// failure. Owned wrappers are released; borrowed wrappers (and wrappers
/// without a compile-time `is_owned = false` marker) are no-ops.
pub fn deinitConverted(comptime T: type, value: T) void {
    if (comptime isMaybeType(T)) {
        switch (value) {
            .value => |inner| deinitConverted(MaybePayload(T), inner),
            else => {},
        }
        return;
    }
    switch (T) {
        []const u8, [:0]const u8, []u8, [:0]u8 => {},
        else => switch (@typeInfo(T)) {
            .optional => |opt| {
                if (value) |inner| deinitConverted(opt.child, inner);
            },
            .array => |arr| {
                for (value) |item| deinitConverted(arr.child, item);
            },
            .@"struct" => |st| {
                if (comptime @hasDecl(T, "is_owned")) {
                    if (comptime !T.is_owned) return;
                    var copy = value;
                    copy.deinit();
                    return;
                }
                if (st.is_tuple) {
                    inline for (st.field_names, st.field_types, st.field_attrs) |name, FT, attrs| {
                        if (comptime !attrs.@"comptime") deinitConverted(FT, @field(value, name));
                    }
                } else if (@hasDecl(T, "deinit")) {
                    var copy = value;
                    copy.deinit();
                } else if (@hasDecl(T, "release")) {
                    var copy = value;
                    copy.release();
                }
            },
            else => {},
        },
    }
}

fn tupleFromPyMode(comptime T: type, ptr: *c.PyObject, comptime mode: ByteMode) PyError!T {
    if (!checkTuple(ptr)) return raise(.TypeError, "expected tuple");
    const st = @typeInfo(T).@"struct";
    const size = try PyTuple.size(ptr);
    if (size != st.field_names.len) {
        return raiseFmt(.TypeError, "expected tuple of length {d}, got {d}", .{ st.field_names.len, size });
    }

    var result: T = undefined;
    var initialized: usize = 0;
    errdefer {
        inline for (st.field_names, st.field_types, 0..) |name, FT, i| {
            if (i < initialized) deinitConverted(FT, @field(result, name));
        }
    }
    inline for (st.field_names, st.field_types, 0..) |name, FT, i| {
        const item = try PyTuple.getItem(ptr, i);
        @field(result, name) = try fromPyMode(FT, item, mode);
        initialized = i + 1;
    }
    return result;
}

fn arrayFromPyMode(
    comptime Elem: type,
    comptime N: usize,
    ptr: *c.PyObject,
    comptime mode: ByteMode,
) PyError![N]Elem {
    var seq: Sequence = try .fast(ptr, "expected a sequence");
    defer seq.deinit();
    const size = try seq.len();
    if (size != N) {
        return raiseFmt(.TypeError, "expected sequence of length {d}, got {d}", .{ N, size });
    }

    var result: [N]Elem = undefined;
    var initialized: usize = 0;
    errdefer {
        for (result[0..initialized]) |item| deinitConverted(Elem, item);
    }
    for (0..N) |i| {
        const item = try seq.get(i);
        defer item.deinit();
        result[i] = try fromPyMode(Elem, item.ptr, mode);
        initialized = i + 1;
    }
    return result;
}

fn structFromPyMode(comptime T: type, ptr: *c.PyObject, comptime mode: ByteMode) PyError!T {
    if (!checkDict(ptr)) return raise(.TypeError, "expected dict");
    const dict: Dict = try .fromObject(ptr);
    const st = @typeInfo(T).@"struct";

    var result: T = undefined;
    var initialized: usize = 0;
    errdefer {
        var index: usize = 0;
        inline for (st.field_names, st.field_types, st.field_attrs) |name, FT, attrs| {
            if (comptime !attrs.@"comptime") {
                if (index < initialized) deinitConverted(FT, @field(result, name));
                index += 1;
            }
        }
    }
    inline for (st.field_names, st.field_types, st.field_attrs) |name, FT, attrs| {
        if (comptime !attrs.@"comptime") {
            const item = try dict.getItem(name);
            if (item) |value_obj| {
                @field(result, name) = try fromPyMode(FT, value_obj.ptr, mode);
            } else {
                const default_value = comptime attrs.defaultValue(FT);
                if (default_value) |default| {
                    @field(result, name) = default;
                } else {
                    return raiseFmt(.TypeError, "missing dict key '{s}'", .{name});
                }
            }
            initialized += 1;
        }
    }
    return result;
}

fn structToPyMode(comptime T: type, value: T, comptime mode: ByteMode) PyError!*c.PyObject {
    const st = @typeInfo(T).@"struct";
    var dict: OwnedDict = try .init();
    errdefer dict.deinit();
    inline for (st.field_names, st.field_attrs) |name, attrs| {
        if (comptime !attrs.@"comptime") {
            try dictSetItemMode(dict.obj.ptr, name, @field(value, name), mode);
        }
    }
    return dict.toPyObject();
}

fn dictSetItemMode(
    dict: *c.PyObject,
    comptime key: []const u8,
    value: anytype,
    comptime mode: ByteMode,
) PyError!void {
    // Struct keys always stay Python str; only values follow byte mode.
    const key_obj = try PyUnicode.fromSlice(key);
    defer PyObject.decRef(key_obj);
    const value_obj = try toPyNewRefMode(@TypeOf(value), value, mode);
    defer PyObject.decRef(value_obj);
    try PyDict.setItem(dict, key_obj, value_obj);
}

fn listFromSliceMode(comptime Elem: type, values: []const Elem, comptime mode: ByteMode) PyError!OwnedList {
    var list: OwnedList = try .init(values.len);
    errdefer list.deinit();
    for (values, 0..) |value, i| {
        const item = try toPyNewRefMode(Elem, value, mode);
        try PyList.setItem(list.obj.ptr, i, item);
    }
    return list;
}

fn tupleFromStructMode(comptime T: type, value: T, comptime mode: ByteMode) PyError!OwnedTuple {
    const st = @typeInfo(T).@"struct";
    const tuple_obj = try PyTuple.new(st.field_names.len);
    errdefer PyObject.decRef(tuple_obj);
    inline for (st.field_names, st.field_types, 0..) |name, FT, i| {
        const item = try toPyNewRefMode(FT, @field(value, name), mode);
        // PyTuple_SetItem steals the reference, including on error.
        try PyTuple.setItem(tuple_obj, i, item);
    }
    return .{ .obj = .{ .ptr = tuple_obj } };
}

fn copyBytesFromPyMode(
    comptime T: type,
    ptr: *c.PyObject,
    allocator: Allocator,
    comptime mode: ByteMode,
) PyError!T {
    if (comptime mode == .bytes) {
        if (!checkBytes(ptr)) return raise(.TypeError, "expected bytes");
        const data = try PyBytes.slice(ptr);
        const value = try duplicateBytes(T, data, allocator);
        return value;
    }
    var input: StrOrBytes = try .fromObject(ptr);
    defer input.deinit();
    const data = try input.slice();
    const value = try duplicateBytes(T, data, allocator);
    return value;
}

fn duplicateBytes(comptime T: type, data: []const u8, allocator: Allocator) PyError!T {
    const buffer = if (comptime isSentinelSliceType(T))
        allocator.allocSentinel(u8, data.len, 0) catch return raise(.MemoryError, "out of memory")
    else
        allocator.alloc(u8, data.len) catch return raise(.MemoryError, "out of memory");
    if (data.len != 0) @memcpy(buffer[0..data.len], data);
    return @as(T, buffer);
}

fn sliceFromPyAllocMode(
    comptime T: type,
    comptime Elem: type,
    ptr: *c.PyObject,
    allocator: Allocator,
    comptime mode: ByteMode,
) PyError!T {
    var seq: Sequence = try .fast(ptr, "expected a sequence");
    defer seq.deinit();
    const size = try seq.len();
    const buffer = allocator.alloc(Elem, size) catch return raise(.MemoryError, "out of memory");
    var initialized: usize = 0;
    errdefer {
        for (buffer[0..initialized]) |item| cleanupAlloc(Elem, item, allocator);
        allocator.free(buffer);
    }
    for (0..size) |i| {
        const item = try seq.get(i);
        defer item.deinit();
        buffer[i] = try fromPyAllocMode(Elem, item.ptr, allocator, mode);
        initialized = i + 1;
    }
    return @as(T, buffer);
}

fn arrayFromPyAllocMode(
    comptime Elem: type,
    comptime N: usize,
    ptr: *c.PyObject,
    allocator: Allocator,
    comptime mode: ByteMode,
) PyError![N]Elem {
    var seq: Sequence = try .fast(ptr, "expected a sequence");
    defer seq.deinit();
    const size = try seq.len();
    if (size != N) {
        return raiseFmt(.TypeError, "expected sequence of length {d}, got {d}", .{ N, size });
    }

    var result: [N]Elem = undefined;
    var initialized: usize = 0;
    errdefer {
        for (result[0..initialized]) |item| cleanupAlloc(Elem, item, allocator);
    }
    for (0..N) |i| {
        const item = try seq.get(i);
        defer item.deinit();
        result[i] = try fromPyAllocMode(Elem, item.ptr, allocator, mode);
        initialized = i + 1;
    }
    return result;
}

fn tupleFromPyAllocMode(
    comptime T: type,
    ptr: *c.PyObject,
    allocator: Allocator,
    comptime mode: ByteMode,
) PyError!T {
    if (!checkTuple(ptr)) return raise(.TypeError, "expected tuple");
    const st = @typeInfo(T).@"struct";
    const size = try PyTuple.size(ptr);
    if (size != st.field_names.len) {
        return raiseFmt(.TypeError, "expected tuple of length {d}, got {d}", .{ st.field_names.len, size });
    }

    var result: T = undefined;
    var initialized: usize = 0;
    errdefer {
        inline for (st.field_names, st.field_types, 0..) |name, FT, i| {
            if (i < initialized) cleanupAlloc(FT, @field(result, name), allocator);
        }
    }
    inline for (st.field_names, st.field_types, 0..) |name, FT, i| {
        const item = try PyTuple.getItem(ptr, i);
        @field(result, name) = try fromPyAllocMode(FT, item, allocator, mode);
        initialized = i + 1;
    }
    return result;
}

fn allocDefaultValue(comptime T: type, value: T, allocator: Allocator) PyError!T {
    if (comptime isOptionalType(T)) {
        if (value) |inner| {
            const Child = @typeInfo(T).optional.child;
            const copied = try allocDefaultValue(Child, inner, allocator);
            return @as(T, copied);
        }
        return @as(T, null);
    }
    if (comptime isByteSliceType(T)) {
        const copied = try duplicateBytes(T, value, allocator);
        return copied;
    }
    return switch (@typeInfo(T)) {
        .pointer => |ptr_info| blk: {
            if (comptime ptr_info.size != .slice) break :blk value;
            const buffer = allocator.alloc(ptr_info.child, value.len) catch
                return raise(.MemoryError, "out of memory");
            var initialized: usize = 0;
            errdefer {
                for (buffer[0..initialized]) |item| cleanupAlloc(ptr_info.child, item, allocator);
                allocator.free(buffer);
            }
            for (value, 0..) |item, i| {
                buffer[i] = try allocDefaultValue(ptr_info.child, item, allocator);
                initialized = i + 1;
            }
            break :blk @as(T, buffer);
        },
        .array => |arr| blk: {
            var result: T = undefined;
            var initialized: usize = 0;
            errdefer {
                for (result[0..initialized]) |item| cleanupAlloc(arr.child, item, allocator);
            }
            for (value, 0..) |item, i| {
                result[i] = try allocDefaultValue(arr.child, item, allocator);
                initialized = i + 1;
            }
            break :blk result;
        },
        .@"struct" => |st| blk: {
            if (comptime @hasDecl(T, "is_owned")) break :blk value;
            if (!st.is_tuple and (@hasDecl(T, "deinit") or @hasDecl(T, "release"))) break :blk value;
            var result: T = undefined;
            var initialized: usize = 0;
            errdefer {
                if (st.is_tuple) {
                    inline for (st.field_names, st.field_types, 0..) |name, FT, i| {
                        if (i < initialized) cleanupAlloc(FT, @field(result, name), allocator);
                    }
                } else {
                    var index: usize = 0;
                    inline for (st.field_names, st.field_types, st.field_attrs) |name, FT, attrs| {
                        if (comptime !attrs.@"comptime") {
                            if (index < initialized) cleanupAlloc(FT, @field(result, name), allocator);
                            index += 1;
                        }
                    }
                }
            }
            inline for (st.field_names, st.field_types, st.field_attrs, 0..) |name, FT, attrs, i| {
                if (st.is_tuple) {
                    @field(result, name) = try allocDefaultValue(FT, @field(value, name), allocator);
                    initialized = i + 1;
                } else if (comptime !attrs.@"comptime") {
                    @field(result, name) = try allocDefaultValue(FT, @field(value, name), allocator);
                    initialized += 1;
                } else {
                    @field(result, name) = @field(value, name);
                }
            }
            break :blk result;
        },
        .@"union", .@"enum", .error_set, .@"fn", .@"opaque" => value,
        else => value,
    };
}

fn structFromPyAllocMode(
    comptime T: type,
    ptr: *c.PyObject,
    allocator: Allocator,
    comptime mode: ByteMode,
) PyError!T {
    if (!checkDict(ptr)) return raise(.TypeError, "expected dict");
    const dict: Dict = try .fromObject(ptr);
    const st = @typeInfo(T).@"struct";

    var result: T = undefined;
    var initialized: usize = 0;
    errdefer {
        var index: usize = 0;
        inline for (st.field_names, st.field_types, st.field_attrs) |name, FT, attrs| {
            if (comptime !attrs.@"comptime") {
                if (index < initialized) cleanupAlloc(FT, @field(result, name), allocator);
                index += 1;
            }
        }
    }
    inline for (st.field_names, st.field_types, st.field_attrs) |name, FT, attrs| {
        if (comptime !attrs.@"comptime") {
            const item = try dict.getItem(name);
            if (item) |value_obj| {
                @field(result, name) = try fromPyAllocMode(FT, value_obj.ptr, allocator, mode);
            } else {
                const default_value = comptime attrs.defaultValue(FT);
                if (default_value) |default| {
                    @field(result, name) = try allocDefaultValue(FT, default, allocator);
                } else {
                    return raiseFmt(.TypeError, "missing dict key '{s}'", .{name});
                }
            }
            initialized += 1;
        }
    }
    return result;
}

fn iterateToSlice(comptime T: type, obj: *c.PyObject, allocator: Allocator) PyError![]T {
    var values: std.ArrayList(T) = .empty;
    errdefer {
        for (values.items) |item| deinitConverted(T, item);
        values.deinit(allocator);
    }
    var it: Iterator = try .fromObject(obj);
    defer it.deinit();
    while (try it.next()) |item| {
        defer item.deinit();
        const value = try fromPy(T, item.ptr);
        values.append(allocator, value) catch |err| {
            deinitConverted(T, value);
            return err;
        };
    }
    return values.toOwnedSlice(allocator) catch return raise(.MemoryError, "out of memory");
}

// ============================================================================
// Object call helpers
// ============================================================================

fn buildCallArgsTuple(args: anytype) PyError!*c.PyObject {
    const Args = @TypeOf(args);
    const info = @typeInfo(Args);
    if (info != .@"struct" or !info.@"struct".is_tuple) {
        @compileError("callKw() expects args to be a tuple literal");
    }
    const field_names = info.@"struct".field_names;
    const field_types = info.@"struct".field_types;
    const tuple = try PyTuple.new(field_names.len);
    errdefer PyObject.decRef(tuple);
    inline for (field_names, field_types, 0..) |field_name, field_type, i| {
        const item = try toPyNewRef(field_type, @field(args, field_name));
        // PyTuple_SetItem steals the reference, including on error.
        try PyTuple.setItem(tuple, i, item);
    }
    return tuple;
}

fn setKwarg(dict: *c.PyObject, comptime name: []const u8, value: anytype) PyError!void {
    const value_obj = try toPyNewRef(@TypeOf(value), value);
    defer PyObject.decRef(value_obj);
    const key: [:0]const u8 = comptime ffi.cstr(name);
    try PyDict.setItemString(dict, key, value_obj);
}

fn buildStructKwargs(kwargs: anytype) PyError!OwnedObject {
    const Kwargs = @TypeOf(kwargs);
    const info = @typeInfo(Kwargs);
    if (info != .@"struct") {
        @compileError("callKw() expects kwargs as a named struct literal, py.Dict, or .{}");
    }
    const st = info.@"struct";
    if (st.is_tuple and st.field_names.len != 0) {
        @compileError("callKw() expects kwargs as a named struct literal, py.Dict, or .{}");
    }
    var dict: OwnedDict = try .init();
    errdefer dict.deinit();
    inline for (st.field_names, st.field_types, st.field_attrs) |field_name, field_type, attrs| {
        if (comptime !attrs.@"comptime") {
            const value = @field(kwargs, field_name);
            if (comptime isOptionalType(field_type)) {
                if (value) |inner| {
                    try setKwarg(dict.obj.ptr, field_name, inner);
                }
            } else {
                try setKwarg(dict.obj.ptr, field_name, value);
            }
        }
    }
    return dict.obj;
}

fn buildCallKwargs(kwargs: anytype) PyError!OwnedObject {
    const Kwargs = @TypeOf(kwargs);
    return switch (Kwargs) {
        Dict, OwnedDict => kwargs.incref(),
        Object, OwnedObject => blk: {
            if (!kwargs.isDict()) return raise(.TypeError, "expected dict");
            break :blk kwargs.incref();
        },
        else => buildStructKwargs(kwargs),
    };
}

/// Borrow Python None as an Object.
pub fn none() Object {
    return .borrowed(ffi.pyNone());
}

/// Borrow Python NotImplemented as an Object.
pub fn notImplemented() Object {
    return .borrowed(ffi.pyNotImplemented());
}

fn visitPtr(obj: anytype) *c.PyObject {
    const T = @TypeOf(obj);
    if (comptime isWrapperType(T)) return wrapperPtr(obj);
    if (comptime T == InternedName) return obj.ptr;
    if (comptime T == *c.PyObject) return obj;
    @compileError(fmt.comptimePrint(
        "visit expects a Python wrapper or *PyObject, got {s}",
        .{@typeName(T)},
    ));
}

/// Visit an object from a GC `traverse` hook.
///
/// Accepts borrowed or owned wrappers. Returns 0 when `visit_fn` is null;
/// otherwise calls `visit_fn` with the raw pointer and propagates its return
/// code.
pub fn visit(obj: anytype, visit_fn: VisitProc, arg: VisitArg) c_int {
    const visit_cb = visit_fn orelse return 0;
    return visit_cb(visitPtr(obj), arg);
}

/// Visit an optional object from a GC `traverse` hook.
///
/// Accepts optional borrowed or owned wrappers. Returns 0 when the object is
/// absent or `visit_fn` is null.
pub fn visitOptional(obj: anytype, visit_fn: VisitProc, arg: VisitArg) c_int {
    const T = @TypeOf(obj);
    if (comptime T == @TypeOf(null)) return 0;
    if (comptime isOptionalType(T)) {
        const value = obj orelse return 0;
        return visit(value, visit_fn, arg);
    }
    return visit(obj, visit_fn, arg);
}

/// Error returned by `Visitor.visitOrError` / `visitOptionalOrError` when the
/// GC traversal callback returns a nonzero status.
pub const VisitError = error{VisitFailed};

/// High-level GC traversal visitor passed to alternate `traverse` hooks.
///
/// The raw hook form `fn (*Payload, py.VisitProc, py.VisitArg) c_int` remains
/// fully supported. Hooks may instead accept `py.Visitor` and return `bool`
/// (`true` to continue, using `visit`/`visitOptional`) or `py.VisitError!void`
/// (using `visitOrError`/`visitOptionalOrError` with `try`).
pub const Visitor = struct {
    visit_fn: VisitProc = null,
    arg: VisitArg = null,

    /// Construct a visitor from a raw callback and opaque argument.
    pub fn init(visit_fn: VisitProc, arg: VisitArg) Visitor {
        return .{ .visit_fn = visit_fn, .arg = arg };
    }

    /// Visit an object. Returns `true` when traversal should continue and
    /// `false` when the callback reported failure (nonzero return code).
    pub fn visit(self: Visitor, obj: anytype) bool {
        const visit_fn = self.visit_fn orelse return true;
        return visit_fn(visitPtr(obj), self.arg) == 0;
    }

    /// Visit an optional object (or `null`). Returns `true` when traversal
    /// should continue and `false` when the callback reported failure.
    pub fn visitOptional(self: Visitor, obj: anytype) bool {
        const T = @TypeOf(obj);
        if (comptime T == @TypeOf(null)) return true;
        if (comptime isOptionalType(T)) {
            const value = obj orelse return true;
            return self.visit(value);
        }
        return self.visit(obj);
    }

    /// Visit an object, returning `error.VisitFailed` when the callback
    /// reports failure.
    pub fn visitOrError(self: Visitor, obj: anytype) VisitError!void {
        if (!self.visit(obj)) return error.VisitFailed;
    }

    /// Visit an optional object (or `null`), returning `error.VisitFailed`
    /// when the callback reports failure.
    pub fn visitOptionalOrError(self: Visitor, obj: anytype) VisitError!void {
        if (!self.visitOptional(obj)) return error.VisitFailed;
    }
};

/// Clear an optional owning slot using `Py_CLEAR` order.
///
/// Reads the optional value, sets the slot to null, then releases the old
/// value through its `deinit` method. Reentrant code triggered while
/// releasing observes an already-null slot.
pub fn clearOptional(slot: anytype) void {
    const SlotPtr = @TypeOf(slot);
    const ptr_info = @typeInfo(SlotPtr);
    if (ptr_info != .pointer or ptr_info.pointer.size != .one) {
        @compileError("clearOptional expects a pointer to an optional value");
    }
    const Optional = ptr_info.pointer.child;
    const optional_info = @typeInfo(Optional);
    if (optional_info != .optional) {
        @compileError("clearOptional expects a pointer to an optional value");
    }
    const Child = optional_info.optional.child;
    if (comptime @hasDecl(Child, "is_owned") and !Child.is_owned) {
        @compileError(fmt.comptimePrint(
            "clearOptional requires an owning wrapper type, found borrowed {s}",
            .{@typeName(Child)},
        ));
    }
    const has_deinit = switch (@typeInfo(Child)) {
        .@"struct", .@"union", .@"enum", .@"opaque" => @hasDecl(Child, "deinit"),
        else => false,
    };
    if (comptime !has_deinit) {
        @compileError(fmt.comptimePrint(
            "clearOptional requires {s} to declare deinit",
            .{@typeName(Child)},
        ));
    }
    var old = slot.*;
    slot.* = null;
    if (old) |*value| value.deinit();
}

/// Check if a type is optional.
pub fn isOptionalType(comptime T: type) bool {
    return @typeInfo(T) == .optional;
}

/// Return true for types produced by `Maybe(T)`.
pub fn isMaybeType(comptime T: type) bool {
    if (comptime @typeInfo(T) != .@"union") return false;
    return @hasDecl(T, "is_maybe");
}

/// Return the payload type `T` of a `Maybe(T)` type.
pub fn MaybePayload(comptime T: type) type {
    if (comptime !isMaybeType(T)) {
        @compileError(fmt.comptimePrint("expected py.Maybe(T), got {s}", .{@typeName(T)}));
    }
    return T.Payload;
}

test "definitionKey distinguishes comptime definitions" {
    const First = struct {};
    const Second = struct {};
    try std.testing.expectEqual(definitionKey(First), definitionKey(First));
    try std.testing.expect(definitionKey(First) != definitionKey(Second));

    const first_error = exception("FirstError", "doc", .ValueError);
    const second_error = exception("SecondError", "doc", .ValueError);
    const first_error_again = exception("FirstError", "doc", .ValueError);
    try std.testing.expect(first_error.definition_key != second_error.definition_key);
    try std.testing.expectEqual(first_error.definition_key, first_error_again.definition_key);
}

test "visit helpers handle null callbacks and optional objects" {
    const Probe = struct {
        const Self = @This();
        calls: usize = 0,
        last_arg: VisitArg = null,

        fn callback(_: [*c]c.PyObject, arg: VisitArg) callconv(.c) c_int {
            const self: *Self = @ptrCast(@alignCast(arg.?));
            self.calls += 1;
            self.last_arg = arg;
            return 1;
        }
    };

    const dummy: *c.PyObject = @ptrFromInt(@alignOf(c.PyObject));
    const obj: Object = .borrowed(dummy);
    var probe_state: Probe = .{};
    const arg: VisitArg = @ptrCast(&probe_state);

    try std.testing.expectEqual(@as(c_int, 0), visit(obj, null, arg));
    try std.testing.expectEqual(@as(c_int, 0), visitOptional(null, Probe.callback, arg));
    try std.testing.expectEqual(@as(c_int, 0), visitOptional(null, null, arg));
    try std.testing.expectEqual(@as(c_int, 1), visit(obj, Probe.callback, arg));
    try std.testing.expectEqual(@as(usize, 1), probe_state.calls);
    try std.testing.expect(probe_state.last_arg == arg);
    try std.testing.expectEqual(@as(c_int, 1), visitOptional(obj, Probe.callback, arg));
    try std.testing.expectEqual(@as(usize, 2), probe_state.calls);

    const visitor: Visitor = .init(Probe.callback, arg);
    try std.testing.expect(!visitor.visit(obj));
    try std.testing.expect(!visitor.visitOptional(obj));
    try std.testing.expect(visitor.visitOptional(null));
    try std.testing.expectError(error.VisitFailed, visitor.visitOrError(obj));
    try std.testing.expectError(error.VisitFailed, visitor.visitOptionalOrError(obj));
    try visitor.visitOptionalOrError(null);
    try std.testing.expectEqual(@as(usize, 6), probe_state.calls);

    const OkProbe = struct {
        fn callback(_: [*c]c.PyObject, _: VisitArg) callconv(.c) c_int {
            return 0;
        }
    };
    const ok_visitor: Visitor = .init(OkProbe.callback, arg);
    try std.testing.expect(ok_visitor.visit(obj));
    try std.testing.expect(ok_visitor.visitOptional(obj));
    try std.testing.expect(ok_visitor.visitOptional(null));
    try ok_visitor.visitOrError(obj);
    try ok_visitor.visitOptionalOrError(obj);
}

test "SendResult and AsyncGenerator wrapper metadata" {
    const Step = SendResult(?i64);
    try std.testing.expectEqual(@as(?type, ?i64), sendResultPayload(Step));
    try std.testing.expect(sendResultPayload(OwnedObject) == null);
    try std.testing.expect(SendOutcome == SendResult(OwnedObject));
    try std.testing.expect(OwnedAsyncGenerator.is_owned);
    try std.testing.expect(!AsyncGenerator.is_owned);
    try std.testing.expect(isWrapperType(AsyncGenerator));
    try std.testing.expect(isWrapperType(OwnedAsyncGenerator));
}

test "ownership markers distinguish owned and borrowed wrappers" {
    try std.testing.expect(OwnedObject.is_owned);
    try std.testing.expect(!Object.is_owned);
    try std.testing.expect(OwnedBytes.is_owned);
    try std.testing.expect(!Bytes.is_owned);
    try std.testing.expect(OwnedList.is_owned);
    try std.testing.expect(!List.is_owned);
    try std.testing.expect(OwnedDict.is_owned);
    try std.testing.expect(!Dict.is_owned);
    try std.testing.expect(OwnedTuple.is_owned);
    try std.testing.expect(!Tuple.is_owned);
    try std.testing.expect(OwnedSet.is_owned);
    try std.testing.expect(!Set.is_owned);
    try std.testing.expect(OwnedFrozenSet.is_owned);
    try std.testing.expect(!FrozenSet.is_owned);
    try std.testing.expect(OwnedByteArray.is_owned);
    try std.testing.expect(!ByteArray.is_owned);
    try std.testing.expect(isWrapperType(OwnedObject));
    try std.testing.expect(isWrapperType(Object));
    try std.testing.expect(isWrapperType(OwnedList));
    try std.testing.expect(!isWrapperType(Long));
}

test "InternedName resolves method-name pointers and owning metadata" {
    const dummy: *c.PyObject = @ptrFromInt(@alignOf(c.PyObject));
    const interned: InternedName = .{ .ptr = dummy };
    try std.testing.expect(InternedName.is_owned);
    try std.testing.expectEqual(dummy, attributeNamePtr(interned));
    try std.testing.expectEqual(dummy, attributeNamePtr(&interned));
    try std.testing.expectEqual(dummy, attributeNamePtr(@constCast(&interned)));
    const borrowed: Object = .borrowed(dummy);
    try std.testing.expectEqual(dummy, attributeNamePtr(borrowed));
    const owned: OwnedObject = .owned(dummy);
    try std.testing.expectEqual(dummy, attributeNamePtr(owned));
    try std.testing.expectEqual(dummy, attributeNamePtr(dummy));

    const Probe = struct {
        const Self = @This();
        last: ?*c.PyObject = null,

        fn callback(obj: [*c]c.PyObject, arg: VisitArg) callconv(.c) c_int {
            const self: *Self = @ptrCast(@alignCast(arg.?));
            self.last = @ptrCast(obj);
            return 1;
        }
    };
    var probe_state: Probe = .{};
    try std.testing.expectEqual(
        @as(c_int, 1),
        visit(interned, Probe.callback, @ptrCast(&probe_state)),
    );
    try std.testing.expect(probe_state.last == dummy);
}

test "deinitConverted releases owned wrappers and no-ops borrowed wrappers" {
    const dummy: *c.PyObject = @ptrFromInt(@alignOf(c.PyObject));
    const borrowed_obj: Object = .borrowed(dummy);
    const borrowed_list: List = .borrowed(dummy);
    const maybe_borrowed: ?Object = borrowed_obj;
    // Borrowed wrappers must be safe no-ops even with a non-dereferenceable
    // pointer on error paths.
    deinitConverted(Object, borrowed_obj);
    deinitConverted(List, borrowed_list);
    deinitConverted(?Object, maybe_borrowed);
    deinitConverted(?List, null);
    try std.testing.expectEqual(dummy, borrowPtr(borrowed_obj));
}

fn borrowPtr(obj: Object) *c.PyObject {
    return obj.ptr;
}

test "freePyAlloc frees nested slices recursively" {
    const allocator = std.testing.allocator;
    const Nested = struct {
        name: [:0]u8,
        rows: [][]i64,
        pair: struct { i64, []u8 },
        note: ?[]u8,
    };

    const name = try allocator.allocSentinel(u8, 3, 0);
    @memcpy(name, "cfg");
    const rows = try allocator.alloc([]i64, 2);
    rows[0] = try allocator.dupe(i64, &.{ 1, 2 });
    rows[1] = try allocator.dupe(i64, &.{3});
    const label = try allocator.dupe(u8, "tag");
    const note = try allocator.dupe(u8, "note");

    const value: Nested = .{
        .name = name,
        .rows = rows,
        .pair = .{ 7, label },
        .note = note,
    };
    freePyAlloc(Nested, value, allocator);
    freePyAlloc(?[]u8, null, allocator);
    freePyAlloc(?[]u8, try allocator.dupe(u8, "x"), allocator);
}

test "Maybe distinguishes unset, none, and value states" {
    const MaybeInt = Maybe(i64);
    try std.testing.expect(isMaybeType(MaybeInt));
    try std.testing.expect(!isMaybeType(?i64));
    try std.testing.expectEqual(i64, MaybePayload(MaybeInt));

    const unset_value: MaybeInt = .unset;
    const none_value: MaybeInt = .none;
    const payload_value: MaybeInt = .{ .value = 7 };
    try std.testing.expect(unset_value.isUnset());
    try std.testing.expect(!unset_value.isNone());
    try std.testing.expect(none_value.isNone());
    try std.testing.expectEqual(@as(?i64, null), none_value.get());
    try std.testing.expectEqual(@as(?i64, 7), payload_value.get());
    try std.testing.expectEqual(@as(i64, 9), unset_value.getOr(9));
    try std.testing.expectEqual(@as(i64, 7), payload_value.getOr(9));
    try std.testing.expect(MaybeInt.fromOptional(null).isNone());
    try std.testing.expectEqual(@as(?i64, 4), MaybeInt.fromOptional(4).get());
    try std.testing.expectEqual(@as(?i64, null), unset_value.toOptional());
    try std.testing.expectEqual(@as(?i64, 7), payload_value.toOptional());
    try std.testing.expectEqual(Unset.unset, unset);
}

test "asObject normalizes borrowed, owned, and raw pointers" {
    const dummy: *c.PyObject = @ptrFromInt(@alignOf(c.PyObject));
    const borrowed: Object = .borrowed(dummy);
    const owned: OwnedObject = .owned(dummy);
    const maybe_owned: ?OwnedObject = owned;

    try std.testing.expectEqual(dummy, asObject(borrowed).ptr);
    try std.testing.expectEqual(dummy, asObject(owned).ptr);
    try std.testing.expectEqual(dummy, asObject(dummy).ptr);
    try std.testing.expectEqual(dummy, wrapperPtr(owned));
    try std.testing.expectEqual(dummy, optionalObjectPtr(maybe_owned).?);
    try std.testing.expectEqual(dummy, optionalObjectPtr(borrowed).?);
    try std.testing.expect(optionalObjectPtr(null) == null);
}
