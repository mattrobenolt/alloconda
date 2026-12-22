const std = @import("std");
const Optimize = std.lang.Optimize;

const Translator = @import("translate_c").Translator;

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

const python_header = "#define PY_SSIZE_T_CLEAN\n#include <Python.h>\n";

/// Translate the Python headers for `target` into a Zig module named
/// `python_c`. The translate-c tool itself always builds for the host.
fn createPythonModule(
    b: *std.Build,
    target: std.Build.ResolvedTarget,
    optimize: Optimize,
    include_path: std.Build.LazyPath,
) *std.Build.Module {
    const builder = package_builder orelse @panic(
        "alloconda: addPythonLibrary requires the alloconda dependency to be resolved first",
    );
    const translate_c = builder.dependency("translate_c", .{});
    const header = b.addWriteFiles().add("python.h", python_header);
    const translator: Translator = .init(translate_c, .{
        .name = "python_c",
        .c_source_file = header,
        .target = target,
        .optimize = optimize,
    });
    translator.addSystemIncludePath(include_path);
    return translator.mod;
}

fn pythonModule(b: *std.Build, mod: *std.Build.Module, python: Options) void {
    const target = mod.resolved_target orelse b.graph.host;
    const optimize = mod.optimize orelse .debug;
    if (mod.import_table.get("python_c") == null) {
        mod.addImport("python_c", createPythonModule(b, target, optimize, python.include_path));
    }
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

    const test_step = b.step("test", "Run tests");
    test_step.dependOn(&run_mod_tests.step);
}

pub const Options = struct {
    include_path: std.Build.LazyPath,
};

pub const LibraryOptions = struct {
    name: []const u8,
    root_module: *std.Build.Module,
    python: ?Options = null,
};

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
}) Options {
    if (options.include_path) |path| {
        return .{
            .include_path = .{ .cwd_relative = path },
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
        };
    }

    if (b.graph.environ_map.get("ALLOCONDA_PYTHON_INCLUDE")) |path| {
        if (path.len != 0) {
            // The resolve depends on the configure-time environment.
            poisonPythonIncludeCache(b);
            return .{
                .include_path = .{ .cwd_relative = path },
            };
        }
    }

    if (resolvePythonInclude(b)) |path| {
        // The resolve depends on the configure-time host environment.
        poisonPythonIncludeCache(b);
        return .{
            .include_path = .{ .cwd_relative = path },
        };
    }

    @panic("Could not find Python include headers. Install Python development headers or pass -Dpython-include=<path>");
}
