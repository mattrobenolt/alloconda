const std = @import("std");
const Optimize = std.lang.Optimize;

const Translator = @import("translate_c").Translator;

const python_header = @import("src/python_header.zig");

/// The alloconda package's own builder. Saved during `build` so helpers called
/// from a consumer's build script can resolve alloconda's transitive
/// dependencies.
var package_builder: ?*std.Build = null;

var module_name_options: ?*std.Build.Step.Options = null;
var module_name_value: ?[]const u8 = null;

fn allocondaBuildOptions(b: *std.Build) *std.Build.Step.Options {
    if (module_name_options) |options| return options;
    const options = b.addOptions();
    module_name_options = options;
    return options;
}

fn ensureAllocondaOptions(b: *std.Build, mod: *std.Build.Module) *std.Build.Step.Options {
    const options = allocondaBuildOptions(b);
    if (mod.import_table.get("alloconda_build_options") == null) {
        mod.addOptions("alloconda_build_options", options);
    }
    return options;
}

fn setModuleNameOption(options: *std.Build.Step.Options, name: []const u8) void {
    if (module_name_value) |value| {
        if (!std.mem.eql(u8, value, name)) {
            @panic(
                "alloconda: module name already set; " ++
                    "multiple addPythonLibrary calls need distinct alloconda modules",
            );
        }
        return;
    }
    module_name_value = name;
    options.addOption([]const u8, "module_name", name);
}

const default_abi3_min_version = python_header.default_abi3_min_version;

fn pythonHeader(b: *std.Build, target: std.Build.ResolvedTarget, options: Options) []const u8 {
    return python_header.render(b.allocator, target.result.os.tag, .{
        .abi3 = options.abi3,
        .abi3_min_version = options.abi3_min_version,
    });
}

/// Translate the Python headers for `target` into a Zig module named
/// `python_c`. The translate-c tool itself always builds for the host.
fn createPythonModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: Optimize,
    python: Options,
) *std.Build.Module {
    const builder = package_builder orelse @panic(
        "alloconda: addPythonLibrary requires the alloconda dependency to be resolved first",
    );
    const translate_c = builder.dependency("translate_c", .{});
    const header = b.addWriteFiles().add("python.h", pythonHeader(b, target, python));
    const translator: Translator = .init(translate_c, .{
        .name = "python_c",
        .c_source_file = header,
        .target = target,
        .optimize = optimize,
    });
    translator.addSystemIncludePath(python.include_path);
    return translator.mod;
}

fn pythonModule(b: *std.Build, mod: *std.Build.Module, python: Options) void {
    const target = mod.resolved_target orelse b.graph.host;
    const optimize = mod.optimize orelse .debug;
    if (mod.import_table.get("python_c") == null) {
        mod.addImport("python_c", createPythonModule(b, target, optimize, python));
    }
}

// Minimal reproduction of CPython 3.13+ `cpython/pyatomic.h` selection. Without
// `_Py_USE_GCC_BUILTIN_ATOMICS`, Darwin translation falls into the C11 `_Atomic`
// branch that panics in Aro's `childType`/`castToPointer`.
const pyatomic_fixture_header =
    \\#include <stdatomic.h>
    \\typedef int alloconda_fixture_probe_marker;
    \\#if !defined(_Py_USE_GCC_BUILTIN_ATOMICS)
    \\#  if defined(__GNUC__) && (__GNUC__ > 4 || (__GNUC__ == 4 && __GNUC_MINOR__ >= 8))
    \\#    define _Py_USE_GCC_BUILTIN_ATOMICS 1
    \\#  elif defined(__clang__)
    \\#    if __has_builtin(__atomic_load)
    \\#      define _Py_USE_GCC_BUILTIN_ATOMICS 1
    \\#    endif
    \\#  endif
    \\#endif
    \\#if _Py_USE_GCC_BUILTIN_ATOMICS
    \\static inline void *_Py_atomic_load_ptr_acquire(const void *obj) {
    \\  return (void *)__atomic_load_n((void *const *)obj, __ATOMIC_ACQUIRE);
    \\}
    \\#else
    \\static inline void *_Py_atomic_load_ptr_acquire(const void *obj) {
    \\  return atomic_load_explicit((const _Atomic(void *)*)obj, memory_order_acquire);
    \\}
    \\#endif
;

