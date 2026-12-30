//! Zig ergonomics for the low-level Python C API bindings.

const std = @import("std");
const fmt = std.fmt;
const heap = std.heap;
const ArenaAllocator = heap.ArenaAllocator;
const mem = std.mem;
const Allocator = mem.Allocator;

const errors = @import("errors.zig");

/// Default allocator backed by libc malloc/free.
pub const allocator = heap.c_allocator;

/// Python C API bindings translated from Python.h at build time.
pub const c = @import("python_c");

/// Opaque context pointer passed to a GC traverse hook.
pub const VisitArg = ?*anyopaque;

/// C callback type for GC traverse hooks (`visitproc`).
pub const VisitProc = ?*const fn ([*c]c.PyObject, VisitArg) callconv(.c) c_int;

/// Resolve the `getbufferproc` callback type for an API namespace.
///
/// The typedef lives in `cpython/object.h`, which is skipped under
/// `Py_LIMITED_API` on Python 3.11 even though `Py_buffer` is part of the
/// stable ABI since Python 3.11. Fall back to the matching function pointer
/// type so ABI3 builds keep the buffer protocol slots.
fn GetBufferProcType(comptime api: type) type {
    return if (@hasDecl(api, "getbufferproc"))
        api.getbufferproc
    else
        ?*const fn ([*c]api.PyObject, [*c]api.Py_buffer, c_int) callconv(.c) c_int;
}

/// C callback type for buffer export (`getbufferproc`).
pub const GetBufferProc = GetBufferProcType(c);

/// Resolve the `releasebufferproc` callback type for an API namespace.
fn ReleaseBufferProcType(comptime api: type) type {
    return if (@hasDecl(api, "releasebufferproc"))
        api.releasebufferproc
    else
        ?*const fn ([*c]api.PyObject, [*c]api.Py_buffer) callconv(.c) void;
}

/// C callback type for buffer release (`releasebufferproc`).
pub const ReleaseBufferProc = ReleaseBufferProcType(c);

/// Resolve the `PySendResult` enum type for an API namespace.
///
/// `PySendResult` joined the stable ABI in Python 3.10 and is available in
/// the supported 3.11+ headers; fall back to `c_int` for synthetic test
/// namespaces that only model the limited API.
fn SendResultType(comptime api: type) type {
    return if (@hasDecl(api, "PySendResult")) api.PySendResult else c_int;
}

/// Resolve the `sendfunc` callback type for an API namespace.
///
/// The typedef lives in `cpython/object.h`, which is skipped under
/// `Py_LIMITED_API`; fall back to the matching function pointer type so ABI3
/// builds keep the `Py_am_send` slot.
fn SendFuncType(comptime api: type) type {
    if (@hasDecl(api, "sendfunc")) return api.sendfunc;
    return ?*const fn (
        [*c]api.PyObject,
        [*c]api.PyObject,
        [*c][*c]api.PyObject,
    ) callconv(.c) SendResultType(api);
}

/// C callback type for the `Py_am_send` slot (`sendfunc`).
pub const SendFunc = SendFuncType(c);

/// Python memory allocator domain selected by the allocator factories below.
pub const PyMemDomain = enum {
    /// `PyMem_RawMalloc`/`PyMem_RawRealloc`/`PyMem_RawFree`: thread-safe and
    /// usable without the GIL.
    raw,
    /// `PyMem_Malloc`/`PyMem_Realloc`/`PyMem_Free`: requires the GIL.
    mem,
    /// `PyObject_Malloc`/`PyObject_Realloc`/`PyObject_Free`: requires the GIL.
    obj,
};

const max_align_bytes = @alignOf(std.c.max_align_t);
const max_align: mem.Alignment = .fromByteUnits(max_align_bytes);

// PyMem_Raw* joined the limited API in Python 3.13. ABI3 builds targeting
// older minimums fall back to libc malloc/realloc/free, which is what the raw
// domain wraps on CPython anyway.
fn rawDomainAlloc(size: usize) ?*anyopaque {
    if (comptime @hasDecl(c, "PyMem_RawMalloc")) return c.PyMem_RawMalloc(size);
    return std.c.malloc(size);
}

fn rawDomainRealloc(ptr: *anyopaque, size: usize) ?*anyopaque {
    if (comptime @hasDecl(c, "PyMem_RawRealloc")) return c.PyMem_RawRealloc(ptr, size);
    return std.c.realloc(ptr, size);
}

fn rawDomainFree(ptr: *anyopaque) void {
    if (comptime @hasDecl(c, "PyMem_RawFree")) return c.PyMem_RawFree(ptr);
    std.c.free(ptr);
}

fn domainAlloc(comptime domain: PyMemDomain, size: usize) ?[*]u8 {
    const raw = switch (domain) {
        .raw => rawDomainAlloc(size),
        .mem => c.PyMem_Malloc(size),
        .obj => c.PyObject_Malloc(size),
    };
    return if (raw) |ptr| @ptrCast(ptr) else null;
}

fn domainRealloc(comptime domain: PyMemDomain, ptr: [*]u8, size: usize) ?[*]u8 {
    const raw: *anyopaque = @ptrCast(ptr);
    const result = switch (domain) {
        .raw => rawDomainRealloc(raw, size),
        .mem => c.PyMem_Realloc(raw, size),
        .obj => c.PyObject_Realloc(raw, size),
    };
    return if (result) |resized| @ptrCast(resized) else null;
}

fn domainFree(comptime domain: PyMemDomain, ptr: [*]u8) void {
    const raw: *anyopaque = @ptrCast(ptr);
    switch (domain) {
        .raw => rawDomainFree(raw),
        .mem => c.PyMem_Free(raw),
        .obj => c.PyObject_Free(raw),
    }
}

fn alignedHeader(ptr: [*]u8) *[*]u8 {
    return @ptrCast(@alignCast(ptr - @sizeOf(usize)));
}

