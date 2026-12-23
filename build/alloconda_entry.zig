const std = @import("std");

const user = @import("user");

comptime {
    if (!@hasDecl(user, "MODULE")) {
        @compileError("Expected `pub const MODULE = ...` in the root module");
    }

    const MT = @TypeOf(user.MODULE);
    if (!@hasField(MT, "name")) {
        @compileError("`MODULE` must have a `name` field");
    }
    if (!@hasDecl(MT, "initEntryStorage")) {
        @compileError("`MODULE` must define `initEntryStorage()`");
    }
    if (!@hasDecl(MT, "entry")) {
        @compileError("`MODULE` must define `entry()`");
    }
}

const ModuleType = @TypeOf(user.MODULE);
const StorageType = @TypeOf(ModuleType.initEntryStorage(user.MODULE));

// The mutable definition storage must remain valid for the lifetime of the
// shared library so PyModuleDef_Init can be called for each interpreter.
var module_storage: StorageType = ModuleType.initEntryStorage(user.MODULE);

const ReturnType = @TypeOf(ModuleType.entry(&module_storage));
const return_info = @typeInfo(ReturnType);
const PayloadType = if (return_info == .error_union) return_info.error_union.payload else @compileError(
    "MODULE.entry must return PyError!*c.PyObject",
);

comptime {
    if (@typeInfo(PayloadType) != .pointer) {
        @compileError("MODULE.entry must return PyError!*c.PyObject");
    }
}

fn pyInit() callconv(.c) ?PayloadType {
    return ModuleType.entry(&module_storage) catch return null;
}

comptime {
    const sym = std.fmt.comptimePrint("PyInit_{s}", .{user.MODULE.name});
    @export(&pyInit, .{ .name = sym });
}
