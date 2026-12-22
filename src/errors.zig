const std = @import("std");
const fmt = std.fmt;
const heap = std.heap;
const mem = std.mem;

const ffi = @import("ffi.zig");
const c = ffi.c;

/// Built-in Python exception kinds.
pub const Exception = enum {
    BaseException,
    Exception,
    KeyboardInterrupt,
    TypeError,
    ValueError,
    RuntimeError,
    MemoryError,
    OverflowError,
    BufferError,
    ZeroDivisionError,
    AttributeError,
    IndexError,
    KeyError,
    StopIteration,
    StopAsyncIteration,
    OSError,
    PermissionError,
};

pub const PyError = error{ PythonError, OutOfMemory };

/// Raise a Python exception of a given kind.
///
/// Accepts any UTF-8 slice, including dynamic slices without a trailing NUL.
pub inline fn raise(comptime kind: Exception, msg: []const u8) PyError {
    setError(kind, msg);
    return error.PythonError;
}

/// Set a Python exception of a given kind without returning an error.
///
/// Accepts any UTF-8 slice, including dynamic slices without a trailing NUL.
pub inline fn setError(comptime kind: Exception, msg: []const u8) void {
    setErrorOnExceptionType(exceptionPtr(kind), msg);
}

/// Raise a Python exception with a runtime-formatted message.
///
/// The message is built with `fmt` and `args` at runtime. Long messages fall
/// back from a stack buffer to heap allocation so they are never truncated.
pub fn raiseFmt(comptime kind: Exception, comptime format: []const u8, args: anytype) PyError {
    setErrorFmt(kind, format, args);
    return error.PythonError;
}

/// Set a Python exception with a runtime-formatted message.
pub fn setErrorFmt(comptime kind: Exception, comptime format: []const u8, args: anytype) void {
    setErrorFmtOnExceptionType(exceptionPtr(kind), format, args);
}

/// Set an exception with a UTF-8 message on a specific exception type object.
pub fn setErrorOnExceptionType(type_ptr: *c.PyObject, msg: []const u8) void {
    const text = unicodeFromSlice(msg);
    if (text == null) return;
    defer c.Py_DecRef(text);
    c.PyErr_SetObject(type_ptr, text);
}

/// Set an exception with a runtime-formatted message on a specific exception
/// type object.
pub fn setErrorFmtOnExceptionType(
    type_ptr: *c.PyObject,
    comptime format: []const u8,
    args: anytype,
) void {
    var buf: [256]u8 = undefined;
    if (mem.print(&buf, format, args)) |msg| {
        setErrorOnExceptionType(type_ptr, msg);
        return;
    } else |_| {}

    const heap_msg = heap.c_allocator.print(format, args) catch {
        setErrorOnExceptionType(type_ptr, "out of memory");
        return;
    };
    defer heap.c_allocator.free(heap_msg);
    setErrorOnExceptionType(type_ptr, heap_msg);
}

fn unicodeFromSlice(msg: []const u8) [*c]c.PyObject {
    const ptr: [*c]const u8 = if (msg.len == 0) null else msg.ptr;
    return c.PyUnicode_FromStringAndSize(ptr, @intCast(msg.len));
}

/// Raise a Python exception of a given kind with a Python object as its value.
///
/// For `.StopIteration`, the object becomes the exception's `value` attribute,
/// which is how an iterator returns a final value to `await`.
pub inline fn raiseObject(comptime kind: Exception, obj: *c.PyObject) PyError {
    c.PyErr_SetObject(exceptionPtr(kind), obj);
    return error.PythonError;
}

/// Return true if a Python exception is already set.
pub inline fn errorOccurred() bool {
    return c.PyErr_Occurred() != null;
}

/// Clear the current Python exception indicator.
pub inline fn clearError() void {
    c.PyErr_Clear();
}

fn hasRaisedExceptionApi() bool {
    // PyErr_GetRaisedException/PyErr_SetRaisedException joined the stable ABI
    // in 3.12. Newer headers declare them unconditionally, so gate on the
    // ABI3 minimum version as well to stay compatible with Python 3.11.
    if (comptime !ffi.limitedApiAtLeast(0x030c0000)) return false;
    return @hasDecl(c, "PyErr_GetRaisedException") and @hasDecl(c, "PyErr_SetRaisedException");
}

fn ptrFromC(ptr: [*c]c.PyObject) ?*c.PyObject {
    return if (ptr == null) null else @as(*c.PyObject, @ptrCast(ptr));
}

/// Saved Python exception state returned by `saveError`.
///
/// `saveError()` captures and clears the currently pending exception. Call
/// `restore()` once to put it back; restoring when nothing was saved is a
/// no-op. Use `discard()` only when intentionally dropping the saved error.
pub const SavedError = struct {
    exc: ?*c.PyObject = null,
    type_obj: ?*c.PyObject = null,
    value_obj: ?*c.PyObject = null,
    traceback_obj: ?*c.PyObject = null,

    /// Restore the saved exception, if any, replacing any current error.
    pub fn restore(self: SavedError) void {
        if (comptime hasRaisedExceptionApi()) {
            const exc = self.exc orelse return;
            if (c.PyErr_Occurred() != null) c.PyErr_Clear();
            c.PyErr_SetRaisedException(exc);
        } else {
            if (self.type_obj == null and self.value_obj == null and self.traceback_obj == null) return;
            if (c.PyErr_Occurred() != null) c.PyErr_Clear();
            c.PyErr_Restore(self.type_obj, self.value_obj, self.traceback_obj);
        }
    }

    /// Release saved references without restoring the exception.
    pub fn discard(self: SavedError) void {
        if (comptime hasRaisedExceptionApi()) {
            if (self.exc) |exc| c.Py_DecRef(exc);
        } else {
            if (self.type_obj) |obj| c.Py_DecRef(obj);
            if (self.value_obj) |obj| c.Py_DecRef(obj);
            if (self.traceback_obj) |obj| c.Py_DecRef(obj);
        }
    }
};