/// Build a Zig `Allocator` backed by one Python memory domain.
fn PythonMemAllocator(comptime domain: PyMemDomain) type {
    return struct {
        const vtable: Allocator.VTable = .{
            .alloc = alloc,
            .resize = resize,
            .remap = remap,
            .free = free,
        };

        const allocator: Allocator = .{
            .ptr = undefined,
            .vtable = &vtable,
        };

        fn alloc(
            _: *anyopaque,
            len: usize,
            alignment: mem.Alignment,
            ret_addr: usize,
        ) ?[*]u8 {
            _ = ret_addr;
            std.debug.assert(len > 0);

            if (alignment.compare(.lte, max_align)) {
                // Mirror std.heap.c_allocator: ensure small allocations are at
                // least max_align_t bytes so the backend guarantees alignment.
                const actual_len = @max(len, max_align_bytes);
                const ptr = domainAlloc(domain, actual_len) orelse return null;
                std.debug.assert(alignment.check(@intFromPtr(ptr)));
                return ptr;
            }

            // Over-align manually: store the raw pointer immediately before the
            // aligned pointer so free/remap can recover it.
            const extra = std.math.add(usize, @sizeOf(usize), alignment.toByteUnits() - 1) catch return null;
            const padded_len = std.math.add(usize, len, extra) catch return null;
            const unaligned = domainAlloc(domain, padded_len) orelse return null;
            const aligned_addr = alignment.forward(@intFromPtr(unaligned) + @sizeOf(usize));
            const aligned_ptr = unaligned + (aligned_addr - @intFromPtr(unaligned));
            alignedHeader(aligned_ptr).* = unaligned;
            std.debug.assert(alignment.check(@intFromPtr(aligned_ptr)));
            return aligned_ptr;
        }

        fn resize(
            _: *anyopaque,
            memory: []u8,
            alignment: mem.Alignment,
            new_len: usize,
            ret_addr: usize,
        ) bool {
            _ = alignment;
            _ = ret_addr;
            std.debug.assert(new_len > 0);
            // Shrinking never needs to move or touch the backend allocation.
            // Growing in place is not guaranteed by the Python realloc APIs,
            // so report false and let remap perform the relocation.
            return new_len <= memory.len;
        }

        fn remap(
            _: *anyopaque,
            memory: []u8,
            alignment: mem.Alignment,
            new_len: usize,
            ret_addr: usize,
        ) ?[*]u8 {
            _ = ret_addr;
            std.debug.assert(new_len > 0);
            if (new_len <= memory.len) return memory.ptr;

            if (alignment.compare(.lte, max_align)) {
                const actual_len = @max(new_len, max_align_bytes);
                const ptr = domainRealloc(domain, memory.ptr, actual_len) orelse return null;
                std.debug.assert(alignment.check(@intFromPtr(ptr)));
                return ptr;
            }

            const extra = std.math.add(usize, @sizeOf(usize), alignment.toByteUnits() - 1) catch return null;
            const padded_len = std.math.add(usize, new_len, extra) catch return null;
            const old_unaligned = alignedHeader(memory.ptr).*;
            const new_unaligned = domainAlloc(domain, padded_len) orelse return null;
            const aligned_addr = alignment.forward(@intFromPtr(new_unaligned) + @sizeOf(usize));
            const new_ptr = new_unaligned + (aligned_addr - @intFromPtr(new_unaligned));
            alignedHeader(new_ptr).* = new_unaligned;
            @memcpy(new_ptr[0..memory.len], memory.ptr[0..memory.len]);
            domainFree(domain, old_unaligned);
            return new_ptr;
        }

        fn free(
            _: *anyopaque,
            memory: []u8,
            alignment: mem.Alignment,
            ret_addr: usize,
        ) void {
            _ = ret_addr;
            if (alignment.compare(.lte, max_align)) {
                domainFree(domain, memory.ptr);
            } else {
                domainFree(domain, alignedHeader(memory.ptr).*);
            }
        }
    };
}

/// Zig allocator backed by `PyMem_Malloc`/`PyMem_Realloc`/`PyMem_Free`.
///
/// The GIL must be held while allocating, resizing, or freeing memory through
/// this allocator. Memory must only be freed through the same allocator.
pub const memAllocator: Allocator = PythonMemAllocator(.mem).allocator;

/// Zig allocator backed by `PyMem_RawMalloc`/`PyMem_RawRealloc`/`PyMem_RawFree`.
///
/// The raw domain is thread-safe and does not require the GIL, so it is safe
/// to use inside `Gil.Release` sections. Memory must only be freed through the
/// same allocator.
pub const rawAllocator: Allocator = PythonMemAllocator(.raw).allocator;

/// Zig allocator backed by `PyObject_Malloc`/`PyObject_Realloc`/`PyObject_Free`.
///
/// The GIL must be held while allocating, resizing, or freeing memory through
/// this allocator. Memory must only be freed through the same allocator.
pub const objAllocator: Allocator = PythonMemAllocator(.obj).allocator;

/// Return the Zig allocator for a Python memory domain.
pub fn domainAllocator(domain: PyMemDomain) Allocator {
    return switch (domain) {
        .raw => rawAllocator,
        .mem => memAllocator,
        .obj => objAllocator,
    };
}

/// True when Python headers were translated with `Py_LIMITED_API` (ABI3).
pub const limited_api = @hasDecl(c, "ALLOCONDA_ABI3");

/// Hex-encoded `Py_LIMITED_API` version (for example `0x030B0000`), or 0
/// when not building against the limited API.
pub const limited_api_version: u32 = if (@hasDecl(c, "ALLOCONDA_ABI3_MIN_VERSION"))
    @intCast(c.ALLOCONDA_ABI3_MIN_VERSION)
else
    0;

/// Return true when not building ABI3, or when the ABI3 minimum Python version
/// is at least `version` (encoded as `0xMMmm0000`).
pub fn limitedApiAtLeast(comptime version: u32) bool {
    if (!limited_api) return true;
    return limited_api_version >= version;
}

/// Read an object's reference count using the header's inline helper when
/// available, avoiding a dependency on a newer exported Py_REFCNT symbol.
pub fn refCount(obj: *c.PyObject) c.Py_ssize_t {
    if (comptime @hasDecl(c, "_Py_REFCNT")) {
        return c._Py_REFCNT(obj);
    }
    return c.Py_REFCNT(obj);
}

/// PyModuleDef_HEAD_INIT - initializer for PyModuleDef.m_base.
pub const py_module_def_head_init = mem.zeroes(c.PyModuleDef_Base);

/// PEP 489 multi-phase module APIs required by alloconda. PyModuleDef_Init,
/// PyModule_GetState, PyModuleDef_Slot, and Py_mod_exec are part of the stable
/// ABI since Python 3.5, so they are present on every supported target.
pub const has_module_def_init = @hasDecl(c, "PyModuleDef_Init");
pub const has_module_get_def = @hasDecl(c, "PyModule_GetDef");
pub const has_module_get_state = @hasDecl(c, "PyModule_GetState");
pub const has_module_exec_slot = @hasDecl(c, "Py_mod_exec") and @hasDecl(c, "PyModuleDef_Slot");

/// Py_mod_multiple_interpreters (Python 3.12+, limited API >= 3.12).
///
/// When the target headers expose the slot and its values, alloconda emits
/// the slot with `Py_MOD_PER_INTERPRETER_GIL_SUPPORTED` (see module.zig for
/// the per-interpreter GIL justification). Native Python 3.11 headers and
/// ABI3 builds with a minimum below 3.12 lack these declarations and omit
/// the slot.
pub const has_multiple_interpreters_slot = limitedApiAtLeast(0x030c0000) and
    @hasDecl(c, "Py_mod_multiple_interpreters") and
    @hasDecl(c, "Py_MOD_MULTIPLE_INTERPRETERS_SUPPORTED") and
    @hasDecl(c, "Py_MOD_PER_INTERPRETER_GIL_SUPPORTED");