const pyatomic_fixture_probe =
    \\const c = @import("python_c");
    \\export fn allocondaFixtureProbe() c.alloconda_fixture_probe_marker {
    \\    return 0;
    \\}
;

/// Compile a Darwin-target probe importing a fixture `Python.h` to ensure
/// header rendering never selects the Aro-incompatible C11 atomic path.
fn addPythonHeaderTranslationTest(b: *std.Build, test_step: *std.Build.Step, optimize: Optimize) void {
    const files = b.addWriteFiles();
    const fixture = files.add("fixture/Python.h", pyatomic_fixture_header);
    const probe_source = files.add("probe.zig", pyatomic_fixture_probe);
    const darwin_target = b.resolveTargetQuery(.{
        .cpu_arch = .aarch64,
        .os_tag = .macos,
    });
    const python_c = createPythonModule(b, darwin_target, optimize, .{
        .include_path = fixture.dirname(),
    });
    const probe_module = b.createModule(.{
        .root_source_file = probe_source,
        .target = darwin_target,
        .optimize = optimize,
    });
    probe_module.addImport("python_c", python_c);
    const probe = b.addObject(.{
        .name = "python-header-probe",
        .root_module = probe_module,
    });
    test_step.dependOn(&probe.step);
}

pub fn build(b: *std.Build) void {
    package_builder = b;
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.addModule("alloconda", .{
        .root_source_file = b.path("src/root.zig"),
        .target = target,
        .optimize = optimize,
        .strip = optimize != .debug,
        .link_libc = true,
    });
    _ = ensureAllocondaOptions(b, mod);

    // A consumer build wires the Python headers in `addPythonLibrary`. The
    // root build needs them for the module tests.
    if (b.dep_prefix.len == 0) {
        const python = pythonOptions(b, .{});
        pythonModule(b, mod, python);
    }

    const mod_tests = b.addTest(.{ .root_module = mod });
    const run_mod_tests = b.addRunArtifact(mod_tests);

    const python_header_tests = b.addTest(.{
        .root_module = b.createModule(.{
            .root_source_file = b.path("src/python_header.zig"),
            .target = b.graph.host,
            .optimize = optimize,
        }),
    });
    const run_python_header_tests = b.addRunArtifact(python_header_tests);

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
    test_step.dependOn(&run_python_header_tests.step);
    addPythonHeaderTranslationTest(b, test_step, optimize);
}

pub const Options = struct {
    include_path: std.Build.LazyPath,
    abi3: bool = false,
    abi3_min_version: []const u8 = default_abi3_min_version,
};

pub const LibraryOptions = struct {
    name: []const u8,
    root_module: *std.Build.Module,
    python: ?Options = null,
    /// Generate a `.pyi` type stub and install it next to the library.
    stub: bool = true,
};

const stub_loader_script =
    \\import ctypes, sys
    \\lib = ctypes.CDLL(sys.argv[1])
    \\lib.allocondaGenerateStub.argtypes = [ctypes.POINTER(ctypes.c_size_t)]
    \\lib.allocondaGenerateStub.restype = ctypes.c_void_p
    \\lib.allocondaFreeStub.argtypes = [ctypes.c_void_p, ctypes.c_size_t]
    \\length = ctypes.c_size_t(0)
    \\pointer = lib.allocondaGenerateStub(ctypes.byref(length))
    \\if not pointer:
    \\    raise SystemExit("alloconda: failed to generate stub")
    \\data = ctypes.string_at(pointer, length.value)
    \\lib.allocondaFreeStub(pointer, length.value)
    \\with open(sys.argv[2], "wb") as output:
    \\    output.write(data)
;

/// Clone a module graph for host-side stub generation using an unoptimized,
/// unstripped build. Reusing the user's optimized/stripped modules in a mixed
/// debug compilation can crash the Zig 0.17 compiler.
/// Resolve Python include headers for the interpreter that loads the stub
/// generator helper (the host `python3` or `$PYTHON`), independent of any
/// target Python headers used to compile the extension itself.
fn resolveHostPythonInclude(b: *std.Build) ?[]const u8 {
    const python_exe = b.graph.environ_map.get("PYTHON") orelse "python3";
    if (queryPythonInclude(b, &.{
        python_exe,
        "-c",
        "import sysconfig; print(sysconfig.get_path('include'))",
    })) |path| {
        if (pythonIncludeDirExists(b, path)) {
            poisonPythonIncludeCache(b);
            return path;
        }
    }
    const fallback = resolvePythonInclude(b) orelse return null;
    poisonPythonIncludeCache(b);
    return fallback;
}