/// Save and clear the current Python exception.
///
/// The common cleanup pattern is:
/// ```zig
/// const saved = py.saveError();
/// defer saved.restore();
/// ```
pub fn saveError() SavedError {
    if (comptime hasRaisedExceptionApi()) {
        return .{ .exc = ptrFromC(c.PyErr_GetRaisedException()) };
    }
    var type_ptr: [*c]c.PyObject = null;
    var value_ptr: [*c]c.PyObject = null;
    var traceback_ptr: [*c]c.PyObject = null;
    c.PyErr_Fetch(&type_ptr, &value_ptr, &traceback_ptr);
    return .{
        .type_obj = ptrFromC(type_ptr),
        .value_obj = ptrFromC(value_ptr),
        .traceback_obj = ptrFromC(traceback_ptr),
    };
}

/// Check for pending signals and invoke their Python handlers.
///
/// Returns error.PythonError when a signal handler raises (for example
/// KeyboardInterrupt on SIGINT). Call this with the GIL held, typically after
/// restoring the GIL from a released section.
pub fn checkSignals() PyError!void {
    if (c.PyErr_CheckSignals() != 0) return error.PythonError;
}

pub inline fn reraise() !void {
    if (errorOccurred()) return error.PythonError;
}

/// Mapping entry for raiseError.
pub const ErrorMap = struct {
    err: anyerror,
    kind: Exception,
    msg: ?[:0]const u8 = null,
};

/// Raise a mapped Python exception for a Zig error.
pub fn raiseError(err: anyerror, comptime mapping: []const ErrorMap) PyError {
    inline for (mapping) |entry| {
        if (err == entry.err) {
            if (entry.msg) |msg| {
                setError(entry.kind, msg);
            } else {
                setPythonErrorKind(entry.kind, err);
            }
            return error.PythonError;
        }
    }
    setPythonError(err);
    return error.PythonError;
}

/// Set a Python exception from a Zig error if no exception is pending.
/// Common Zig errors are automatically mapped to appropriate Python exceptions.
pub fn setPythonError(err: anyerror) void {
    if (errorOccurred()) return;
    switch (err) {
        error.OutOfMemory => setError(.MemoryError, "out of memory"),
        error.InvalidCharacter, error.InvalidValue => setPythonErrorKind(.ValueError, err),
        error.Overflow => setPythonErrorKind(.OverflowError, err),
        error.DivisionByZero => setPythonErrorKind(.ZeroDivisionError, err),
        error.EndOfStream, error.FileNotFound => setPythonErrorKind(.OSError, err),
        error.AccessDenied => setPythonErrorKind(.PermissionError, err),
        else => setPythonErrorKind(.RuntimeError, err),
    }
}

/// Set a Python exception of a specific kind from a Zig error.
pub fn setPythonErrorKind(comptime kind: Exception, err: anyerror) void {
    var buf: [128]u8 = undefined;
    const fallback = "alloconda error";
    const msg = mem.printSentinel(&buf, "{s}", .{@errorName(err)}, 0) catch fallback;
    setError(kind, msg);
}

/// Create a reusable error wrapper function for a specific error mapping.
///
/// Example:
///     const WIRE_ERRORS = [_]ErrorMap{ ... };
///     const WireErrors = MakeErrorWrapper(&WIRE_ERRORS);
///
///     // Then use naturally with try:
///     const field = try WireErrors.wrap(reader.next());
pub fn MakeErrorWrapper(comptime mapping: []const ErrorMap) type {
    return struct {
        pub inline fn wrap(result: anytype) PyError!@typeInfo(@TypeOf(result)).error_union.payload {
            return result catch |err| raiseError(err, mapping);
        }
    };
}

/// Get the C pointer for a Python exception type.
pub fn exceptionPtr(kind: Exception) *c.PyObject {
    return switch (kind) {
        .BaseException => c.PyExc_BaseException,
        .Exception => c.PyExc_Exception,
        .KeyboardInterrupt => c.PyExc_KeyboardInterrupt,
        .TypeError => c.PyExc_TypeError,
        .ValueError => c.PyExc_ValueError,
        .RuntimeError => c.PyExc_RuntimeError,
        .MemoryError => c.PyExc_MemoryError,
        .OverflowError => c.PyExc_OverflowError,
        .BufferError => c.PyExc_BufferError,
        .ZeroDivisionError => c.PyExc_ZeroDivisionError,
        .AttributeError => c.PyExc_AttributeError,
        .IndexError => c.PyExc_IndexError,
        .KeyError => c.PyExc_KeyError,
        .StopIteration => c.PyExc_StopIteration,
        .StopAsyncIteration => c.PyExc_StopAsyncIteration,
        .OSError => c.PyExc_OSError,
        .PermissionError => c.PyExc_PermissionError,
    };
}