/// Base object storage layout for types with __dict__ on Python <3.12 and
/// ABI3 builds.
pub const DefaultTypeStorage = extern struct {
    head: c.PyObject,
    dict: ?*c.PyObject,
};

pub const default_dict_offset: c.Py_ssize_t = @offsetOf(DefaultTypeStorage, "dict");

/// Convenience arena allocator backed by the CPython allocator.
pub inline fn arenaAllocator() ArenaAllocator {
    return .init(allocator);
}

/// Get a borrowed reference to Python None.
pub inline fn pyNone() *c.PyObject {
    if (comptime @hasDecl(c, "Py_GetConstantBorrowed") and @hasDecl(c, "Py_CONSTANT_NONE")) {
        return c.Py_GetConstantBorrowed(c.Py_CONSTANT_NONE);
    }
    if (comptime @hasDecl(c, "_Py_NoneStruct")) {
        return &c._Py_NoneStruct;
    }
    @compileError("Python headers missing Py_None");
}

/// Return an owned reference to Python None.
pub inline fn pyNoneOwned() *c.PyObject {
    const obj = pyNone();
    PyObject.incRef(obj);
    return obj;
}

/// Get a borrowed reference to Python NotImplemented.
pub inline fn pyNotImplemented() *c.PyObject {
    if (comptime @hasDecl(c, "Py_GetConstantBorrowed") and @hasDecl(c, "Py_CONSTANT_NOT_IMPLEMENTED")) {
        return c.Py_GetConstantBorrowed(c.Py_CONSTANT_NOT_IMPLEMENTED);
    }
    if (comptime @hasDecl(c, "_Py_NotImplementedStruct")) {
        return &c._Py_NotImplementedStruct;
    }
    @compileError("Python headers missing Py_NotImplemented");
}

/// Return an owned reference to Python NotImplemented.
pub inline fn pyNotImplementedOwned() *c.PyObject {
    const obj = pyNotImplemented();
    PyObject.incRef(obj);
    return obj;
}

/// Convert a comptime slice to a null-terminated string.
pub inline fn cstr(comptime s: []const u8) [:0]const u8 {
    return fmt.comptimePrint("{s}\x00", .{s});
}

/// Convert an optional sentinel-terminated slice to a C pointer.
pub inline fn cPtr(comptime value: ?[:0]const u8) [*c]const u8 {
    return if (value) |s| @ptrCast(s.ptr) else null;
}

/// `PY_VECTORCALL_ARGUMENTS_OFFSET` value for the target pointer size.
const vectorcall_arguments_offset: usize = @as(usize, 1) << (@bitSizeOf(usize) - 1);

/// C API analog: PyObject_* helpers.
pub const PyObject = struct {
    pub inline fn incRef(obj: *c.PyObject) void {
        c.Py_IncRef(obj);
    }

    pub inline fn decRef(obj: *c.PyObject) void {
        c.Py_DecRef(obj);
    }

    /// New reference.
    pub inline fn callNoArgs(obj: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyObject_CallNoArgs(obj));
    }

    /// New reference: call a method with a pre-existing Python name object and
    /// no positional arguments. `name` is borrowed and must be a Python `str`.
    ///
    /// Uses `PyObject_VectorcallMethod` (the implementation of
    /// `PyObject_CallMethodNoArgs`) when available in the target headers, and
    /// falls back to `PyObject_CallMethodObjArgs` for the Python 3.11 limited
    /// API. Neither path allocates a Python string for `name`.
    pub inline fn callMethodNoArgs(obj: *c.PyObject, name: *c.PyObject) !*c.PyObject {
        if (comptime @hasDecl(c, "PyObject_VectorcallMethod")) {
            var args = [1][*c]c.PyObject{obj};
            const nargsf = 1 | vectorcall_arguments_offset;
            return objectOrError(c.PyObject_VectorcallMethod(
                name,
                @ptrCast(&args),
                nargsf,
                null,
            ));
        }
        return objectOrError(c.PyObject_CallMethodObjArgs(
            @as([*c]c.PyObject, obj),
            @as([*c]c.PyObject, name),
            @as([*c]c.PyObject, null),
        ));
    }

    /// New reference: call a method with a pre-existing Python name object and
    /// one positional argument. `name` and `arg` are borrowed; `name` must be
    /// a Python `str`.
    ///
    /// Uses `PyObject_VectorcallMethod` (the implementation of
    /// `PyObject_CallMethodOneArg`) when available in the target headers, and
    /// falls back to `PyObject_CallMethodObjArgs` for the Python 3.11 limited
    /// API. Neither path allocates a Python string for `name`.
    pub inline fn callMethodOneArg(
        obj: *c.PyObject,
        name: *c.PyObject,
        arg: *c.PyObject,
    ) !*c.PyObject {
        if (comptime @hasDecl(c, "PyObject_VectorcallMethod")) {
            var args = [2][*c]c.PyObject{ obj, arg };
            const nargsf = 2 | vectorcall_arguments_offset;
            return objectOrError(c.PyObject_VectorcallMethod(
                name,
                @ptrCast(&args),
                nargsf,
                null,
            ));
        }
        return objectOrError(c.PyObject_CallMethodObjArgs(
            @as([*c]c.PyObject, obj),
            @as([*c]c.PyObject, name),
            @as([*c]c.PyObject, arg),
            @as([*c]c.PyObject, null),
        ));
    }

    /// New reference.
    pub inline fn callObject(obj: *c.PyObject, args: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyObject_CallObject(obj, args));
    }

    /// New reference: call `PyObject_Call` with a positional tuple and an
    /// optional keyword dictionary. Pass `null` for `kwargs` when there are no
    /// keyword arguments.
    pub inline fn call(
        obj: *c.PyObject,
        args: *c.PyObject,
        kwargs: ?*c.PyObject,
    ) !*c.PyObject {
        return objectOrError(c.PyObject_Call(obj, args, kwargs));
    }

    /// Return true if `obj` is an instance of `cls` or a subclass.
    ///
    /// Propagates `TypeError` for non-type arguments and errors raised by a
    /// custom `__instancecheck__` as `error.PythonError`.
    pub inline fn isInstance(obj: *c.PyObject, cls: *c.PyObject) !bool {
        const result = c.PyObject_IsInstance(obj, cls);
        if (result < 0) return error.PythonError;
        return result != 0;
    }

    /// New reference.
    pub inline fn getAttrString(obj: *c.PyObject, name: [:0]const u8) !*c.PyObject {
        return objectOrError(c.PyObject_GetAttrString(obj, @ptrCast(name.ptr)));
    }

    /// New reference: `PyObject_GetAttr` with a pre-existing attribute name
    /// object. `name` is borrowed and is not allocated or consumed.
    pub inline fn getAttr(obj: *c.PyObject, name: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyObject_GetAttr(obj, name));
    }

    pub inline fn setAttrString(obj: *c.PyObject, name: [:0]const u8, value: *c.PyObject) !void {
        return voidOrError(c.PyObject_SetAttrString(obj, @ptrCast(name.ptr), value));
    }

    /// New reference.
    pub inline fn genericGetAttr(obj: *c.PyObject, name: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyObject_GenericGetAttr(obj, name));
    }

    pub inline fn genericSetAttr(obj: *c.PyObject, name: *c.PyObject, value: ?*c.PyObject) !void {
        return voidOrError(c.PyObject_GenericSetAttr(obj, name, value));
    }

    pub inline fn isTrue(obj: *c.PyObject) !bool {
        const value = c.PyObject_IsTrue(obj);
        if (value < 0) return error.PythonError;
        return value != 0;
    }

    /// New reference.
    pub inline fn str(obj: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyObject_Str(obj));
    }

    /// New reference: call `PyObject_Repr`.
    pub inline fn repr(obj: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyObject_Repr(obj));
    }

    /// Compare two objects with a rich comparison operator (for example
    /// `c.Py_EQ`), returning the boolean result.
    pub inline fn richCompareBool(obj: *c.PyObject, other: *c.PyObject, op: c_int) !bool {
        const result = c.PyObject_RichCompareBool(obj, other, op);
        if (result < 0) return error.PythonError;
        return result != 0;
    }
};

