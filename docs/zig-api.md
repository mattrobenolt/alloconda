# Writing modules

Alloconda exposes a small, Zig-first API for defining Python modules.

The generated API reference is published alongside this book at
[zig-docs/index.html](zig-docs/index.html). It is generated from `src/root.zig`
with [baskingspot docgen](https://github.com/baskingspot/docgen).

To generate the API reference and build the book locally:

```bash
just docs
```

## Module definition

Export a single module definition named `MODULE`:

```zig
const py = @import("alloconda");

pub const MODULE = py.module("Example module", .{
    .hello = py.function(hello, .{}),
});

fn hello(name: []const u8) []const u8 {
    return name;
}
```

The module name comes from `addPythonLibrary(.name=...)`.

## Module attributes

Attach constants to the module with `withAttrs`:

```zig
const VERSION: []const u8 = "0.1.0";
const DEFAULT_SIZE: i64 = 256;

pub const MODULE = py.module("Example module", .{
    .hello = py.function(hello, .{}),
}).withAttrs(.{
    .VERSION = VERSION,
    .DEFAULT_SIZE = DEFAULT_SIZE,
});
```

## Nested modules (submodules)

Define child modules with `py.submodule(doc, methods)` and attach them to a
parent with `withSubmodules`. The field name in the `withSubmodules` struct
becomes the child's Python attribute name and its final dotted name segment:

```zig
const SubError = py.exception("SubError", "Child error.", .ValueError);
const ChildBox = py.Class("ChildBox", "Class in a child module.", .{
    .get = py.method(childBoxGet, .{}),
});

pub const MODULE = py.module("Example module", .{
    .hello = py.function(hello, .{}),
}).withSubmodules(.{
    .sub = py.submodule("Child module.", .{
        .child_add = py.function(childAdd, .{
            .doc = "Add two integers in a child module",
            .args = &.{ "a", "b" },
        }),
    })
        .withAttrs(.{ .SUB_VERSION = "1.2.3" })
        .withTypes(.{ .ChildBox = ChildBox })
        .withExceptions(.{ .SubError = SubError })
        .withSubmodules(.{
            .deep = py.submodule("Deep child module.", .{
                .ping = py.function(ping, .{}),
            }),
        }),
});
```

The `Submodule` builder mirrors the flat `Module` helpers: `.with(methods)`,
`.withMethods(table)`, `.withAttrs(...)`, `.withTypes(...)`,
`.withExceptions(...)`, and `.withSubmodules(...)` for children of children.
`withSubmodules` accepts a struct literal whose field values are definitions
created with `py.submodule`; any other value is a compile error. Builder calls
can be chained in any order.

Child modules are created eagerly while the parent module is created:

- The child's `__name__` is `<parent runtime name>.<field>` (for example
  `mypkg._example.sub` when the extension is imported as `mypkg._example`).
- The child's `__package__` is the parent's runtime name, matching normal
  non-package submodule metadata. `__doc__` is the string passed to
  `py.submodule`.
- Methods, attributes, classes, and exceptions work in child modules exactly
  as they do in a flat module. Class `__module__` metadata uses the child's
  full runtime name, and exceptions declared with an unqualified name are
  registered as `<child runtime name>.<ExceptionName>`.
- Nested `withSubmodules` calls recursively create and name grandchildren.
- Each child is attached to its parent as an attribute and registered in
  `sys.modules` under its full runtime name. This makes `parent.child`,
  `import parent.child`, `import parent.child as alias`,
  `from parent import child`, `from parent.child import name`, and
  `importlib.import_module("parent.child")` work in the normal import flow.
  Repeated imports return the same module objects, and the parent attribute
  plus `sys.modules` entries keep children alive across garbage collection.

### Submodule limitations

- Submodules are plain Python module objects created during the parent's
  single-phase initialization. There is no lazy loading, custom finder, or
  separate module state; every child is created eagerly when the parent is
  created, and `PyInit` is only run once per interpreter for a single-phase
  extension module.
- The parent module is not turned into a real filesystem package: alloconda
  does not set `__path__` on the parent or children. Import forms work because
  the children are pre-populated in `sys.modules`. If an entry is removed from
  `sys.modules`, `import parent.child` fails with `ModuleNotFoundError` (the
  parent is not a package); `from parent import child` still resolves through
  the parent attribute while the parent object is alive, and re-importing the
  parent extension does not recreate the removed `sys.modules` entry.
- Child modules have no import spec or loader (`__spec__` is `None`), so
  `importlib.util.find_spec`, `importlib.reload`, and spec-based tooling do not
  discover or reload them. Attribute access, normal imports, and
  `importlib.import_module` for already-registered names are supported.
- A field name in `withSubmodules` cannot also be used as a method, type,
  exception, or attribute name on the same parent module; later registration
  overwrites earlier entries.
- Pre-qualified exception names (containing a dot) are used verbatim, so for a
  child module they must match the child's actual runtime name. Prefer
  unqualified exception names so registration prefixes the child's runtime
  name automatically. Class names follow the flat-module rule: use a short
  name so `withSubmodules` can qualify it with the parent's compile-time path.
- Submodules use the same single-phase module model as flat modules, so
  existing restrictions on module state and subinterpreters apply.

## Type stubs (`.pyi`)

`addPythonLibrary` generates a type stub for `MODULE` during `zig build` and
installs it as `zig-out/lib/<module>.pyi`. The stub is built from the same
comptime method, class, property, attribute, exception, and submodule metadata
that drives module registration. `alloconda build`, `develop`, and `wheel` copy
the generated stub into the package or wheel and add an empty `py.typed` marker
when installing a generated stub; existing hand-written stubs are preserved. See
[the build guide](build-backend.md) for packaging details.

You can also render the stub directly with `MODULE.stub(allocator)`:

```zig
const stub = try MODULE.stub(py.allocator);
defer py.allocator.free(stub);
```

Stub generation covers:

- module docstrings and attributes (`withAttrs`)
- functions and methods with docstrings, `.args` parameter names, `/` and `*`
  markers, `*args`/`**kwargs` captures, `.defaults` values, and `options_param`
  struct fields (rendered as keyword-only parameters with Zig field defaults;
  optional Zig parameters/fields without an explicit default render as `= None`)
- `@classmethod`, `@staticmethod`, `__new__` (rendered as `cls` returning
  `Self`), and common dunder slots
- `py.Class`/`py.BaseClass` docstrings, methods, and properties (`@property`
  plus a setter when a getter exists)
- custom exceptions (`py.exception`/`withExceptions`) with their built-in base
  class
- nested submodules (`py.submodule`, `Module.withSubmodules`, and
  `Submodule.withSubmodules`) recursively, including their docstrings,
  functions, attributes, classes/properties, exceptions, and child module
  attributes