fn cloneModuleForHostDebug(
    b: *std.Build,
    source: *std.Build.Module,
    memo: *std.AutoHashMapUnmanaged(*std.Build.Module, *std.Build.Module),
    host_python_c: *std.Build.Module,
) *std.Build.Module {
    if (memo.get(source)) |existing| return existing;
    const clone = b.createModule(.{
        .root_source_file = source.root_source_file,
        .target = b.graph.host,
        .optimize = .debug,
        .strip = false,
        .link_libc = true,
    });
    memo.put(b.allocator, source, clone) catch @panic("OOM");
    for (source.include_dirs.items) |dir| {
        switch (dir) {
            .path => |lp| clone.addIncludePath(lp),
            .path_system => |lp| clone.addSystemIncludePath(lp),
            else => {},
        }
    }
    for (source.import_table.keys(), source.import_table.values()) |name, dep| {
        if (std.mem.eql(u8, name, "python_c")) {
            // The helper is loaded by the host interpreter, so its bindings
            // must match the host headers rather than the target wheel's.
            clone.addImport(name, host_python_c);
        } else {
            clone.addImport(name, cloneModuleForHostDebug(b, dep, memo, host_python_c));
        }
    }
    return clone;
}

/// Build a host helper library that renders `user.MODULE.stub()` and load it
/// from Python to write `<name>.pyi` next to the library artifact.
///
/// The helper is a shared library because it contains the user module's C
/// wrapper code, which has the same Python C API imports as the extension. A
/// regular executable would fail to link those imports; loading the library
/// from Python resolves them lazily against the host interpreter.
fn addStubArtifact(
    b: *std.Build,
    name: []const u8,
    user_module: *std.Build.Module,
) void {
    const stub_source = @embedFile("src/stubgen_entry.zig");
    const files = b.addWriteFiles();
    const entry_path = files.add("alloconda_stubgen.zig", stub_source);
    const stub_module = b.createModule(.{
        .root_source_file = entry_path,
        .target = b.graph.host,
        .optimize = .debug,
        .strip = false,
        .link_libc = true,
    });
    const host_include = resolveHostPythonInclude(b) orelse @panic(
        "alloconda: could not find host Python include headers for stub generation",
    );
    const host_python: Options = .{
        .include_path = .{ .cwd_relative = host_include },
    };
    const host_python_c = createPythonModule(b, b.graph.host, .debug, host_python);
    var memo: std.AutoHashMapUnmanaged(*std.Build.Module, *std.Build.Module) = .empty;
    defer memo.deinit(b.allocator);
    stub_module.addImport(
        "user",
        cloneModuleForHostDebug(b, user_module, &memo, host_python_c),
    );

    const stub_lib = b.addLibrary(.{
        .name = "alloconda-stubgen",
        .linkage = .dynamic,
        .root_module = stub_module,
    });
    stub_lib.linker_allow_shlib_undefined = true;

    const python_exe = b.graph.environ_map.get("PYTHON") orelse "python3";
    const run = b.addSystemCommand(&.{ python_exe, "-c", stub_loader_script });
    run.addFileArg(stub_lib.getEmittedBin());
    const stub_name = b.fmt("{s}.pyi", .{name});
    const stub_file = run.addOutputFileArg(stub_name);
    const install = b.addInstallFileWithDir(stub_file, .lib, stub_name);
    b.getInstallStep().dependOn(&install.step);
}

pub fn addPythonLibrary(b: *std.Build, options: LibraryOptions) *std.Build.Step.Compile {
    const python = options.python orelse pythonOptions(b, .{});
    const user_module = options.root_module;

    user_module.link_libc = true;
    user_module.addSystemIncludePath(python.include_path);

    if (user_module.import_table.get("alloconda")) |alloc_mod| {
        alloc_mod.addSystemIncludePath(python.include_path);
        pythonModule(b, alloc_mod, python);
        const alloc_options = ensureAllocondaOptions(b, alloc_mod);
        setModuleNameOption(alloc_options, options.name);
        if (options.stub) {
            addStubArtifact(b, options.name, user_module);
        }
    }

    const entry_source = @embedFile("build/alloconda_entry.zig");

    const entry_files = b.addWriteFiles();
    const entry_path = entry_files.add("alloconda_entry.zig", entry_source);

    const entry_module = b.createModule(.{
        .root_source_file = entry_path,
        .target = user_module.resolved_target,
        .optimize = user_module.optimize,
        .strip = user_module.strip,
        .link_libc = true,
    });
    entry_module.addImport("user", user_module);

    const lib = b.addLibrary(.{
        .name = options.name,
        .linkage = .dynamic,
        .root_module = entry_module,
    });
    lib.linker_allow_shlib_undefined = true;

    return lib;
}