/// C API analog: PyMem_* helpers.
pub const PyMem = struct {
    /// Allocates memory; caller must free with PyMem.free.
    pub inline fn alloc(size: usize) !*anyopaque {
        return c.PyMem_Malloc(size) orelse {
            _ = c.PyErr_NoMemory();
            return error.OutOfMemory;
        };
    }

    pub inline fn free(ptr: *anyopaque) void {
        c.PyMem_Free(ptr);
    }
};

/// C API analog: PyInterpreterState_* helpers.
///
/// `PyInterpreterState_Get` is part of the stable ABI since Python 3.9 and
/// `PyInterpreterState_GetDict` since Python 3.8; both are available for all
/// supported targets (Python 3.11+ and ABI3 >= 3.11).
pub const PyInterpreterState = struct {
    /// Borrowed pointer to the current interpreter state. Requires the GIL.
    ///
    /// CPython documents that this cannot fail or return null when an
    /// interpreter is active; the translated signature is optional, so callers
    /// still handle null defensively.
    pub inline fn get() ?*c.PyInterpreterState {
        return c.PyInterpreterState_Get();
    }

    /// Borrowed per-interpreter dictionary owned by `interp`, or null when
    /// unavailable. The caller must not decref the returned dictionary; values
    /// inserted with `PyDict_SetItemString` are owned by the interpreter and
    /// released when the interpreter state is cleared.
    pub inline fn getDict(interp: *c.PyInterpreterState) ?*c.PyObject {
        const raw = c.PyInterpreterState_GetDict(interp);
        if (raw == null) return null;
        return @ptrCast(raw);
    }
};

/// C API analog: PyModule_* helpers.
pub const PyModule = struct {
    /// Initialize a static module definition for PEP 489 multi-phase import.
    ///
    /// PyModuleDef_Init is idempotent for a given definition address; calling
    /// it from multiple interpreter initializations returns the same object.
    pub inline fn defInit(def: *c.PyModuleDef) !*c.PyObject {
        if (comptime !has_module_def_init) {
            @compileError("alloconda requires Python headers with PyModuleDef_Init (Python 3.5+)");
        }
        const raw = c.PyModuleDef_Init(def);
        if (raw == null) return error.PythonError;
        return @ptrCast(raw);
    }

    /// Return the module definition associated with a multi-phase module.
    pub inline fn getDef(obj: *c.PyObject) ?*c.PyModuleDef {
        if (comptime !has_module_get_def) return null;
        const def = c.PyModule_GetDef(obj);
        if (def == null) return null;
        return @ptrCast(def);
    }

    /// Return the raw per-module state pointer, or null when unavailable.
    pub inline fn getState(obj: *c.PyObject) ?*anyopaque {
        if (comptime !has_module_get_state) return null;
        return c.PyModule_GetState(obj);
    }

    /// New reference: create a module object without a static definition.
    pub inline fn new(name: [:0]const u8) !*c.PyObject {
        return objectOrError(c.PyModule_New(@ptrCast(name.ptr)));
    }

    /// Add functions from a static method table to an existing module.
    pub inline fn addFunctions(obj: *c.PyObject, methods: [*c]const c.PyMethodDef) !void {
        return voidOrError(c.PyModule_AddFunctions(obj, @constCast(methods)));
    }

    /// Borrowed module name from the `__name__` attribute.
    pub inline fn getName(obj: *c.PyObject) ![]const u8 {
        const name = c.PyModule_GetName(obj);
        if (name == null) return error.PythonError;
        return mem.span(name);
    }

    /// Borrowed module dictionary (`PyModule_GetDict`).
    pub inline fn getDict(obj: *c.PyObject) !*c.PyObject {
        const dict = c.PyModule_GetDict(obj);
        if (dict == null) return error.PythonError;
        return @ptrCast(dict);
    }

    /// Steals a reference to `value` on success.
    pub inline fn addObject(obj: *c.PyObject, name: [:0]const u8, value: *c.PyObject) !void {
        return voidOrError(c.PyModule_AddObject(obj, @ptrCast(name.ptr), value));
    }

    /// Adds a new reference to `value` without stealing the caller's reference.
    pub inline fn addObjectRef(obj: *c.PyObject, name: [:0]const u8, value: *c.PyObject) !void {
        return voidOrError(c.PyModule_AddObjectRef(obj, @ptrCast(name.ptr), value));
    }
};

fn moduleDefExposesSize() bool {
    return switch (@typeInfo(c.PyModuleDef)) {
        .@"struct" => @hasField(c.PyModuleDef, "m_size"),
        else => false,
    };
}

/// Validate that `module_obj` is a module with per-module state and return a
/// typed pointer to it.
///
/// Raises TypeError when the object is not a module, has no state, or its
/// definition state size does not match `@sizeOf(State)`. Matching the state
/// type name is compile-time only; callers must pass the module's state type.
pub fn moduleState(comptime State: type, module_obj: *c.PyObject) errors.PyError!*State {
    if (comptime @sizeOf(State) == 0) {
        @compileError("module state type must have non-zero size");
    }
    if (comptime @alignOf(State) > @alignOf(std.c.max_align_t)) {
        @compileError("module state type alignment exceeds max_align_t");
    }
    const raw = PyModule.getState(module_obj) orelse {
        if (errors.errorOccurred()) return error.PythonError;
        return errors.raise(.TypeError, "module has no alloconda module state");
    };
    if (comptime has_module_get_def and moduleDefExposesSize()) {
        if (PyModule.getDef(module_obj)) |def| {
            const size = def.m_size;
            if (size >= 0 and @as(usize, @intCast(size)) != @sizeOf(State)) {
                return errors.raise(.TypeError, "module state type does not match the module definition");
            }
        }
    }
    return @ptrCast(@alignCast(raw));
}