- a sorted `__all__` list (including child module names)

Nested submodules are emitted inside the same `<module>.pyi` as synthetic
`types.ModuleType` subclasses (for example `class _SubModule(types.ModuleType)`
plus `sub: _SubModule`), so consumers can type-check `module.child.func(...)`,
`from module import child`, and nested classes/exceptions without additional
files. Child module declarations are emitted before their parent so annotation
references resolve in declaration order.

Zig types map to built-in Python annotations where possible (`int`, `float`,
`bool`, `str`, `bytes`, `bytearray`, `bytes | bytearray | memoryview`,
`str | bytes | bytearray | memoryview`, `list[T]`, `dict[K, V]`,
`tuple[...]`, `set[...]`, `frozenset[...]`, named structs to `dict[str, Any]`,
tuple structs to `tuple[...]`, `?T` to `T | None`, and `py.Object` to `Any`).
Sequence-shaped parameters (fixed arrays and non-byte slices) render as
`Iterable[T]` because argument conversion accepts any Python iterable, while
return values render as `list[T]`. Standard self-returning dunder slots
(`__enter__`, `__aenter__`, `__iter__`, `__aiter__`, and in-place operators)
render their `py.Object` return as `Self`.

Limitations:

- `py.function`/`py.method` without `.args` cannot recover Zig parameter names;
  the stub uses `arg0`, `arg1`, ... and marks them positional-only. Provide
  `.args` for meaningful names.
- `py.Object` maps to `Any`; methods returning `self` or custom class instances
  typed as `py.Object` are not inferred as the class type, except `__new__` and
  the standard self-returning dunders listed above.
- `py.buffer` specs are skipped, and raw `.withMethods([*c]const PyMethodDef)`
  tables cannot be described. Classes that define a `py.buffer` still render
  their regular methods, properties, and docstrings, but the buffer protocol
  itself is not declared in the stub.
- Properties with only a setter or deleter render as attribute or `Any`
  entries.
- Instance attributes assigned dynamically through `self.setAttr(...)` (or
  Python `__dict__` in tests) are not part of compile-time metadata and are not
  emitted. Hand-written stubs can add them and are preserved.
- Nested submodules are emitted as `types.ModuleType` declarations in the same
  `<module>.pyi`; no separate package directories or per-submodule `.pyi` files
  are generated. Attribute access (`module.child.func(...)`) and
  `from module import child` type-check, but a standalone
  `import module.child` statement still requires a real package layout or a
  hand-written package-style stub.
- A separate `__init__.pyi` is not generated. Hand-written `__init__.pyi` files
  and hand-written `<module>.pyi` stubs are preserved.
- The build helper loads a host-target helper library into `python3` (or
  `$PYTHON`) to write the stub; stub generation runs on the build host.
- Pass `.stub = false` to `addPythonLibrary` to skip stub generation for a
  custom workflow.

## Method options

`py.function`/`py.method`/`py.classmethod`/`py.staticmethod` always take an
explicit options struct. You can attach docstrings and argument names:

```zig
.hello = py.function(hello, .{
    .doc = "Echo back the provided name.",
    .args = &.{ "name" },
}),
```

If a method is defined on a class and needs `self`, use `py.method` and include
`self: py.Object` as the first parameter. For class methods, use `py.classmethod`
and accept `cls: py.Object`. For static methods, use `py.staticmethod` and omit
`self`/`cls`.

### Default argument values

Pass `.defaults` to give trailing parameters default values. `py.default(...)`
builds a comptime `DefaultValue` from `null` (Python `None`), a bool, a signed
or unsigned integer, a float, or a string slice/literal:

```zig
fn greet(name: []const u8, prefix: []const u8, times: i64) []const u8 {
    return name;
}

.hello = py.function(greet, .{
    .args = &.{ "name", "prefix", "times" },
    .defaults = &.{ py.default("Hello"), py.default(1) },
}),
```

Defaults map to the last `defaults.len` named parameters, excluding
`self`/`cls`, `py_self`, and variadic capture parameters; `defaults.len` must
not exceed the named parameter count, and optional or defaulted parameters
must be trailing. Misuse is a compile error, including a default value that is
incompatible with its parameter type. Defaults are applied when a positional
or keyword argument is omitted by `py.function`, `py.method`,
`py.classmethod`, `py.staticmethod`, `__init__`, `__new__`, and `__call__`.
When `.args` is present, it defines the Python-visible parameter names (see
below for signature markers and variadic capture). Fixed-arity dunder slots
(such as `__repr__`, `__getitem__`, or comparison slots) reject `.defaults`
with a compile error.

An omitted argument and an explicitly passed `None` remain distinct. A handler
such as:

```zig
fn resolve(_: py.Object, src: ?py.Object) !?[]const u8 {
    if (src) |obj| return try obj.as([]const u8);
    return null;
}

.resolve = py.method(resolve, .{
    .args = &.{"src"},
    .defaults = &.{py.default("")},
}),
```

receives a borrowed string object for an omitted `src` (so `resolve()`
returns `""`), while `resolve(None)` maps `None` to `null` (returning `None`).
Optional parameters without a default keep their existing behavior: omitting
them passes `null`.

### Variadic arguments and keyword-only parameters

`.args` entries follow Python's signature syntax, so a binding can declare
positional-only (`/`) and keyword-only (`*`) parameters and capture `*args`
and `**kwargs`:

- `"/"` marks the parameters before it as positional-only.
- `"*"` marks the parameters after it as keyword-only.
- `"*name"` captures extra positional arguments as a `py.Tuple` (or
  `?py.Tuple`, which receives `null` when no extra arguments are passed).
- `"**name"` captures extra keyword arguments as a `py.Dict` (or `?py.Dict`,
  which receives `null` when no extra keywords are passed).

Marker entries do not consume a Zig handler parameter. The non-marker entries
map to Python-visible handler parameters in declaration order, excluding
hidden `self`/`cls` and `py_self` receivers. The `name` in `*name`/`**name` is
signature metadata only; the handler receives the capture at that position:

```zig
fn mixed(a: i64, b: i64, c: i64, kwargs: py.Dict) !py.Tuple {
    return py.Tuple.from(.{ a, b, c, kwargs });
}

.mixed = py.function(mixed, .{
    .args = &.{ "a", "/", "b", "*", "c", "**kwargs" },
    .defaults = &.{ py.default(1), py.default(2) },
}),
// Equivalent Python signature: def mixed(a, /, b=1, *, c=2, **kwargs)
```