/// The configure-time Python include lookup depends on the host environment.
/// Poison the configure cache unless `--cache-poison=disallowed` explicitly
/// opts out (poisoning would otherwise panic under that flag).
fn poisonPythonIncludeCache(b: *std.Build) void {
    if (b.graph.cache_poison != .disallowed) {
        b.graph.poisonCache();
    }
}

fn queryPythonInclude(b: *std.Build, argv: []const []const u8) ?[]const u8 {
    const result = std.process.run(b.allocator, b.graph.io, .{
        .argv = argv,
    }) catch return null;
    if (!result.term.success()) return null;
    const output = std.mem.trim(u8, result.stdout, " \t\r\n");
    if (output.len == 0) return null;
    return output;
}

fn pythonIncludeDirExists(b: *std.Build, path: []const u8) bool {
    const io = b.graph.io;
    const dir = if (std.Io.Dir.path.isAbsolute(path))
        std.Io.Dir.openDirAbsolute(io, path, .{}) catch return false
    else
        std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

fn resolvePythonInclude(b: *std.Build) ?[]const u8 {
    // Prefer sysconfig from the active interpreter: Nix shells can expose a
    // python3-config whose -I path points at a store path that is not present.
    if (queryPythonInclude(b, &.{
        "python3",
        "-c",
        "import sysconfig; print(sysconfig.get_path('include'))",
    })) |path| {
        if (pythonIncludeDirExists(b, path)) return path;
    }

    const includes = queryPythonInclude(b, &.{ "python3-config", "--includes" }) orelse return null;
    if (!std.mem.startsWith(u8, includes, "-I")) return null;
    const rest = includes[2..];
    const end = std.mem.findScalar(u8, rest, ' ') orelse rest.len;
    const path = rest[0..end];
    if (path.len == 0 or !pythonIncludeDirExists(b, path)) return null;
    return path;
}

pub fn pythonOptions(b: *std.Build, options: struct {
    include_path: ?[]const u8 = null,
    abi3: ?bool = null,
    abi3_min_version: ?[]const u8 = null,
}) Options {
    const abi3 = options.abi3 orelse
        (b.option(bool, "abi3", "Build against Python's limited API (stable ABI)") orelse false);
    const abi3_min_version = options.abi3_min_version orelse
        (b.option(
            []const u8,
            "abi3-min-version",
            "Minimum Python version for ABI3 builds (default: 3.11)",
        ) orelse default_abi3_min_version);
    if (options.include_path) |path| {
        return .{
            .include_path = .{ .cwd_relative = path },
            .abi3 = abi3,
            .abi3_min_version = abi3_min_version,
        };
    }

    const include = b.option(
        []const u8,
        "python-include",
        "Path to Python include directory",
    );

    if (include) |path| {
        return .{
            .include_path = .{ .cwd_relative = path },
            .abi3 = abi3,
            .abi3_min_version = abi3_min_version,
        };
    }

    if (b.graph.environ_map.get("ALLOCONDA_PYTHON_INCLUDE")) |path| {
        if (path.len != 0) {
            // The resolve depends on the configure-time environment.
            poisonPythonIncludeCache(b);
            return .{
                .include_path = .{ .cwd_relative = path },
                .abi3 = abi3,
                .abi3_min_version = abi3_min_version,
            };
        }
    }

    if (resolvePythonInclude(b)) |path| {
        // The resolve depends on the configure-time host environment.
        poisonPythonIncludeCache(b);
        return .{
            .include_path = .{ .cwd_relative = path },
            .abi3 = abi3,
            .abi3_min_version = abi3_min_version,
        };
    }

    @panic("Could not find Python include headers. Install Python development headers or pass -Dpython-include=<path>");
}