/// C API analog: PyType_* helpers.
pub const PyType = struct {
    /// New reference.
    pub inline fn fromSpec(spec: *c.PyType_Spec) !*c.PyObject {
        return objectOrError(c.PyType_FromSpec(spec));
    }

    /// New reference.
    pub inline fn genericNew(
        type_obj: ?*c.PyTypeObject,
        args: ?*c.PyObject,
        kwargs: ?*c.PyObject,
    ) !*c.PyObject {
        return objectOrError(c.PyType_GenericNew(type_obj, args, kwargs));
    }

    /// Borrowed type pointer.
    pub inline fn typePtr(obj: *c.PyObject) *c.PyTypeObject {
        return @ptrCast(c.Py_TYPE(obj));
    }

    /// Return true if obj is an instance of type_obj or a subtype.
    pub inline fn isSubtype(obj: *c.PyObject, type_obj: *c.PyTypeObject) bool {
        return c.PyType_IsSubtype(c.Py_TYPE(obj), type_obj) != 0;
    }

    /// Return true if obj is an instance of exactly type_obj.
    pub inline fn isExact(obj: *c.PyObject, type_obj: *c.PyTypeObject) bool {
        return c.Py_TYPE(obj) == type_obj;
    }
};

pub fn managedDictGcEnabled() bool {
    // Managed-dict GC helpers are not part of the stable ABI.
    if (comptime limited_api) return false;
    const has_visit = @hasDecl(c, "PyObject_VisitManagedDict") or @hasDecl(c, "_PyObject_VisitManagedDict");
    const has_clear = @hasDecl(c, "PyObject_ClearManagedDict") or @hasDecl(c, "_PyObject_ClearManagedDict");
    return has_visit and has_clear and @hasDecl(c, "PyObject_GC_Del");
}

/// Instance layout metadata for a class.
pub const ClassLayout = struct {
    /// Bytes before inline payload storage. Includes the inline dict pointer on
    /// Python <3.12 for dict-enabled classes and excludes it for no-dict
    /// classes.
    base_size: usize,
    /// Whether instances carry a Python instance dictionary.
    has_dict: bool,
};

/// Base instance size for a dict-enabled or no-dict class.
pub fn classBaseSizeFor(has_dict: bool) usize {
    if (comptime managedDictGcEnabled()) return @sizeOf(c.PyObject);
    if (has_dict) return @sizeOf(DefaultTypeStorage);
    return @sizeOf(c.PyObject);
}

pub fn classBaseSize() usize {
    return classBaseSizeFor(true);
}

/// Build the instance layout for a class.
pub fn classLayout(has_dict: bool) ClassLayout {
    return .{
        .base_size = classBaseSizeFor(has_dict),
        .has_dict = has_dict,
    };
}

/// Layout used by classes that keep the default instance dictionary.
pub const default_class_layout: ClassLayout = .{
    .base_size = classBaseSize(),
    .has_dict = true,
};

/// Offset from the start of an object to its inline payload storage for a layout.
pub fn payloadOffsetFor(alignment: usize, layout: ClassLayout) usize {
    return mem.alignForward(usize, layout.base_size, alignment);
}

/// Offset from the start of a default (dict-enabled) object to its inline payload storage.
pub fn payloadOffset(alignment: usize) usize {
    return payloadOffsetFor(alignment, default_class_layout);
}

/// Unchecked inline payload pointer for a known payload-class instance.
pub fn payloadPtrForLayout(comptime Payload: type, obj: *c.PyObject, comptime layout: ClassLayout) *Payload {
    const offset = comptime payloadOffsetFor(@alignOf(Payload), layout);
    const base_ptr: [*]u8 = @ptrCast(obj);
    return @ptrCast(@alignCast(base_ptr + offset));
}

/// Unchecked inline payload pointer for a default-layout payload-class instance.
pub fn payloadPtrFor(comptime Payload: type, obj: *c.PyObject) *Payload {
    return payloadPtrForLayout(Payload, obj, default_class_layout);
}

/// Checked inline payload pointer for a handler receiver.
///
/// Verifies the object's type basicsize covers the inline payload layout and
/// raises TypeError instead of reading out of bounds when a handler is
/// attached to the wrong class or a class without a payload.
pub fn checkedPayloadPtrWithLayout(
    comptime Payload: type,
    obj: *c.PyObject,
    comptime layout: ClassLayout,
) errors.PyError!*Payload {
    const offset = comptime payloadOffsetFor(@alignOf(Payload), layout);
    const required = offset + @sizeOf(Payload);
    const type_obj = PyType.typePtr(obj);
    var basicsize: c.Py_ssize_t = undefined;
    if (comptime limited_api) {
        // PyTypeObject is opaque under Py_LIMITED_API, but heap types expose
        // their basicsize through the __basicsize__ descriptor.
        const type_py_obj: *c.PyObject = @ptrCast(@alignCast(type_obj));
        const size_raw = c.PyObject_GetAttrString(type_py_obj, "__basicsize__");
        if (size_raw == null) return error.PythonError;
        const size_obj: *c.PyObject = @ptrCast(size_raw);
        defer PyObject.decRef(size_obj);
        basicsize = c.PyLong_AsSsize_t(size_obj);
        if (basicsize < 0) return error.PythonError;
    } else {
        basicsize = type_obj.tp_basicsize;
    }
    if (basicsize < 0 or @as(usize, @intCast(basicsize)) < required) {
        return errors.raiseFmt(
            .TypeError,
            "object is too small to hold inline payload {s}",
            .{@typeName(Payload)},
        );
    }
    return payloadPtrForLayout(Payload, obj, layout);
}

/// Checked inline payload pointer for a default-layout handler receiver.
pub fn checkedPayloadPtr(comptime Payload: type, obj: *c.PyObject) errors.PyError!*Payload {
    return checkedPayloadPtrWithLayout(Payload, obj, default_class_layout);
}

/// C API analog: PyObject_VisitManagedDict / PyObject_ClearManagedDict helpers.
pub const PyManagedDict = if (@hasDecl(c, "PyObject_VisitManagedDict"))
    struct {
        pub inline fn visit(obj: *c.PyObject, visitfn: VisitProc, arg: VisitArg) c_int {
            return c.PyObject_VisitManagedDict(obj, visitfn, arg);
        }

        pub inline fn clear(obj: *c.PyObject) void {
            c.PyObject_ClearManagedDict(obj);
        }
    }