`.defaults` continues to map to trailing named parameters in declaration
order, skipping variadic captures; in the example it supplies defaults for `b`
and `c`. Optional or defaulted named parameters must remain trailing. A bare
`"*"` marker requires at least one keyword-only parameter after it, `*args`
must precede keyword-only parameters, and `**kwargs` must be the final entry
in `.args`. The capture parameter type must be `py.Tuple`/`?py.Tuple` for
`*name` and `py.Dict`/`?py.Dict` for `**name`; other types are a compile
error. Captured wrappers are borrowed for the duration of the call.

Runtime dispatch follows Python's call rules:

- Positional arguments fill positional-only and positional-or-keyword
  parameters in order, then `*args` when present.
- Keyword arguments bind positional-or-keyword and keyword-only parameters;
  providing both a positional and keyword value for the same parameter raises
  `TypeError`.
- Passing a positional-only parameter by keyword raises `TypeError` unless
  `**kwargs` captures it (in which case it is placed in the captured dict, as
  in Python). With `**kwargs`, a positional-only name passed by keyword is a
  normal keyword capture, so a required positional-only parameter may still be
  reported as missing.
- Passing a keyword-only parameter positionally raises `TypeError` naming the
  argument; missing required keyword-only parameters raise a distinct
  `TypeError` naming the argument as keyword-only.
- Unknown keyword arguments are captured by `**kwargs` or rejected with
  `TypeError`.

The markers and captures work with `py.function`, `py.method`,
`py.classmethod`, `py.staticmethod`, `__init__`, `__new__`, and `__call__`.
Fixed-arity dunder slots (such as `__repr__`, `__getitem__`, or comparison
slots) reject variadic captures and signature markers at compile time. When
`.args` is omitted, the existing positional-only behavior is unchanged and
keyword arguments are rejected.

### Struct-based options parameters

For bindings with many optional keyword arguments, set
`MethodOptions.options_param = true` to treat the trailing Python-visible
handler parameter as an options struct. The struct is the single source of
truth for keyword names, field types, and defaults:

```zig
const ConnectOptions = struct {
    host: []const u8,          // required keyword argument
    port: u16 = 5432,          // default value
    timeout: f64 = 30.0,
    user: ?[]const u8 = null,  // optional, defaults to None
    note: ?[]const u8,         // optional, omitted -> None
};

fn connect(target: []const u8, opts: ConnectOptions) !void {
    _ = target;
    _ = opts;
}

.connect = py.function(connect, .{
    .args = &.{"target"},
    .options_param = true,
}),
// Python signature:
// def connect(target: str, *, host: str, port: int = 5432,
//             timeout: float = 30.0, user: str | None = None,
//             note: str | None = None) -> None
```

The trailing handler parameter must be a named (non-tuple) struct; `comptime`
fields are skipped. Its non-`comptime` fields become **keyword-only** Python
arguments in declaration order. The handler receives the constructed struct as
its final argument, while any parameters before it remain ordinary fixed
parameters described by `.args`, `.defaults`, and signature markers exactly as
above. When `.args` is present it describes only those fixed parameters (not
the options struct); `.defaults` likewise applies only to fixed named
parameters.

Field semantics:

- Field names are passed as keywords and must be valid Python identifiers (and
  not Python keywords).
- Field types use the normal `fromPy` conversion rules, including nested
  structs from dicts, tuple structs, arrays, optionals, strings, and wrapper
  types. Pointer/reference fields (other than `[]const u8`/`[:0]const u8`),
  non-byte slices requiring an allocator, and wrapper types unsupported by
  `fromPy` are rejected at compile time with the field name.
- Zig field defaults (`field: T = value`) become Python defaults and are used
  when the keyword is omitted. Fields without a default are required unless
  their type is optional (`?T`): omitting an optional field without an explicit
  default passes `null` (Python `None`). Explicitly passing `None` maps to
  `null` for any optional field, including one with a non-null default.
- Unknown keywords are rejected with `TypeError: got unexpected keyword
  argument '...'` unless the fixed signature has a `**kwargs` capture; in that
  case the capture receives only keywords that matched neither fixed parameters
  nor options fields. Fixed parameter names and options field names must not
  duplicate each other (compile error).
- Missing required fields raise `TypeError: missing required keyword argument
  '...'`; passing too many positional arguments when no `*args` capture is
  present reports the first keyword-only parameter (fixed or options field).
  Existing duplicate-argument, positional-only, and keyword-only error rules
  still apply to fixed parameters.

`options_param` works with `py.function`, `py.method`, `py.classmethod`,
`py.staticmethod`, `__init__`, `__new__`, and `__call__`. It composes with
`.args` markers/variadic captures and `.defaults` for fixed parameters; when
`.args` is omitted, fixed parameters remain positional-only and the options
fields are still keyword-only. Fixed-arity dunder slots (such as `__repr__`,
`__getitem__`, or comparison slots) reject `options_param` at compile time.
Generated stubs render the options fields as keyword-only parameters after a
`*` marker when one is needed, with annotations and defaults derived from the
struct fields (optional fields without a default render as `= None`).

### Rich comparison bindings

`__eq__`, `__ne__`, `__lt__`, `__le__`, `__gt__`, and `__ge__` accept handlers
that return `bool`, `?bool`, or an error union wrapping either. A `null` result
from a `?bool` handler maps to Python's `NotImplemented`, which lets Python try
the reflected operation or fall back to identity comparison:

```zig
fn pointEq(self: py.Object, other: py.Object) !?bool {
    if (!Point.isInstance(other)) return null;
    return (try pointValue(self)) == (try pointValue(other));
}

const Point = py.Class("Point", "Point class", .{
    .__eq__ = py.method(pointEq, .{}),
});
```

Plain `bool` handlers continue to work unchanged. Return values other than
`bool` or `?bool` (optionally in an error union) are a compile error.

## Classes

Define classes with `py.Class` and attach them via `.withTypes`:

```zig
const Greeter = py.Class("Greeter", "A tiny class", .{
    .hello = py.method(hello, .{}),
});

pub const MODULE = py.module("Example module", .{})
    .withTypes(.{ .Greeter = Greeter });

fn hello(_: py.Object, name: []const u8) []const u8 {
    return name;
}
```

To allow Python subclassing, use `py.BaseClass` instead of `py.Class`.

Attach inline payload storage with `.withPayload`, then access it with
the typed class wrapper:

```zig
const BoxState = struct {
    value: i64,
};

const Box = py.Class("Box", "Payload-backed class", .{
    .__init__ = py.method(box_init, .{ .args = &.{"value"} }),
    .get = py.method(box_get, .{}),
}).withPayload(BoxState);

fn box_init(self: py.Object, value: i64) !void {
    var state = try Box.payloadFrom(self);
    state.value = value;
}

fn box_get(self: py.Object) !i64 {
    const state = try Box.payloadFrom(self);
    return state.value;
}
```

