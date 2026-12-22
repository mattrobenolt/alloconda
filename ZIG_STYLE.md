# Zig Style Guide

General Zig conventions for this repository. For alloconda-specific rules, see [AGENTS.md](AGENTS.md).

## Zig Development

Check the pinned toolchain before relying on memory. The standard library source
is the source of truth for an API.

```bash
zig env                 # prints .std_dir
zigdoc std.Io.File
```

## Zig 0.17 patterns

- Use `std.lang.Optimize`. The tags are `debug`, `safe`, `fast`, and `small`.
- `@cImport` does not exist. Alloconda imports the generated `python_c` module.
- Array multiplication does not exist. Use `@splat` with the result type in context.
- `@typeInfo` reports structs, unions, and enums as parallel arrays. Read
  `field_names`, `field_types`, and `field_attrs` together.
- A cast builtin takes the destination from context. Type the left side:
  `const big: u64 = @intCast(small);`.
- `@Int(signedness, bits)` builds an integer type. `@Tuple` builds a tuple type.

**ArrayList:**
```zig
var list: std.ArrayList(u32) = .empty;
defer list.deinit(allocator);
try list.append(allocator, 42);
```

**HashMap/StringHashMap (unmanaged):**
```zig
var map: std.StringHashMapUnmanaged(u32) = .empty;
defer map.deinit(allocator);
try map.put(allocator, "key", 42);
```

**stdout/stderr writer:**
```zig
var buf: [4096]u8 = undefined;
var file_writer: std.Io.File.Writer = .init(.stdout(), io, &buf);
defer file_writer.interface.flush() catch {};
try file_writer.interface.print("hello {s}\n", .{"world"});
```

**build.zig executable/test:**
```zig
b.addExecutable(.{
    .name = "foo",
    .root_module = b.createModule(.{
        .root_source_file = b.path("src/main.zig"),
        .target = target,
        .optimize = optimize,
    }),
});
```

## Zig Code Style

The `ziglint` rules enforce the house style. Run `ziglint` and
`ziglint fmt --check`. `ziglint fmt` sorts imports and runs `zig fmt`.

**Naming:**
- `camelCase` for functions and methods
- `snake_case` for variables, parameters, and constants
- `PascalCase` for types, structs, and enums
- Standard acronym casing: `Gil`, `HttpClient`, `XmlParser`

**Type inference with anonymous literals:** Put the type on the left and use an
anonymous initializer on the right.
```zig
const foo: Type = .{ .field = value };
var arena: std.heap.ArenaAllocator = .init(gpa);
var buffer: Buffer = try .fromObject(obj);
```

**Control flow as expressions:** Prefer `return switch` and `return if`.
```zig
return switch (str[0]) {
    'D' => .debug,
    'L' => .info,
    else => .info,
};
```

**File structure:**
1. `//!` module doc comment
2. Imports, sorted by `ziglint fmt`
3. `const TypeName = @This();` for a file that is a type
4. A scoped logger when the file logs

**Imports:** Alias every std path a body uses. A body must not say
`std.mem.eql` or `std.debug.assert`.

**Functions:** Order methods as `init`, `deinit`, public API, private helpers.
Use the type name instead of `@This()` in a named struct. Use `Self` in an
anonymous struct. Keep a function under 70 lines.

**Memory:** Pass allocators explicitly. Use `errdefer` for cleanup on error. An
allocator is the first argument after comptime type parameters.

**Sizes:** Use explicit widths (`u32`, `u64`) for state. Use `usize` only where
a std API requires it, and cast at the boundary.

**Boolean state:** Name a two-state condition with an enum. Use
`std.EnumSet(Flag)` for a set of flags.

**Documentation:** Use `///` for public API and `//` for implementation notes.
Explain why, not what.

**Tests:** Keep tests at the bottom of the file they cover. Use
`std.testing.expectEqual` and its siblings.

## Safety Conventions

Inspired by [TigerStyle](https://github.com/tigerbeetle/tigerbeetle/blob/main/docs/TIGER_STYLE.md).

**Assertions:**
- Add assertions that catch real bugs, not trivially true statements.
- Focus on API boundaries and state transitions where invariants matter.
- Check bounds and null values before dereference.

**Function size:**
- Soft limit of 70 lines per function.
- Centralize control flow in parent functions.
- Push pure computation to helper functions.

**Comments:**
- Explain why the code exists, not what it does.
- Document non-obvious thresholds, timing values, and protocol details.