else if (@hasDecl(c, "_PyObject_VisitManagedDict"))
    struct {
        pub inline fn visit(obj: *c.PyObject, visitfn: VisitProc, arg: VisitArg) c_int {
            return c._PyObject_VisitManagedDict(obj, visitfn, arg);
        }

        pub inline fn clear(obj: *c.PyObject) void {
            c._PyObject_ClearManagedDict(obj);
        }
    }
else
    struct {
        pub inline fn visit(_: *c.PyObject, _: VisitProc, _: VisitArg) c_int {
            return 0;
        }

        pub inline fn clear(_: *c.PyObject) void {}
    };

/// C API analog: PyObject_GC_* helpers.
pub const PyGc = struct {
    pub const del = c.PyObject_GC_Del;

    pub inline fn untrack(obj: *c.PyObject) void {
        c.PyObject_GC_UnTrack(obj);
    }
};

/// C API analog: PyErr_* helpers.
pub const PyErr = struct {
    pub inline fn clear() void {
        c.PyErr_Clear();
    }

    pub inline fn exceptionMatches(comptime kind: errors.Exception) bool {
        return c.PyErr_ExceptionMatches(errors.exceptionPtr(kind)) != 0;
    }

    pub inline fn writeUnraisable(obj: *c.PyObject) void {
        c.PyErr_WriteUnraisable(obj);
    }

    pub inline fn setInterrupt() void {
        c.PyErr_SetInterrupt();
    }
};

/// C API analog: PyImport_* helpers.
pub const PyImport = struct {
    /// New reference.
    pub inline fn importModule(name: [:0]const u8) !*c.PyObject {
        return objectOrError(c.PyImport_ImportModule(@ptrCast(name.ptr)));
    }

    /// Borrowed reference to `sys.modules`.
    pub inline fn getModuleDict() !*c.PyObject {
        const modules = c.PyImport_GetModuleDict();
        if (modules == null) return error.PythonError;
        return modules;
    }
};

/// C API analog: PyList_* helpers.
pub const PyList = struct {
    /// New reference.
    pub inline fn new(count: usize) !*c.PyObject {
        return objectOrError(c.PyList_New(@intCast(count)));
    }

    pub inline fn size(obj: *c.PyObject) !usize {
        return ssizeOrError(c.PyList_Size(obj));
    }

    /// Borrowed reference.
    pub inline fn getItem(obj: *c.PyObject, index: usize) !*c.PyObject {
        return objectOrError(c.PyList_GetItem(obj, @intCast(index)));
    }

    /// Steals a reference to `item`, including when it fails.
    pub inline fn setItem(obj: *c.PyObject, index: usize, item: *c.PyObject) !void {
        return voidOrError(c.PyList_SetItem(obj, @intCast(index), item));
    }

    /// Adds a new reference to `item` (does not steal).
    pub inline fn append(obj: *c.PyObject, item: *c.PyObject) !void {
        return voidOrError(c.PyList_Append(obj, item));
    }

    /// Inserts a new reference to `item` (does not steal).
    pub inline fn insert(obj: *c.PyObject, index: usize, item: *c.PyObject) !void {
        return voidOrError(c.PyList_Insert(obj, @intCast(index), item));
    }
};

/// C API analog: PyTuple_* helpers.
pub const PyTuple = struct {
    /// New reference.
    pub inline fn new(count: usize) !*c.PyObject {
        return objectOrError(c.PyTuple_New(@intCast(count)));
    }

    pub inline fn size(obj: *c.PyObject) !usize {
        return ssizeOrError(c.PyTuple_Size(obj));
    }

    /// Borrowed reference.
    pub inline fn getItem(obj: *c.PyObject, index: usize) !*c.PyObject {
        return objectOrError(c.PyTuple_GetItem(obj, @intCast(index)));
    }

    /// Steals a reference to `item`, including when it fails.
    pub inline fn setItem(obj: *c.PyObject, index: usize, item: *c.PyObject) !void {
        return voidOrError(c.PyTuple_SetItem(obj, @intCast(index), item));
    }
};

/// C API analog: PySequence_* helpers.
pub const PySequence = struct {
    /// New reference: returns a list or tuple containing the items of `obj`.
    ///
    /// Lists and tuples are returned as-is with an incremented reference;
    /// other iterables are converted to a new list. Raises TypeError with
    /// `message` when `obj` cannot be iterated.
    pub inline fn fast(obj: *c.PyObject, message: [:0]const u8) !*c.PyObject {
        return objectOrError(c.PySequence_Fast(obj, @ptrCast(message.ptr)));
    }

    pub inline fn size(obj: *c.PyObject) !usize {
        return ssizeOrError(c.PySequence_Size(obj));
    }

    /// New reference.
    pub inline fn getItem(obj: *c.PyObject, index: usize) !*c.PyObject {
        return objectOrError(c.PySequence_GetItem(obj, @intCast(index)));
    }
};

/// C API analog: PyIter_* helpers.
pub const PyIter = struct {
    /// Whether `PyIter_Send` yielded a value (`PYGEN_NEXT`) or returned one
    /// (`PYGEN_RETURN`).
    pub const SendKind = enum {
        yielded,
        returned,
    };

    /// Result of `PyIter_Send` / `PyIter.send`.
    ///
    /// `value` is a new reference owned by the caller for both kinds.
    pub const SendResult = struct {
        kind: SendKind,
        value: *c.PyObject,
    };

    /// New reference: call `PyObject_GetIter`.
    pub inline fn iter(obj: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyObject_GetIter(obj));
    }

    /// New reference, or null at exhaustion.
    ///
    /// `PyIter_Next` returns null both at exhaustion and on error. A pending
    /// Python exception is reraised; otherwise null means the iterator is
    /// exhausted.
    pub inline fn next(iter_obj: *c.PyObject) !?*c.PyObject {
        const item = c.PyIter_Next(iter_obj);
        if (item == null) {
            try errors.reraise();
            return null;
        }
        return item;
    }

    /// Step a generator, coroutine, async generator, or iterator with
    /// `PyIter_Send`, sending `value` (borrowed) and returning the yielded or
    /// returned value as a new reference.
    ///
    /// Python exceptions are propagated as `error.PythonError`; the result
    /// out-parameter is a new reference owned by the caller on success.
    /// `value` is never consumed.
    pub inline fn send(iter_obj: *c.PyObject, value: *c.PyObject) !SendResult {
        if (comptime !@hasDecl(c, "PyIter_Send")) {
            @compileError("alloconda requires Python headers with PyIter_Send");
        }
        var raw_result: [*c]c.PyObject = null;
        const raw_code = c.PyIter_Send(iter_obj, value, &raw_result);
        if (raw_code == c.PYGEN_ERROR) {
            if (raw_result != null) c.Py_DecRef(raw_result);
            try errors.reraise();
            return errors.raise(.RuntimeError, "PyIter_Send failed without an exception");
        }
        const out = raw_result orelse {
            return errors.raise(.RuntimeError, "PyIter_Send returned a null result");
        };
        if (raw_code == c.PYGEN_NEXT) {
            return .{ .kind = .yielded, .value = @ptrCast(out) };
        }
        if (raw_code == c.PYGEN_RETURN) {
            return .{ .kind = .returned, .value = @ptrCast(out) };
        }
        c.Py_DecRef(out);
        return errors.raise(.RuntimeError, "PyIter_Send returned an unknown result code");
    }
};

