const std = @import("std");

const user = @import("user");

// Build helper shared library loaded by the stub generation build step. The
// stub text is generated from comptime metadata but allocated at runtime; the
// library intentionally has undefined Python C API symbols (resolved lazily
// when loaded from Python) just like the extension library itself.
export fn allocondaGenerateStub(out_len: *usize) ?[*]u8 {
    const allocator = std.heap.c_allocator;
    const stub = user.MODULE.stub(allocator) catch {
        out_len.* = 0;
        return null;
    };
    out_len.* = stub.len;
    return stub.ptr;
}

export fn allocondaFreeStub(ptr: ?[*]u8, len: usize) void {
    if (ptr) |p| {
        std.heap.c_allocator.free(p[0..len]);
    }
}