### Direct payload receivers

Payload-class instance handlers can take `*Payload` as their first parameter
instead of `self: py.Object`. The receiver points at the inline payload storage
in the Python object, so there is no `payloadFrom` lookup in the handler body:

```zig
const BoxState = struct {
    value: i64,
};

const Box = py.Class("Box", "Payload-backed class", .{
    .__init__ = py.method(box_init, .{ .args = &.{"value"} }),
    .get = py.method(box_get, .{}),
    .value = py.property(.{
        .doc = "Current payload value.",
        .get = py.method(box_get, .{}),
        .set = py.method(box_set, .{}),
    }),
}).withPayload(BoxState);

fn box_init(state: *BoxState, value: i64) !void {
    state.* = .{ .value = value };
}

fn box_get(state: *BoxState) !i64 {
    return state.value;
}

fn box_set(state: *BoxState, value: i64) !void {
    state.value = value;
}
```

`*Payload` receivers work for `py.method`, `py.property` getters/setters/
deleters, `py.buffer` get/release handlers, `__init__`, `__call__`, `__del__`,
and unary/binary dunder slots.
The wrapper resolves the pointer with the same layout as `payloadFrom` and
checks the instance's `tp_basicsize` before reading; attaching such a handler to
a class without a payload (or one too small for it) raises `TypeError` at call
time instead of reading out of bounds. Existing `self: py.Object`,
`?py.Object`, functions/staticmethods, and classmethod `cls: py.Object`
receivers are unchanged.

Add a hidden Python-self parameter by setting `.py_self = true` on the method
and declaring the second parameter as `py.Object` (or `?py.Object`); it is
injected from the Python call and Python-visible arguments start after it:

```zig
fn box_add(state: *BoxState, py_self: py.Object, delta: i64) !py.Object {
    state.value += delta;
    try py_self.setAttr("last_delta", delta);
    return py_self.incref();
}

const Box = py.Class("Box", "Payload-backed class", .{
    .add = py.method(box_add, .{
        .args = &.{"delta"},
        .defaults = &.{py.default(1)},
        .py_self = true,
    }),
}).withPayload(BoxState);
```

Both receiver parameters are excluded from `.args`, `.defaults`, and the
Python-visible argument count. `.py_self = true` requires an instance method
whose first parameter is `*Payload` and whose second parameter is
`py.Object` or `?py.Object`; otherwise the binding fails to compile. Without
`.py_self = true`, a second `py.Object` parameter is a normal Python-visible
argument. Properties and fixed-arity dunder slots do not support `.py_self`;
they continue to accept direct `*Payload` receivers.

To create an instance from Zig, use `Class.new()`:

```zig
const obj = try Box.new();
const state = try Box.payloadFrom(obj);
state.value = 42;
```

Use `Class.newWithPayload(value)` when you already have an initialized payload
value and want to move it into a new instance:

```zig
const obj = try Box.newWithPayload(.{ .value = 42 });
```

Generated class wrappers also provide instance and payload checks:

- `Class.isInstance(obj: py.Object) bool` returns true when `obj` is an
  instance of the class or a subclass, using `PyType_IsSubtype`.
- `Class.payloadFromOrNull(obj: py.Object) ?*Payload` returns the payload
  pointer for instances (including subclasses) and `null` for other objects
  without raising an exception. It is available only for classes declared with
  `.withPayload`; calling it on a class without a payload is a compile error.
  `Class.payloadFrom(obj)` keeps its existing checked behavior and raises
  `TypeError` for non-instances.

### Properties

Define Python properties with `py.property` inside the class methods struct:

```zig
const WidgetState = struct {
    value: i64,
};

const Widget = py.Class("Widget", "Widget with properties.", .{
    .value = py.property(.{
        .doc = "Current value.",
        .get = py.method(widgetGetValue, .{}),
        .set = py.method(widgetSetValue, .{}),
        .del = py.method(widgetDeleteValue, .{}),
    }),
    .readonly = py.property(.{
        .doc = "Read-only doubled value.",
        .get = py.method(widgetGetReadonly, .{}),
    }),
}).withPayload(WidgetState);

fn widgetGetValue(self: py.Object) !i64 {
    return (try Widget.payloadFrom(self)).value;
}

fn widgetSetValue(self: py.Object, value: i64) !void {
    (try Widget.payloadFrom(self)).value = value;
}

fn widgetDeleteValue(self: py.Object) !void {
    (try Widget.payloadFrom(self)).value = 0;
}

fn widgetGetReadonly(self: py.Object) !i64 {
    return (try Widget.payloadFrom(self)).value * 2;
}
```

Property handlers must be instance methods created with `py.method`:

- `get`: `fn (self: py.Object) !T` or `fn (state: *Payload) !T`
- `set`: `fn (self: py.Object, value: T) !void` or `fn (state: *Payload, value: T) !void`
- `del`: `fn (self: py.Object) !void` or `fn (state: *Payload) !void`

At least one of `get`, `set`, or `del` is required. Get-only, set-only, and
delete-only properties are supported. Assigning to a property without a setter,
deleting a property without a deleter, and reading a delete-only property all
raise `AttributeError`. Property specs are excluded from `PyMethodDef` (they
are exposed through a `Py_tp_getset` descriptor array), and `.doc` becomes the
descriptor's `__doc__`. Setter conversions and hook errors propagate as Python
exceptions. Properties work with `py.BaseClass` and are inherited by Python
subclasses. Properties can only be declared in class methods structs; using
`py.property` in a module method table is a compile error.

### Instance attributes and `__dict__`

Class instances store arbitrary Python attributes in their instance
`__dict__`, including classes that also define `py.property` descriptors. On
Python 3.12+, managed-dict classes expose `__dict__` through a getset
descriptor using `PyObject_GenericGetDict` and `PyObject_GenericSetDict`
alongside any property descriptors; Python 3.11 keeps the inline
`tp_dictoffset`/`__dict__` member path. Attribute storage is visible to
`vars()`, `object.__getstate__()`, `copy`, and `pickle`, so pickled stateful
instances restore their Python-level attributes (inline payload state is not
serialized). Declaring an explicit `__dict__` member in the class methods
struct suppresses the automatic descriptor.

### No-dict (slots-only) classes

Call `.withNoDict()` (or its alias `.withSlots()`) on a `py.Class`/`py.BaseClass`
result to disable per-instance dictionaries:

```zig
const State = struct {
    value: i64 = 0,
};

const SlotsOnly = py.Class("SlotsOnly", "Class without an instance dict.", .{
    .get = py.method(getValue, .{}),
}).withNoDict().withPayload(State);

fn getValue(state: *State) !i64 {
    return state.value;
}
```