/// C API analog: PyMapping_* helpers.
pub const PyMapping = struct {
    /// New reference: call `PyMapping_Items`.
    pub inline fn items(obj: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyMapping_Items(obj));
    }
};

/// C API analog: PySet_* / PyFrozenSet_* helpers.
pub const PySet = struct {
    /// New reference. Pass null to create an empty set.
    pub inline fn new(iterable: ?*c.PyObject) !*c.PyObject {
        return objectOrError(c.PySet_New(iterable));
    }

    /// New reference. Pass null to create an empty frozenset.
    pub inline fn frozenNew(iterable: ?*c.PyObject) !*c.PyObject {
        return objectOrError(c.PyFrozenSet_New(iterable));
    }

    pub inline fn size(obj: *c.PyObject) !usize {
        return ssizeOrError(c.PySet_Size(obj));
    }

    pub inline fn contains(obj: *c.PyObject, key: *c.PyObject) !bool {
        const result = c.PySet_Contains(obj, key);
        if (result < 0) return error.PythonError;
        return result != 0;
    }

    pub inline fn add(obj: *c.PyObject, key: *c.PyObject) !void {
        return voidOrError(c.PySet_Add(obj, key));
    }

    pub inline fn discard(obj: *c.PyObject, key: *c.PyObject) !void {
        const result = c.PySet_Discard(obj, key);
        if (result < 0) return error.PythonError;
    }

    pub inline fn clear(obj: *c.PyObject) !void {
        return voidOrError(c.PySet_Clear(obj));
    }
};

/// C API analog: PyByteArray_* helpers.
pub const PyByteArray = struct {
    /// New reference.
    pub inline fn fromSlice(data: []const u8) !*c.PyObject {
        const raw: [*c]const u8 = if (data.len == 0) null else @ptrCast(data.ptr);
        return objectOrError(c.PyByteArray_FromStringAndSize(raw, @intCast(data.len)));
    }

    /// New reference: copy the contents of a bytes-like object.
    pub inline fn fromObject(obj: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyByteArray_FromObject(obj));
    }

    pub inline fn size(obj: *c.PyObject) !usize {
        return ssizeOrError(c.PyByteArray_Size(obj));
    }

    /// Borrow the mutable internal buffer (valid until the bytearray resizes).
    pub inline fn asString(obj: *c.PyObject) ![*]u8 {
        const raw = c.PyByteArray_AsString(obj);
        if (raw == null) return error.PythonError;
        return @ptrCast(raw);
    }

    pub inline fn resize(obj: *c.PyObject, new_len: usize) !void {
        const size_value: c.Py_ssize_t = std.math.cast(c.Py_ssize_t, new_len) orelse
            return errors.raise(.OverflowError, "bytearray size out of range");
        return voidOrError(c.PyByteArray_Resize(obj, size_value));
    }
};

/// C API analog: PyDict_* helpers.
pub const PyDict = struct {
    /// New reference.
    pub inline fn new() !*c.PyObject {
        return objectOrError(c.PyDict_New());
    }

    pub inline fn size(obj: *c.PyObject) !usize {
        return ssizeOrError(c.PyDict_Size(obj));
    }

    /// Borrowed reference or null.
    pub inline fn getItemWithError(obj: *c.PyObject, key: *c.PyObject) !?*c.PyObject {
        const item = c.PyDict_GetItemWithError(obj, key);
        if (item == null) {
            try errors.reraise();
            return null;
        }
        return item;
    }

    /// Borrowed reference or null for a string key.
    ///
    /// `PyDict_GetItemString` suppresses errors and returns null when the key
    /// is missing; callers must not decref the result.
    pub inline fn getItemString(obj: *c.PyObject, key: [:0]const u8) ?*c.PyObject {
        const raw = c.PyDict_GetItemString(obj, @ptrCast(key.ptr));
        if (raw == null) return null;
        return @ptrCast(raw);
    }

    /// Does not steal references.
    pub inline fn setItem(obj: *c.PyObject, key: *c.PyObject, value: *c.PyObject) !void {
        return voidOrError(c.PyDict_SetItem(obj, key, value));
    }

    /// Does not steal references.
    pub inline fn setItemString(obj: *c.PyObject, key: [:0]const u8, value: *c.PyObject) !void {
        return voidOrError(c.PyDict_SetItemString(obj, @ptrCast(key.ptr), value));
    }

    /// Borrowed key/value pairs.
    pub inline fn next(
        obj: *c.PyObject,
        pos: *c.Py_ssize_t,
    ) ?struct { key: *c.PyObject, value: *c.PyObject } {
        var key: ?*c.PyObject = null;
        var value: ?*c.PyObject = null;
        if (c.PyDict_Next(obj, pos, &key, &value) == 0) return null;
        return .{ .key = key.?, .value = value.? };
    }
};

/// C API analog: PyBytes_* helpers.
pub const PyBytes = struct {
    /// Create a new bytes object by copying slice data.
    pub inline fn fromSlice(data: []const u8) !*c.PyObject {
        return objectOrError(c.PyBytes_FromStringAndSize(data.ptr, @intCast(data.len)));
    }

    pub inline fn size(obj: *c.PyObject) !usize {
        return ssizeOrError(c.PyBytes_Size(obj));
    }

    /// Borrowed view into the bytes object's storage.
    pub inline fn slice(obj: *c.PyObject) ![]const u8 {
        var byte_len: c.Py_ssize_t = 0;
        var raw: [*c]u8 = null;
        try voidOrError(c.PyBytes_AsStringAndSize(obj, &raw, &byte_len));
        const ptr: [*]const u8 = @ptrCast(raw);
        return ptr[0..@intCast(byte_len)];
    }
};

