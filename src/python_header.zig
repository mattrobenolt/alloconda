//! Synthetic Python header rendered for translate-c.
//!
//! The header is only consumed by translate-c (Aro), never by a C compiler.
//! It configures `Python.h` for the target Python version and works around
//! frontend limitations in Aro.

const std = @import("std");
const mem = std.mem;

pub const default_abi3_min_version = "3.11";

pub const Options = struct {
    abi3: bool = false,
    abi3_min_version: []const u8 = default_abi3_min_version,
};

// CPython 3.13+ includes `cpython/pyatomic.h`, which defaults to
// `pyatomic_std.h` (C11 `_Atomic`) unless it detects GCC >= 4.8 or a clang
// advertising `__has_builtin(__atomic_load)`. Translate-c's Aro frontend
// emulates clang for Darwin targets with a GCC 4.2.1 version and does not
// define `__clang__`, so it falls back to `pyatomic_std.h`. Aro cannot
// lower casts involving `_Atomic(void*)` in those helpers and panics in
// `childType`/`castToPointer`. Real GCC and clang builds already use
// `pyatomic_gcc.h`; selecting it explicitly keeps translation aligned with
// them and avoids the unsupported C11 atomic representation. Older Python
// headers ignore the macro, and ABI3 builds skip the private `cpython/`
// headers via `Py_LIMITED_API`. Windows targets are unsupported and keep
// their existing atomics path.
const gcc_builtin_atomics_define = "#define _Py_USE_GCC_BUILTIN_ATOMICS 1\n";

/// Render the synthetic C header fed to translate-c.
///
/// The returned buffer is owned by `allocator`.
pub fn render(
    allocator: mem.Allocator,
    target_os: std.Target.Os.Tag,
    options: Options,
) []const u8 {
    const atomics_define = if (target_os == .windows) "" else gcc_builtin_atomics_define;
    if (!options.abi3) {
        return allocator.print(
            "{s}" ++ "#define PY_SSIZE_T_CLEAN\n#include <Python.h>\n",
            .{atomics_define},
        ) catch @panic("OOM");
    }
    const min_version = parseLimitedApiVersion(options.abi3_min_version);
    return allocator.print(
        "{s}" ++
            "#define PY_SSIZE_T_CLEAN\n" ++
            "#define Py_LIMITED_API 0x{X:0>8}\n" ++
            "#define ALLOCONDA_ABI3 1\n" ++
            "#define ALLOCONDA_ABI3_MIN_VERSION 0x{X:0>8}\n" ++
            "#include <Python.h>\n",
        .{ atomics_define, min_version, min_version },
    ) catch @panic("OOM");
}

fn parseLimitedApiVersion(version: []const u8) u32 {
    if (mem.startsWith(u8, version, "0x") or mem.startsWith(u8, version, "0X")) {
        return std.fmt.parseInt(u32, version[2..], 16) catch
            std.debug.panic("alloconda: invalid ABI3 version '{s}'", .{version});
    }
    const first_dot = mem.findScalar(u8, version, '.') orelse
        std.debug.panic("alloconda: ABI3 version must be 'major.minor', got '{s}'", .{version});
    const major = std.fmt.parseInt(u32, version[0..first_dot], 10) catch
        std.debug.panic("alloconda: invalid ABI3 version '{s}'", .{version});
    const rest = version[first_dot + 1 ..];
    const minor_end = mem.findScalar(u8, rest, '.') orelse rest.len;
    const minor = std.fmt.parseInt(u32, rest[0..minor_end], 10) catch
        std.debug.panic("alloconda: invalid ABI3 version '{s}'", .{version});
    if (major != 3) {
        std.debug.panic("alloconda: ABI3 only supports Python 3, got '{s}'", .{version});
    }
    if (minor < 11) {
        std.debug.panic("alloconda: ABI3 requires Python 3.11 or newer, got '{s}'", .{version});
    }
    return (major << 24) | (minor << 16);
}

test "non-abi3 header defines GCC builtin atomics before Python.h" {
    const header = render(std.testing.allocator, .macos, .{});
    defer std.testing.allocator.free(header);
    try std.testing.expectEqualStrings(
        "#define _Py_USE_GCC_BUILTIN_ATOMICS 1\n" ++
            "#define PY_SSIZE_T_CLEAN\n" ++
            "#include <Python.h>\n",
        header,
    );
}

test "Linux header also selects GCC builtin atomics" {
    const header = render(std.testing.allocator, .linux, .{});
    defer std.testing.allocator.free(header);
    try std.testing.expect(mem.find(u8, header, "#define _Py_USE_GCC_BUILTIN_ATOMICS 1\n") != null);
}

test "Windows header leaves atomics selection to translate-c" {
    const header = render(std.testing.allocator, .windows, .{});
    defer std.testing.allocator.free(header);
    try std.testing.expectEqualStrings(
        "#define PY_SSIZE_T_CLEAN\n#include <Python.h>\n",
        header,
    );
}

test "abi3 header keeps limited API and selects GCC builtin atomics" {
    const header = render(std.testing.allocator, .macos, .{
        .abi3 = true,
        .abi3_min_version = "3.12",
    });
    defer std.testing.allocator.free(header);
    try std.testing.expectEqualStrings(
        "#define _Py_USE_GCC_BUILTIN_ATOMICS 1\n" ++
            "#define PY_SSIZE_T_CLEAN\n" ++
            "#define Py_LIMITED_API 0x030C0000\n" ++
            "#define ALLOCONDA_ABI3 1\n" ++
            "#define ALLOCONDA_ABI3_MIN_VERSION 0x030C0000\n" ++
            "#include <Python.h>\n",
        header,
    );
}