`.withNoDict()` and `.withPayload(...)` can be chained in either order. On
Python 3.12+ the type omits `Py_TPFLAGS_MANAGED_DICT` and the automatic
`__dict__` getset descriptor; on Python 3.11 it omits `tp_dictoffset` and the
`__dict__` member. Instances reject dynamic attributes (`obj.x = 1` raises
`AttributeError`), `obj.__dict__` raises `AttributeError`, and `vars(obj)`
raises `TypeError`. Methods, properties, `Class.payloadFrom` /
`payloadFromOrNull`, direct `*Payload` receivers, `Class.new()` /
`newWithPayload()`, and payload GC hooks continue to work, and instance
allocation is smaller because no dict storage (or managed-dict preheader) is
reserved. Classes keep the default dict-enabled behavior unless `.withNoDict()`
is used.

A no-dict class is GC-tracked only when its payload defines
`traverse`/`clear`; otherwise it allocates as a plain non-GC object. Python
subclasses follow normal Python rules: a subclass without `__slots__` gets its
own instance dictionary (and is GC-tracked by CPython), while
`class Sub(Base): __slots__ = ()` remains dict-free. The inherited payload
stays at the base class's layout offset.

### Payload lifecycle and GC hooks

Payload types can opt into lifecycle hooks by exposing public declarations with
these signatures:

```zig
const State = struct {
    child: ?py.Object = null,

    pub fn init(self: *State) void {
        self.* = .{};
    }

    pub fn deinit(self: *State) void {
        py.clearOptional(&self.child);
        self.* = undefined;
    }

    pub fn traverse(self: *State, visit: py.c.visitproc, arg: ?*anyopaque) c_int {
        return py.visitOptional(self.child, visit, arg);
    }

    pub fn clear(self: *State) void {
        py.clearOptional(&self.child);
    }
};
```

- Hook declarations must be `pub`; private declarations are ignored. The names
  `init`, `deinit`, `traverse`, and `clear` are reserved on payload types.
  Declaring `init`, `deinit`, or `clear` with a signature other than
  `fn (*Payload) void`, or `traverse` with a signature other than
  `fn (*Payload, c.visitproc, ?*anyopaque) c_int`, is a compile error.
- `init` runs after a new instance's payload storage is allocated and zeroed
  on the `tp_new` path (and in `Class.new()`). It does not run for
  `Class.newWithPayload`, because the supplied value is already initialized.
  Combining a payload `init` hook with a custom `__new__` is a compile error;
  initialize the payload in `__new__` or remove `init`.
- `deinit` runs in `tp_dealloc` after finalizers and instance-dict cleanup,
  before the object memory is freed. It must be safe on a zero-initialized
  payload in case construction failed before `init` ran (for example, check
  owned references before releasing them).
- `traverse` and `clear` must be defined together; defining only one is a
  compile error. When both are present the type is GC-tracked with
  `tp_traverse`, `tp_clear`, and `tp_free`, including on Python 3.11 where
  managed-dict GC is unavailable. Traversal and clearing run alongside the
  type's managed-dict (or inline `__dict__`) handling. `tp_traverse` visits the
  object's type first, as CPython requires for heap types, so cycles involving
  Python subclasses are collected safely.
- A payload that owns Python references needs both `deinit` and
  `traverse`/`clear`. `traverse`/`clear` without `deinit` leaks on ordinary
  deallocation because GC hooks do not run when the last reference drops.
- When releasing owned Python references, clear or replace the payload field
  before releasing the old reference (`Py_CLEAR`/`Py_SETREF` order). A
  reentrant `__del__` can otherwise observe a dangling reference.
  `py.clearOptional(&slot)` implements this order for optional slots (`?py.Object` and
  generic optionals whose child declares `deinit`, such as `?py.List` or
  `?py.Bytes`): it copies the value out, sets the slot to null, then deinits
  the old value.
- Payloads without any hooks keep the existing allocation and deallocation
  paths with no added GC tracking or callbacks.

### Buffer protocol slots

Add `.__buffer__ = py.buffer(.{ ... })` to a class methods struct to install
low-level `Py_bf_getbuffer` / `Py_bf_releasebuffer` slots. Buffer handlers are
plain functions rather than `py.method` specs, and receive either `py.Object`
or a direct `*Payload` receiver:

```zig
const ByteState = struct {
    data: [16]u8 = @splat(0),
    len: usize = 0,
    readonly: bool = false,
};

const ByteBox = py.Class("ByteBox", "Exports a byte buffer.", .{
    .__buffer__ = py.buffer(.{
        .get = byteGet,
        .release = byteRelease,
    }),
}).withPayload(ByteState);

fn byteGet(state: *ByteState, flags: py.BufferFlags) py.PyError!py.BufferView {
    if (flags.isWritable() and state.readonly) {
        return py.raise(.BufferError, "Object is not writable.");
    }
    return py.BufferView.fromSlice(state.data[0..state.len]).withInternal(state);
}

fn byteRelease(state: *ByteState, view: py.BufferRef) void {
    _ = state;
    _ = view;
}
```

- `get` has the signature
  `fn(self: py.Object, flags: py.BufferFlags) py.PyError!py.BufferView` or
  `fn(state: *Payload, flags: py.BufferFlags) py.PyError!py.BufferView`.
  Returning `py.BufferView` without an error union is also accepted.
- `release` is optional and has the signature
  `fn(self: py.Object, view: py.BufferRef) void` or
  `fn(state: *Payload, view: py.BufferRef) void`. It may also return
  `py.PyError!void`; release errors are reported with
  `PyErr_WriteUnraisable` because CPython's `PyBuffer_Release` cannot propagate
  exceptions.
- `py.BufferFlags` wraps the requested `PyBUF_*` flags and provides
  `isWritable`, `hasFormat`, `hasNd`, `hasStrides`, `hasIndirect`,
  `isCContiguous`, `isFContiguous`, `isAnyContiguous`, and the raw `flags`
  value via `.raw`.
- `py.BufferView` describes an exported buffer with `buf`, `len`, `itemsize`,
  `readonly`, `format`, `ndim`, `shape`, `strides`, `suboffsets`, and
  `internal`. Constructors and builders include `fromSlice`, `fromConstSlice`,
  `withReadonly`, `withFormat`, `withItemsize`, `withShape`, `withStrides`,
  `withSuboffsets`, and `withInternal`; the fields are public for arbitrary
  buffers. The wrapper validates flags, fills only the requested metadata,
  defaults a requested format to `"B"` and a 1-D byte view's shape/strides to
  `(&len, &itemsize)` when those flags are requested, and raises `BufferError`
  when a writable request targets a readonly view.