/// C API analog: PyUnicode_* helpers.
pub const PyUnicode = struct {
    /// Create a new unicode object by copying slice data.
    pub inline fn fromSlice(data: []const u8) !*c.PyObject {
        return objectOrError(c.PyUnicode_FromStringAndSize(data.ptr, @intCast(data.len)));
    }

    /// Return a new reference to the interned copy of `name`
    /// (`PyUnicode_InternFromString`). Requires the GIL.
    pub inline fn internFromString(name: [:0]const u8) !*c.PyObject {
        return objectOrError(c.PyUnicode_InternFromString(@ptrCast(name.ptr)));
    }

    /// Borrowed view into the unicode object's UTF-8 cache.
    pub inline fn slice(obj: *c.PyObject) ![]const u8 {
        var len: c.Py_ssize_t = 0;
        const raw = c.PyUnicode_AsUTF8AndSize(obj, &len);
        if (raw == null) return error.PythonError;
        const ptr: [*]const u8 = @ptrCast(raw);
        return ptr[0..@intCast(len)];
    }
};

/// C API analog: PyObject_GetBuffer / PyBuffer_Release helpers.
pub const PyBuffer = struct {
    /// Returns a view that must be released with PyBuffer.release.
    pub inline fn get(obj: *c.PyObject, flags: c_int) !c.Py_buffer {
        var view: c.Py_buffer = undefined;
        try voidOrError(c.PyObject_GetBuffer(obj, &view, flags));
        return view;
    }

    /// Release a view returned by PyBuffer.get.
    pub inline fn release(view: *c.Py_buffer) void {
        c.PyBuffer_Release(view);
    }
};

/// C API analog: PyMemoryView_* helpers.
pub const PyMemoryView = struct {
    pub inline fn fromMemory(ptr: [*]u8, len: usize, flags: c_int) !*c.PyObject {
        return objectOrError(c.PyMemoryView_FromMemory(@ptrCast(ptr), @intCast(len), flags));
    }

    pub inline fn fromBuffer(view: *c.Py_buffer) !*c.PyObject {
        return objectOrError(c.PyMemoryView_FromBuffer(view));
    }

    pub inline fn fromObject(obj: *c.PyObject) !*c.PyObject {
        return objectOrError(c.PyMemoryView_FromObject(obj));
    }
};

/// Result of extracting a Python `int` as `i64` with overflow reporting.
///
/// `overflow` is 0 when `value` fits in `i64`, positive when the Python int is
/// greater than `std.math.maxInt(i64)`, and negative when it is less than
/// `std.math.minInt(i64)`. On overflow `value` is -1 and no Python exception
/// is set.
pub const LongOverflow = struct {
    value: i64,
    overflow: c_int,
};

/// C API analog: PyLong_* helpers.
pub const PyLong = struct {
    pub inline fn asLongLong(obj: *c.PyObject) !i64 {
        const value = c.PyLong_AsLongLong(obj);
        try errors.reraise();
        return value;
    }

    pub inline fn asUnsignedLongLong(obj: *c.PyObject) !u64 {
        const value = c.PyLong_AsUnsignedLongLong(obj);
        try errors.reraise();
        return @intCast(value);
    }

    pub inline fn asLongLongAndOverflow(obj: *c.PyObject) !LongOverflow {
        var overflow: c_int = 0;
        const value = c.PyLong_AsLongLongAndOverflow(obj, &overflow);
        try errors.reraise();
        return .{ .value = value, .overflow = overflow };
    }

    pub inline fn asUnsignedLongLongMask(obj: *c.PyObject) !u64 {
        const value = c.PyLong_AsUnsignedLongLongMask(obj);
        try errors.reraise();
        return @intCast(value);
    }

    /// New reference.
    pub inline fn fromLongLong(value: i64) !*c.PyObject {
        return objectOrError(c.PyLong_FromLongLong(@intCast(value)));
    }

    /// New reference.
    pub inline fn fromUnsignedLongLong(value: u64) !*c.PyObject {
        return objectOrError(c.PyLong_FromUnsignedLongLong(@intCast(value)));
    }

    /// New reference.
    pub inline fn fromString(text: [:0]const u8) !*c.PyObject {
        return objectOrError(c.PyLong_FromString(@ptrCast(text.ptr), null, 10));
    }
};

/// C API analog: PyFloat_* helpers.
pub const PyFloat = struct {
    pub inline fn asDouble(obj: *c.PyObject) !f64 {
        const value = c.PyFloat_AsDouble(obj);
        try errors.reraise();
        return value;
    }

    /// New reference.
    pub inline fn fromDouble(value: f64) !*c.PyObject {
        return objectOrError(c.PyFloat_FromDouble(value));
    }
};

/// C API analog: PyBool_* helpers.
pub const PyBool = struct {
    /// New reference.
    pub inline fn fromBool(value: bool) !*c.PyObject {
        return objectOrError(c.PyBool_FromLong(@intFromBool(value)));
    }
};

inline fn objectOrError(v: ?*c.PyObject) !*c.PyObject {
    return v orelse error.PythonError;
}

inline fn voidOrError(v: c.Py_ssize_t) !void {
    if (v != 0) return error.PythonError;
}

inline fn ssizeOrError(v: c.Py_ssize_t) !usize {
    if (v < 0) return error.PythonError;
    return @intCast(v);
}

test "send callback aliases fall back when limited-API typedefs are missing" {
    const FakeLimited = struct {
        pub const PyObject = extern struct { _unused: u8 };
        pub const PySendResult = c_int;
    };
    const Expected = ?*const fn (
        [*c]FakeLimited.PyObject,
        [*c]FakeLimited.PyObject,
        [*c][*c]FakeLimited.PyObject,
    ) callconv(.c) c_int;
    try std.testing.expect(SendFuncType(FakeLimited) == Expected);

    const FakeFull = struct {
        pub const PyObject = extern struct { _unused: u8 };
        pub const PySendResult = c_int;
        pub const sendfunc = Expected;
    };
    try std.testing.expect(SendFuncType(FakeFull) == Expected);
}

test "buffer callback aliases fall back when limited-API typedefs are missing" {
    const FakeLimited = struct {
        pub const PyObject = extern struct { _unused: u8 };
        pub const Py_buffer = extern struct { buf: ?*anyopaque };
    };
    const ExpectedGet = ?*const fn (
        [*c]FakeLimited.PyObject,
        [*c]FakeLimited.Py_buffer,
        c_int,
    ) callconv(.c) c_int;
    const ExpectedRelease = ?*const fn (
        [*c]FakeLimited.PyObject,
        [*c]FakeLimited.Py_buffer,
    ) callconv(.c) void;
    try std.testing.expect(GetBufferProcType(FakeLimited) == ExpectedGet);
    try std.testing.expect(ReleaseBufferProcType(FakeLimited) == ExpectedRelease);

    const FakeFull = struct {
        pub const PyObject = extern struct { _unused: u8 };
        pub const Py_buffer = extern struct { buf: ?*anyopaque };
        pub const getbufferproc = ExpectedGet;
        pub const releasebufferproc = ExpectedRelease;
    };
    try std.testing.expect(GetBufferProcType(FakeFull) == ExpectedGet);
    try std.testing.expect(ReleaseBufferProcType(FakeFull) == ExpectedRelease);
}