- On success the wrapper sets `Py_buffer.obj` to the exporting object and
  increments its reference count. A `BufferView` with `itemsize > 1` or
  `ndim > 1` must supply explicit `shape` (and `strides` when `PyBUF_STRIDES`
  is requested) arrays. The `buf`, `format`, `shape`, `strides`, and
  `suboffsets` memory must remain valid until release; object payload storage
  and module-level constants are safe because the export owns a reference to
  the object. Handler side effects before a failed export are not rolled back.
- `py.BufferRef` is the read-only view passed to `release`, exposing `buf`,
  `len`, `itemsize`, `readonly`, `ndim`, `format`, `shape`, `strides`,
  `suboffsets`, `internal`, `rawPtr`, and `toView`. CPython drops the
  `Py_buffer.obj` reference after the release callback returns, so the
  exporting object and its payload are still valid during release.
- The slot constants come from the target's translated Python headers, so the
  same bindings work across Python 3.11–3.15 (including the 3.15 slot
  renumbering).

### Async protocol slots

Define `__await__`, `__aiter__`, and `__anext__` in the class methods struct to
wire CPython's `Py_am_await`, `Py_am_aiter`, and `Py_am_anext` slots (the
`PyAsyncMethods` table). They are validated at comptime like other unary dunder
slots, so each must be an instance `py.method` taking `self: py.Object`.

An awaitable returns an iterator from `__await__`; an async iterator returns
itself from `__aiter__` and an awaitable from `__anext__`:

```zig
const AwaitableState = struct {
    value: i64,
    done: bool = false,
};

const AwaitableValue = py.Class("AwaitableValue", "A value that can be awaited.", .{
    .__init__ = py.method(awaitableInit, .{ .args = &.{"value"} }),
    .__await__ = py.method(awaitableAwait, .{}),
    .__iter__ = py.method(awaitableIter, .{}),
    .__next__ = py.method(awaitableNext, .{}),
}).withPayload(AwaitableState);

fn awaitableInit(self: py.Object, value: i64) !void {
    const state = try AwaitableValue.payloadFrom(self);
    state.* = .{ .value = value };
}

fn awaitableAwait(self: py.Object) !py.Object {
    return self.incref();
}

fn awaitableIter(self: py.Object) !py.Object {
    return self.incref();
}

fn awaitableNext(self: py.Object) !i64 {
    const state = try AwaitableValue.payloadFrom(self);
    if (state.done) return py.raise(.StopIteration, "");
    state.done = true;
    const value_obj: py.Object = try .from(state.value);
    defer value_obj.deinit();
    return py.raiseObject(.StopIteration, value_obj.ptr);
}
```

`py.raiseObject(.StopIteration, obj)` sets the exception's `value` attribute,
which is how the iterator returns the awaited result. With this class,
`await AwaitableValue(42)` evaluates to `42` inside a coroutine.

An async iterator returns an awaitable from `__anext__` and stops by raising
`StopAsyncIteration`:

```zig
const CounterState = struct {
    limit: i64,
    current: i64 = 0,
};

const AsyncCounter = py.Class("AsyncCounter", "An async counter.", .{
    .__init__ = py.method(counterInit, .{ .args = &.{"limit"} }),
    .__aiter__ = py.method(counterAiter, .{}),
    .__anext__ = py.method(counterAnext, .{}),
}).withPayload(CounterState);

fn counterInit(self: py.Object, limit: i64) !void {
    const state = try AsyncCounter.payloadFrom(self);
    state.* = .{ .limit = limit };
}

fn counterAiter(self: py.Object) !py.Object {
    return self.incref();
}

fn counterAnext(self: py.Object) !py.Object {
    const state = try AsyncCounter.payloadFrom(self);
    if (state.current >= state.limit) {
        return py.raise(.StopAsyncIteration, "exhausted");
    }
    const value = state.current;
    state.current += 1;
    return AwaitableValue.newWithPayload(.{ .value = value });
}
```

`async for value in AsyncCounter(3)` yields `0, 1, 2`; `aiter()` returns the
iterator and `anext()` returns the awaitable from `__anext__`. Raising
`StopAsyncIteration` directly from `__anext__` stops `async for`; if you also
want `anext(counter, default)` to observe exhaustion, return an awaitable whose
await raises `StopAsyncIteration` instead.

Alloconda implements the protocol slots only. It does not provide an async
runtime or hide an event loop. Asyncio integration stays explicit: call the
loop's `add_reader`, `add_writer`, `call_later`, or `call_soon` through normal
Python method calls. `am_send` / async generators are not implemented yet.

## Custom exceptions

Declare custom exceptions with `py.exception(name, doc, base)` and attach them
with `.withExceptions`:

```zig
const ParseError = py.exception("ParseError", "Invalid input payload.", .ValueError);

pub const MODULE = py.module("Example module", .{
    .parse = py.function(parse, .{}),
}).withExceptions(.{
    .ParseError = ParseError,
});

fn parse() py.PyError!void {
    return ParseError.raise("unexpected token");
}
```

Registration creates the exception type under the fully qualified name
`<module>.<Name>` using the runtime importable module name, with the docstring,
and exposes it on the module. A `name` that already contains a dot is used as
the fully qualified name. Use `ParseError.new(.{msg})` to construct an instance,
`ParseError.raiseObject(obj)` to raise an instance with attributes, and
`ParseError.typeObject()` for an owned reference to the registered type. Calling
these before registration raises a safe `RuntimeError`.

## Error helpers

- `py.clearError()` clears the current Python error indicator (`PyErr_Clear`).
- `py.saveError()` captures the pending Python exception and clears it,
  returning a `py.SavedError` guard. The common cleanup pattern is:

  ```zig
  const saved = py.saveError();
  defer saved.restore();
  ```

  `restore()` puts the saved exception back (replacing any error raised during
  cleanup) and is a no-op when no exception was saved. It uses
  `PyErr_GetRaisedException`/`PyErr_SetRaisedException` on Python 3.12+ and
  falls back to `PyErr_Fetch`/`PyErr_Restore` on Python 3.11. Use
  `saved.discard()` instead of `restore()` to release the saved references
  without restoring.
- `py.newException(kind, args)` constructs a built-in exception instance with
  the given arguments, for example `py.newException(.StopAsyncIteration, .{})`
  or `py.newException(.ValueError, .{ "bad input", 42 })`. Raise the resulting
  object with `py.raiseObject(kind, exc.ptr)` if needed.

## Releasing the GIL and checking signals

Use `py.Gil.release()` to let other Python threads run during blocking or
CPU-heavy native work, and `py.checkSignals()` to deliver pending signals.
Release the GIL in chunks and check signals between them so long-running work
stays responsive:

```zig
fn compute(iterations: usize, chunk_size: usize) py.PyError!u64 {
    var total: u64 = 0;
    var remaining: usize = iterations;
    while (remaining > 0) {
        const chunk = @min(chunk_size, remaining);
        var release = py.Gil.release();
        defer release.deinit(); // no-op if restore() already reacquired the GIL

        var i: usize = 0;
        while (i < chunk) : (i += 1) {
            total += nativeWorkStep();
            // Only pure Zig here: do not touch Python objects with the GIL released.
        }

        release.restore();
        try py.checkSignals(); // deliver SIGINT between chunks
        remaining -= chunk;
    }
    return total;
}
```

`release.restore()` explicitly reacquires the GIL and consumes the guard's
saved thread state. A later `deinit()` (including one scheduled with `defer`)
is a no-op, so calling `restore()` inside a deferred guard's scope is safe.
Never touch Python objects or borrow Python slices while the GIL is released.

## Wrapper types

Prefer the alloconda wrapper types (`py.Object`, `py.List`, `py.Dict`, `py.Tuple`,
`py.Set`, `py.FrozenSet`, `py.Bytes`, `py.ByteArray`, `py.BytesView`,
`py.Buffer`, `py.BufferView`, `py.BufferRef`, `py.BufferFlags`, `py.Sequence`,
`py.Iterator`) instead of raw CPython calls. Use `py.ffi.c` only when the
wrappers do not expose what you need. For bytes-like inputs,
`py.Bytes.fromObjectOwned` accepts bytes or buffer-capable objects, copying
when needed to return owned bytes. Use `py.BytesView` for zero-copy access to
bytes or buffer-backed inputs. `py.StrOrBytes` accepts `str`, `bytes`,
`bytearray`, or `memoryview`: unicode inputs borrow the UTF-8 slice, while
bytes-like inputs own a `BytesView`/buffer view released by `deinit()`:

```zig
fn length(value: py.StrOrBytes) !usize {
    var input = value;
    defer input.deinit();
    return input.len();
}

fn copyBytes(value: py.StrOrBytes) !py.Bytes {
    var input = value;
    defer input.deinit();
    return .fromSlice(try input.slice());
}
```

`py.Sequence` wraps
`PySequence_Fast` for list/tuple iteration, `py.Iterator` wraps
`PyObject_GetIter`/`PyIter_Next`, and `Object.mappingItems()` wraps
`PyMapping_Items`. In payload `traverse` hooks, `py.visit(obj, visit, arg)` and
`py.visitOptional(obj, visit, arg)` handle the null `visitproc` check and
propagate the visit return code.

## Richer type conversions

`fromPy`/`toPy` convert Zig tuple structs, fixed arrays, non-byte slices (on
return), and named structs in addition to scalars and wrappers:

```zig
const Pair = struct { i64, []const u8 };
const Point = struct { x: i64, y: i64, label: []const u8 = "origin" };

fn transformPair(pair: Pair) Pair {
    return .{ pair[0] * 2, pair[1] };
}

fn sumArray(values: [4]i64) i64 {
    var total: i64 = 0;
    for (values) |value| total += value;
    return total;
}

fn echoPoint(point: Point) Point {
    return point;
}
```

- A Zig tuple becomes a Python `tuple` and requires an exact-length Python
  tuple on input.
- A fixed array `[N]T` accepts any Python sequence of length `N` and returns a
  Python `list`.
- A returned slice (`[]const T` or `[]T`, `T != u8`) becomes a Python `list`.
- A named struct becomes a Python `dict` keyed by field names; missing keys use
  Zig field defaults when declared, and extra keys are ignored.
- `[]const u8`, `[]u8`, and sentinel variants keep their existing Python `str`
  mapping. Use `py.Bytes`/`py.ByteArray`/`py.BytesView` for byte data.

Incoming slice parameters are not converted automatically because Python
containers do not store contiguous Zig values. Use `py.fromPyAlloc` with an
allocator inside a helper:

```zig
fn sumValues(obj: py.Object) py.PyError!i64 {
    const values = try py.fromPyAlloc([]const i64, obj.ptr, py.memAllocator);
    defer py.memAllocator.free(values);
    var total: i64 = 0;
    for (values) |value| total += value;
    return total;
}
```

`fromPyAlloc` materializes Python sequences into newly allocated slices, and
copies `str`/bytes-like inputs into `[]u8`/`[]const u8` (and sentinel)
allocations. The caller owns the slice and must free it with the same
allocator. See [Working with Python types](types.md#tuple-array-slice-and-struct-conversions)
for defaults, error behavior, and limitations.

`py.Set`, `py.FrozenSet`, and `py.ByteArray` follow the same wrapper patterns as
`List`/`Dict`/`Tuple`: borrowed on method arguments, owned when constructed:

```zig
var values: py.Set = try .init();
defer values.deinit();
try values.add(1);
if (try values.contains(1)) {
    const as_list: py.List = try .fromSlice(i64, &.{1});
    defer as_list.deinit();
}

var buffer: py.ByteArray = try .fromSlice("abc");
defer buffer.deinit();
try buffer.appendSlice("def");
const bytes = try buffer.slice();  // valid until resize/deinit
if (bytes.len > 0) bytes[0] = 'A';
try buffer.resize(2);
```

## Python memory allocators

`py.allocator` stays the default libc allocator. Three additional
`std.mem.Allocator` constants route Zig allocations through CPython's memory
domains:

- `py.memAllocator` — `PyMem_Malloc`/`PyMem_Realloc`/`PyMem_Free`; hold the GIL.
- `py.rawAllocator` — `PyMem_RawMalloc`/`PyMem_RawRealloc`/`PyMem_RawFree`;
  thread-safe and usable with the GIL released. In ABI3 builds targeting a
  minimum Python below 3.13 (where these functions are not in the limited
  API), this domain falls back to libc `malloc`/`realloc`/`free`.
- `py.objAllocator` — `PyObject_Malloc`/`PyObject_Realloc`/`PyObject_Free`;
  hold the GIL.

```zig
fn buildList() py.PyError!i64 {
    var list: std.ArrayList(i64) = .empty;
    defer list.deinit(py.memAllocator);
    for (0..100) |i| try list.append(py.memAllocator, @intCast(i));
    return list.items.len;
}

fn rawWork() py.PyError!i64 {
    var release = py.Gil.release();
    defer release.deinit();
    var list: std.ArrayList(i64) = .empty;
    defer list.deinit(py.rawAllocator);
    try list.append(py.rawAllocator, 42);
    return list.items.len;
}
```

The allocators implement Zig 0.17's `alloc`/`resize`/`remap`/`free` vtable,
including over-aligned requests and OOM mapped to `error.OutOfMemory`. Always
free memory through the same domain/allocator that allocated it; never mix
Python domains with libc `free` or each other. See
[Working with Python types](types.md#python-memory-allocators) for details.

## IO Adapters

Alloconda adapts Python binary streams (`readinto`/`write`) to Zig 0.17's
`std.Io.Reader` and `std.Io.Writer`. There are two families:

- `py.IoReader` / `py.IoWriter` are manually constructed inside a handler from
  a `py.Object` and a caller-provided buffer.
- `py.IoBufferedReader`, `py.IoUnbufferedReader`, `py.IoBufferedWriter`, and
  `py.IoUnbufferedWriter` are typed binding parameters with automatic cleanup
  at the Python call boundary.

### Manual adapters

For direct reads into your buffers, initialize with `initUnbuffered` (the
caller owns the Zig wrapper and releases it explicitly):

```zig
var reader: py.IoReader = try .initUnbuffered(stream);
defer reader.deinit();

var buf: [1024]u8 = undefined;
const data = try reader.readAll(&buf);
const bytes: py.Bytes = try .fromSlice(data);
```

For larger reads, allocate and free through the helper:

```zig
const result = try reader.readAllAlloc(py.allocator, size);
defer result.deinit(py.allocator);
const bytes: py.Bytes = try .fromSlice(result.slice());
```

To read until EOF:

```zig
var list: std.ArrayList(u8) = .empty;
defer list.deinit(py.allocator);
try reader.appendRemainingUnlimited(py.allocator, &list);
const bytes: py.Bytes = try .fromSlice(list.items);
```

For writing, call `writeAll` and flush:

```zig
var out_buf: [1024]u8 = undefined;
var writer: py.IoWriter = try .init(stream, &out_buf);
defer writer.deinit();
try writer.writeAll(payload);
try writer.flush();
```

### Typed call-boundary adapters

Use the typed adapter parameter types to let a binding accept a Python binary
stream directly:

```zig
fn transform(
    reader: py.IoBufferedReader,
    writer: py.IoBufferedWriter,
    limit: i64,
) py.PyError!u64 {
    var buf: [4096]u8 = undefined;
    var total: u64 = 0;
    const wanted: usize = @intCast(limit);
    while (total < wanted) {
        const chunk = buf[0 .. @min(buf.len, wanted - @as(usize, @intCast(total)))];
        const data = try reader.readAll(chunk);
        if (data.len == 0) break;
        try writer.writeAll(data);
        total += data.len;
    }
    return total;
}

pub const MODULE = py.module("Example module", .{
    .transform = py.function(transform, .{}),
});
```

`py.fromPy` converts an incoming Python object into the matching owning adapter:
`IoBufferedReader`/`IoBufferedWriter` allocate an internal 8 KiB buffer
(`default_buffer_size`), while `IoUnbufferedReader`/`IoUnbufferedWriter` use no
buffer and forward `readinto`/`write` directly. Both buffered and unbuffered
adapters take their own reference to the Python stream and require `readinto`
(reader) or `write` (writer); protocol methods are called lazily, so a missing
or failing method propagates its Python exception (`AttributeError`, `OSError`,
etc.) when the handler uses the adapter.

The handler can use either the convenience methods (`readAll`, `readAllAlloc`,
`appendRemainingUnlimited`, `writeAll`, `flush`) or the underlying interfaces:

```zig
const reader = input.reader(); // *std.Io.Reader
var buf: [64]u8 = undefined;
const n = reader.readSliceShort(&buf) catch |err| switch (err) {
    error.ReadFailed => {
        try py.reraise();
        return py.raise(.RuntimeError, "read failed");
    },
};

const writer = output.writer(); // *std.Io.Writer
writer.print("count={d}", .{n}) catch |err| switch (err) {
    error.WriteFailed => {
        try py.reraise();
        return py.raise(.RuntimeError, "write failed");
    },
};
```

The convenience helpers re-raise Python exceptions and map invalid protocol
results (negative counts, counts larger than the buffer, non-integer results,
or zero-progress writes) to `RuntimeError`, `TypeError`, or the original
Python exception. Raw `std.Io` interface calls return `error.ReadFailed` /
`error.WriteFailed` while leaving any Python exception set; propagate it with
`py.reraise()`.

#### Ownership, cleanup, and flush behavior

When one of the four adapter types appears as a top-level binding parameter,
method dispatch marks it as managed and cleans it up automatically after the
call, on both normal return and handler or conversion errors:

- The owned Python reference is released and the adapter state/buffer is freed
  exactly once. This auto-cleanup is deliberately limited to alloconda's four
  IO adapter types; arbitrary user structs with a `deinit` method are never
  auto-cleaned.
- On a successful return, `IoBufferedWriter` flushes any buffered bytes before
  releasing. A flush exception propagates to the Python caller (and the
  converted return value is discarded). On handler error the buffered writer
  bytes are discarded rather than flushed.
- A handler may call `deinit()` explicitly (for example, `var local = reader;
  local.deinit();`). The adapter state is shared and idempotent, so the
  dispatcher's later cleanup does not double-release or double-free. Use
  `flush()` before an explicit `writer.deinit()` if you want buffered bytes
  written; `deinit()` itself never flushes.
- Adapters are call-scoped handles. Do not retain the wrapper, its `*std.Io`
  interface pointer, or slices into its buffer after the call returns, and do
  not store managed adapters in class payloads that outlive the call.
- Optional parameters (`?py.IoBufferedReader`, etc.) and defaults of `None` are
  supported. For direct `py.fromPy(py.IoBufferedReader, ptr)` calls outside a
  binding, the wrapper is not auto-managed: call `deinit()` yourself.

Buffered readers may read ahead into their internal buffer. Unconsumed
prefetched bytes are discarded when the adapter is released at the end of the
call; use `IoUnbufferedReader` when the Python stream position must stay exact
across calls. For a custom buffer size, manually construct a wrapper with
`IoBufferedReader.initWithBuffer(stream, &buf)` (or the writer equivalent);
the buffer is borrowed and must outlive the wrapper. `init(obj)` allocates the
default buffer, and `init`/`fromObject` take their own reference to the object.

The adapters hold Python references and call Python methods, so all adapter
operations, explicit `deinit`, and automatic cleanup require the GIL. You may
release the GIL around pure native work while the adapter is alive, but must
reacquire it before reading, writing, flushing, or returning from the binding.
Adapters are not safe to share across threads; each thread should wrap its own
Python stream.
