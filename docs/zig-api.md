# Writing modules

Alloconda exposes a small, Zig-first API for defining Python modules.

The generated API reference is part of this book at
[Zig API reference](zig-docs/index.md). It is generated from `src/root.zig`
with [baskingspot docgen](https://github.com/baskingspot/docgen) and published
at <https://alloconda.withmatt.com/zig-docs/>.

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

`py.module(...)` produces a PEP 489 multi-phase module definition. The
generated `PyInit_<name>` entry point calls `PyModuleDef_Init` to return the
module definition object, and alloconda installs a `Py_mod_exec` slot that
runs per-module initialization and registers attributes, exceptions, types, and
submodules on each import. Modules without `.withState` use `m_size = 0`.
When the target headers expose `Py_mod_multiple_interpreters` (Python 3.12+
and ABI3 builds with minimum 3.12+), the definition also advertises
`Py_MOD_PER_INTERPRETER_GIL_SUPPORTED`; see
[Module state and cleanup](#module-state-and-cleanup).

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

## Module state and cleanup

Use `.withState(State)` to opt into per-module state. CPython allocates and
zero-initializes an instance of `State` for every module object
(`m_size = @sizeOf(State)`), so mutable values do not bleed between separate
imports. State types must have non-zero size and no stricter alignment than
`max_align_t`. Because CPython zeroes the storage instead of applying Zig
field defaults, define an `init` hook when the state has non-zero defaults.

The state type may define these optional public hooks:

```zig
const State = struct {
    cache: ?py.OwnedObject = null,
    calls: u64 = 0,

    pub fn init(self: *State, module_obj: *py.c.PyObject) py.PyError!void {
        self.* = .{};
        // `module_obj` is also available as a borrowed py.Object when the
        // hook parameter is declared as `module_obj: py.Object`.
        _ = module_obj;
    }

    pub fn traverse(self: *State, visitor: py.Visitor) bool {
        return visitor.visitOptional(self.cache);
    }

    pub fn clear(self: *State) void {
        py.clearOptional(&self.cache);
    }

    pub fn deinit(self: *State) void {
        py.clearOptional(&self.cache);
    }
};

pub const MODULE = py.module("Example module", .{
    .set_cache = py.function(setCache, .{
        .doc = "Store an owned Python reference in module state",
        .args = &.{"value"},
        .module_state = true,
    }),
    .get_cache = py.function(getCache, .{
        .doc = "Return the cached reference or None",
        .module_state = true,
    }),
}).withState(State);

fn setCache(state: *State, value: ?py.Object) void {
    const next: ?py.OwnedObject = if (value) |obj| obj.incref() else null;
    const old = state.cache;
    state.cache = next;
    if (old) |obj| obj.deinit(); // Py_SETREF order: replace before releasing
}

fn getCache(state: *State) ?py.OwnedObject {
    if (state.cache) |obj| return obj.incref();
    return null;
}
```

Cached references in module state must use owning wrappers (`?py.OwnedObject`
or another `?py.Owned*` alias) so `py.clearOptional` and `deinit()` work.
Borrowed `py.Object` is the parameter/transient-view type; handlers must
`.incref()` before storing a borrowed argument in module state.

Hook behavior:

- `init` runs in the `Py_mod_exec` slot before attributes, exceptions, types,
  and submodules are registered. It may return `py.PyError!void` to fail the
  import. Accepts `module_obj: *py.c.PyObject` or a borrowed `module_obj:
  py.Object`.
- `traverse` and `clear` must be defined together. They enable `m_traverse` and
  `m_clear` so the GC can see owned Python references in module state and break
  cycles. `traverse` must visit every owned reference and supports three
  signatures, validated at compile time:
  - `fn (*State, py.Visitor) bool` (preferred): call `visitor.visit(...)` /
    `visitor.visitOptional(...)` and return their bool result (`true` continues
    traversal; `false` reports failure).
  - `fn (*State, py.Visitor) py.VisitError!void`: call
    `try visitor.visitOrError(...)` / `try visitor.visitOptionalOrError(...)`.
  - Raw compatibility form `fn (*State, py.VisitProc, py.VisitArg) c_int`:
    call `py.visit(...)` / `py.visitOptional(...)` and propagate a nonzero
    result. `py.VisitProc` and `py.VisitArg` remain public aliases for
    `c.visitproc` and `?*anyopaque`.
- `deinit` runs during module deallocation (`m_free`). It must release every
  owned reference and native resource left in the state, be idempotent, and be
  safe on zero-initialized, partially initialized, or already-cleared state.
- CPython may call `m_clear` before `m_free`, and `m_free` also runs `clear`
  before `deinit` so failed exec and deallocation paths without `m_clear` still
  clean up. Make `clear` idempotent and make `deinit` safe after `clear` has
  nulled fields. Release owned references in `Py_CLEAR`/`Py_SETREF` order with
  `py.clearOptional`.

Module-level bindings can retrieve state in two ways:

- Add `.module_state = true` to `py.function(...)`. The handler's hidden first
  parameter must be a pointer to the module state type (`*State`); it is
  excluded from `.args`, `.defaults`, and generated stub parameters. Handlers
  returning cached `py.OwnedObject` values render as `Any` (or `Any | None`)
  in generated stubs unless they set `.returns`.
- From code holding a module object, call
  `py.moduleState(State, module_obj)` (or `py.Module.state(State,
  module_obj)`). The helper validates that the object is a module with a
  matching state size and raises `TypeError` otherwise.

`importlib.reload` on a multi-phase extension preserves the module object and
its state instead of re-running `exec`; removing the module from `sys.modules`
and importing again creates a fresh module and state, and the old module's
cleanup hooks run when it is collected.

### Subinterpreter support

Alloconda supports importing modules in subinterpreters
([#82](https://github.com/mattrobenolt/alloconda/issues/82)). The runtime keeps
no mutable process-global state: per-definition class and exception type
registries, cached Python modules (`py.builtins()`, `py.typing()`,
`py.dataclasses()`, `py.noneType()`, and `types.AsyncGeneratorType`), and
submodule runtime state (the definition registry, generation counter,
cached `importlib.machinery.ModuleSpec` class, per-interpreter custom
loader/finder heap types, and finder instance) are stored in the current
interpreter's dictionary obtained from `PyInterpreterState_GetDict` (a borrowed
reference owned by the interpreter, cleared when the interpreter is torn down).
Comptime module definitions, method tables, type slots, and metadata are
read-only and shared, while every interpreter creates its own heap types and
module objects, so class and exception identities, module state, submodule
specs/loaders/finder, lazy population, and cached module references are
isolated per interpreter. `isSubmoduleLoader` and submodule lookup paths use
the current interpreter's cached loader type and registry, and `sys.meta_path`
receives a finder instance owned by that interpreter.

When headers expose `Py_mod_multiple_interpreters` (native Python 3.12+ and
ABI3 builds with minimum 3.12+), alloconda emits the slot with
`Py_MOD_PER_INTERPRETER_GIL_SUPPORTED`. This allows imports both in
subinterpreters sharing the main GIL and in subinterpreters with their own GIL
(the default `_interpreters`/`_xxsubinterpreters` configuration on Python
3.12+). Extension code built on alloconda must still avoid its own mutable
static Python state to be safe with per-interpreter GIL and interpreter
teardown; CPython also documents the GIL-state APIs used by `py.Gil.acquire()`
as generally not compatible with subinterpreters.

Native Python 3.11 headers do not define `Py_mod_multiple_interpreters`; the
slot is omitted. CPython 3.11 has no subinterpreter import gate, so alloconda
modules can still be imported in Python 3.11 subinterpreters (with the same
per-interpreter state isolation). ABI3 builds with minimum Python 3.11 also
omit the slot because the limited API hides the 3.12 slot value declarations;
on CPython 3.12+ the default own-GIL subinterpreter configuration rejects such a
build (`ImportError: module ... does not support loading in subinterpreters`).
ABI3 builds with minimum 3.12 or newer emit the slot and support
subinterpreter imports on Python 3.12+.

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

Child modules are created eagerly while the parent module is created. Call
`.lazy()` on a `Submodule` builder (anywhere in the chain) to opt that child
into deferred population:

```zig
pub const MODULE = py.module("Example module", .{})
    .withSubmodules(.{
        .heavy = py.submodule("Lazily initialized child module.", .{
            .compute = py.function(compute, .{}),
        })
            .withSubmodules(.{
                .detail = py.submodule("Lazily imported descendant.", .{
                    .value = py.function(value, .{}),
                }),
            })
            .lazy(),
    });
```

Eager population remains the default for compatibility with existing modules;
`.lazy()` is opt-in because it changes when child definitions are materialized
(not the exported API or stubs). Stub generation always includes the complete
static API of lazy children because the comptime definition is unchanged.

### Child module metadata and import behavior

- The child's `__name__` is `<parent runtime name>.<field>` (for example
  `mypkg._example.sub` when the extension is imported as `mypkg._example`).
- The child's `__package__` is the parent's runtime name, matching normal
  non-package submodule metadata, and `__doc__` is the string passed to
  `py.submodule`. `__package__` keeps the parent name even when a child has
  descendants and acts as a package.
- Methods, attributes, classes, and exceptions work in child modules exactly
  as they do in a flat module. Class `__module__` metadata uses the child's
  full runtime name, and exceptions declared with an unqualified name are
  registered as `<child runtime name>.<ExceptionName>`.
- Nested `withSubmodules` calls recursively create and name grandchildren.
- Every child has an `importlib.machinery.ModuleSpec`-compatible `__spec__`
  with its full `name`, a custom `__loader__` implementing
  `create_module(spec)` and `exec_module(module)`, an `origin` equal to the
  parent module's runtime name (synthetic children have no filesystem
  location), and `submodule_search_locations = []` when the child has
  descendants (otherwise `None`). `__loader__` is the same object as
  `spec.loader`.
- A child with descendants gets `__path__` set to the empty list (the same
  list object as `spec.submodule_search_locations`) so it acts as a package.
  The root extension module also gets an empty `__path__` when it has
  submodules unless it already has one. Leaf children do not define
  `__path__`.
- Each child exposes a sorted runtime `__all__` containing its exported
  attributes, functions/methods, classes, exceptions, and child module names
  (mirroring the generated stub's exported members), plus a module `__dir__`
  that includes all exported names and omits internal population state.
- Each child is attached to its parent as an attribute and registered in
  `sys.modules` under its full runtime name. This makes `parent.child`,
  `import parent.child`, `import parent.child as alias`,
  `from parent import child`, `from parent.child import name`,
  `importlib.import_module("parent.child")`, and pickle of child classes and
  exceptions work in the normal import flow. Repeated imports return the same
  module objects, and the parent attribute plus `sys.modules` entries keep
  children alive across garbage collection.
- A per-interpreter `sys.meta_path` finder is installed when a module with
  submodules is imported. Each interpreter gets its own finder instance,
  loader/finder heap types, `ModuleSpec` class cache, and definition registry,
  all released when the interpreter is torn down. The finder answers
  `importlib.util.find_spec` for registered descendants, including unloaded
  descendants of an unpopulated lazy child, and makes `importlib.reload` work
  for child modules. Reload preserves the module identity, spec, `__package__`,
  `__path__`, and already-created native class/exception objects instead of
  recreating them; it is idempotent for already-populated modules. Reloading an
  unpopulated lazy child leaves it lazy. Removing a child from `sys.modules`
  and importing it again creates a fresh child module through the finder and
  rebinds the parent attribute; removing the parent from `sys.modules` and
  importing it again purges stale child entries and creates fresh children.

### Lazy submodules

`.lazy()` still creates the child module object, its metadata, spec, loader,
`__path__`, `__all__`, and `__dir__` eagerly during the parent's multi-phase
`Py_mod_exec` slot, and still registers it in `sys.modules` and on its parent.
Population of the child's methods, attributes, classes, exceptions, and
descendant modules is deferred until the first access to an exported member
through missing-attribute lookup (or equivalent import-attribute access such
as `from parent.child import name`). Lazy modules use PEP 562 module
`__getattr__` for this; eagerly populated modules do not install
`__getattr__`, and unknown attribute names raise `AttributeError` without
forcing population.

- `import parent.child`, `importlib.import_module("parent.child")`, and
  `from parent import child` return the existing lazy module without forcing
  population. Accessing a missing exported attribute triggers population
  once; later accesses find the materialized attributes normally. Population
  is idempotent and guarded against reentrancy under the GIL, so repeated
  accesses do not recreate native classes or overwrite the child's module
  dictionary.
- `dir(child)` and `child.__all__` report the full static exported API before
  population without populating the module; `from parent.child import *`
  uses `__all__` and therefore triggers population for the requested names.
- Importing or looking up a descendant of an unpopulated lazy child works
  through the registry/finder: `import parent.child.deep`,
  `importlib.import_module("parent.child.deep")`,
  `from parent.child.deep import value`, and
  `importlib.util.find_spec("parent.child.deep")` discover and load the
  descendant without populating the ancestor's other members. When the
  ancestor later populates, it reuses the existing descendant module object
  from `sys.modules` instead of replacing it.
- Descendants carry their own `.lazy()` flag: a lazy child may contain eager
  children (created and populated when the lazy child first populates) and
  lazy children (created metadata-only until accessed).
- Per-module population state is stored in an internal
  `__alloconda_submodule_state__` capsule attribute (omitted from `dir`). The
  loader is stateless with respect to population, so `create_module(spec)`
  creates a fresh metadata-only module and `exec_module(module)` populates it
  independently of any other module created from the same spec (and leaves
  lazy definitions lazy).

### Submodule limitations

Import specs, loaders, `__path__`, reload, and opt-in lazy loading address
[#83](https://github.com/mattrobenolt/alloconda/issues/83). Remaining
limitations:

- Submodules are plain `PyModule_New` module objects, not separate PEP 489
  definitions, so they do not have their own `ModuleState` storage or
  `withState` hooks. The parent module's state hooks and subinterpreter
  support are described in
  [Module state and cleanup](#module-state-and-cleanup).
- Parent and child `__path__` values are synthetic empty lists. Alloconda does
  not turn the parent extension into a real filesystem package, so filesystem
  modules under the parent's directory are not discovered through these
  specs; synthetic children are found through the registered finder instead.
  Removing a child entry from `sys.modules` and importing it again recreates
  the synthetic child, but does not discover arbitrary files on disk.
- `importlib.reload` preserves existing module contents and native types; it
  does not re-run population to restore attributes deleted manually from a
  populated module, and reloading a lazy child before population keeps it
  lazy rather than eagerly materializing it.
- All submodule runtime caches (definition registry, generation counter,
  `ModuleSpec` class, loader/finder heap types, and finder instance) live in
  the current interpreter's `PyInterpreterState_GetDict` dictionary and are
  released at interpreter teardown. `sys.modules` and `sys.meta_path` are
  per-interpreter; submodule trees imported in separate interpreters remain
  isolated.
- A field name in `withSubmodules` cannot also be used as a method, type,
  exception, or attribute name on the same parent module; later registration
  overwrites earlier entries.
- Pre-qualified exception names (containing a dot) are used verbatim, so for a
  child module they must match the child's actual runtime name. Prefer
  unqualified exception names so registration prefixes the child's runtime
  name automatically. Class names follow the flat-module rule: use a short
  name so `withSubmodules` can qualify it with the parent's compile-time path.
- Lazy children expose the full static API through `dir()`/`__all__` and store
  their internal population state in
  `__alloconda_submodule_state__`; treat that attribute as private.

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
  struct fields (rendered as keyword-only parameters with Zig field defaults,
  or positional-or-keyword parameters in declaration order when
  `options_positional = true`; optional Zig parameters/fields and
  `py.Maybe(T)` parameters/fields without an explicit default render as
  `= None`)
- `@classmethod`, `@staticmethod`, `__new__` (rendered as `cls` returning
  `Self`), and common dunder slots (`__repr__`/`__str__` returning `py.Object`
  render as `str`, comparison dunders render `bool`, `__init__`/`__del__`
  render `None`, and self-returning dunders render `Self`)
- explicit return annotations via `MethodOptions.returns` on functions,
  methods, class/static methods, dunder slots, and property getters, emitted
  verbatim with no runtime effect; `MethodOptions.bytes = true` switches
  byte-slice parameter, return, and nested-field annotations from `str` to
  `bytes` (property handlers opt in on their `py.method` options)
- `py.Class`/`py.BaseClass` docstrings, methods, and properties (`@property`
  plus a setter when a getter exists); a property getter's `.returns` override
  sets the generated property return annotation while setter annotations keep
  deriving from the setter value type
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
tuple structs to `tuple[...]`, Zig enums to `str`, `?T` to `T | None`,
`py.Maybe(T)` to `T | None`, and `py.Object`/`py.OwnedObject` to `Any`). Byte slices and sentinel variants
render as `str` by default and as
`bytes` when the binding sets `MethodOptions.bytes = true`, including nested
tuple/array/struct field annotations and options-struct fields.
Sequence-shaped parameters (fixed arrays and non-byte slices) render as
`Iterable[T]` because argument conversion accepts any Python iterable, while
return values render as `list[T]`. Standard self-returning dunder slots
(`__enter__`, `__aenter__`, `__iter__`, `__aiter__`, and in-place operators)
render their `py.Object` or `py.OwnedObject` return as `Self`; `__repr__` and
`__str__` handlers returning `py.Object` or `py.OwnedObject` render as `str`.

Set `MethodOptions.returns` on a function, method, classmethod, staticmethod,
dunder slot, or property getter to emit an explicit return annotation
verbatim. It takes precedence over derived annotations and the built-in dunder
special cases, and has no runtime effect. For example `.returns = "Token"` or
`.returns = "str | None"`.

Limitations:

- `py.function`/`py.method` without `.args` cannot recover Zig parameter names;
  the stub uses `arg0`, `arg1`, ... and marks them positional-only. Provide
  `.args` for meaningful names.
- `py.Object` and `py.OwnedObject` map to `Any` unless `.returns` is set.
  Methods and properties returning `self` or custom class instances typed as
  either are not inferred as the class type, except `__new__`, the standard
  self-returning dunders listed above, and `__repr__`/`__str__` which render
  `str`. Use `.returns = "Token"` on the binding (or on a property getter's
  `py.method` options) to annotate object returns explicitly.
- `py.buffer` specs are skipped, and raw `.withMethods([*c]const PyMethodDef)`
  tables cannot be described. Classes that define a `py.buffer` still render
  their regular methods, properties, and docstrings, but the buffer protocol
  itself is not declared in the stub.
- Properties with only a setter or deleter render as attribute or `Any`
  entries. A property getter returning `py.Object` renders as `Any` unless the
  getter's `py.method` options set `.returns`.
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

### Custom aliases, generics, unions, and async types

Stub generation is driven only by the comptime metadata on `MODULE` (handler
parameter and return types, `.args`, `.defaults`, properties, classes,
attributes, exceptions, and submodules). It does not parse Python source,
`.pyi` files, or `__init__.pyi`, and it does not inspect handler bodies. That
has direct consequences for libraries with typed APIs:

| Construct | Generated stub behavior |
|-----------|-------------------------|
| Optional `?T` | Emits a PEP 604 union of `T` and `None`; optional parameters and options fields without an explicit default also render `= None` |
| Wrapper unions | `py.Buffer` and `py.BytesView` render a union of `bytes`, `bytearray`, and `memoryview`; `py.StrOrBytes` renders a union of `str`, `bytes`, `bytearray`, and `memoryview`; `py.Bytes`/`py.ByteArray` render `bytes`/`bytearray`; `py.Long` renders `int` |
| Arbitrary Zig unions or unsupported types | Annotation generation falls back to `Any`; only the fixed wrapper unions above are emitted as union annotations. Zig enums render as `str` and use tag-name conversions/defaults. (A parameter type that cannot be converted is still rejected by binding compilation.) |
| Custom `type` aliases / `TypeAlias` | Never synthesized, defined, or imported. Stubgen emits the expanded built-in annotation or `Any`, not a library alias such as `ByteString` or `JsonValue` |
| Generics, `TypeVar`, `Protocol`, `TypedDict` | Never synthesized; no generic type variables or type relationships are inferred. `py.List` -> `list[Any]`, `py.Dict` -> `dict[Any, Any]`, `py.Tuple` -> `tuple[Any, ...]`, `py.Set` -> `set[Any]`, `py.FrozenSet` -> `frozenset[Any]` |
| Tuple structs, arrays, slices | Tuple structs preserve per-field annotations (`tuple[int, str]`); fixed arrays/slices preserve element type: parameters render `Iterable[T]`, returns render `list[T]`. Byte slices render `str` by default or `bytes` with `MethodOptions.bytes = true`, including nested fields |
| Named structs | Render `dict[str, Any]`; field types are not reflected in the annotation |
| `py.Object` / `py.OwnedObject` | Both render `Any` in parameters, attributes, returns, and properties by default. `.returns` on functions/methods and property getters emits the given annotation verbatim, and `__repr__`/`__str__` returns render `str`. A handler returning `self` or a custom class instance through either is not inferred as that class unless annotated. |
| `AsyncIterator` / `Awaitable` / async slots | `Awaitable`/`AsyncIterator` aliases are never synthesized or imported. With a `py.Object`/`py.OwnedObject` return and no `.returns` override, `__await__` renders `Any`, `__anext__` renders `Any`, and `__aiter__` renders `Self` (self-returning dunder special case). `__enter__`, `__aenter__`, `__iter__`, and in-place operators returning `py.Object` or `py.OwnedObject` also render `Self`; `__new__` renders `Self`; comparisons render `bool`; `__repr__`/`__str__` render `str`; `__init__`/`__del__` render `None`. The slot-only `__send__` (`Py_am_send`) is not emitted in stubs. `.returns` overrides these defaults verbatim. |

`py.Object` is intentionally the escape hatch for arbitrary Python objects at
runtime, so `Any` is the safe generated annotation, but it loses useful type
information for public async and container APIs. Set `.returns` to a Python
type expression to emit a more precise return annotation verbatim (for example
`.returns = "Token"` on a method or `.returns = "str | None"` on a function or
property getter); the string has no runtime effect. Generated stubs do not
synthesize imports or type aliases for explicit annotations, and standard
built-in names or classes from the same stub work without extra imports.
Hand-written stubs remain the escape hatch for precise object graphs,
protocols, imported types, aliases, and generics.

#### Coexisting with hand-written `.pyi` stubs

Generated and hand-written stubs coexist through the first-line marker:

- Generated stubs start with `# Generated by alloconda. Do not edit.` and are
  refreshed on the next build. `alloconda build`, `develop`, `wheel`, and
  `wheel-all` copy a generated stub into the package and refresh an existing
  generated stub.
- A `<module>.pyi` in the package directory whose first line is not the
  alloconda marker is treated as hand-written. The CLI and PEP 517 backend
  preserve it instead of installing the generated file. The generated artifact
  is still written to `zig-out/lib/<module>.pyi` for reference.
- Installing a generated stub also writes an empty `py.typed` marker when one is
  missing. When you ship a hand-written stub, add an empty `py.typed` file at
  the package root yourself; the CLI does not add it for hand-written stubs.
- Hand-written `.pyi` files are ordinary source files for sdists and wheels,
  including a package-level `__init__.pyi` and nested per-module stubs. Generated
  stubs and the `py.typed` marker created next to them are build artifacts and
  are excluded from sdists. The `include`/`exclude` filters apply to package
  source files, so keep hand-written stubs included.
- To start from the generated output and customize it, copy
  `zig-out/lib/<module>.pyi` into the package directory, replace or remove the
  first generated header line, then edit it. Once the marker is gone, future
  builds preserve it. To switch back to generated stubs, remove the hand-written
  file or copy the generated artifact manually. Set `.stub = false` in
  `addPythonLibrary` if you do not need the generated artifact at all.

A typical package with hand-written stubs looks like this:

```text
python/mypkg/
  __init__.py        # generated or hand-written package imports
  __init__.pyi       # optional hand-written package-level typing/aliases
  py.typed           # required when shipping hand-written stubs
  _native.pyi        # hand-written detailed stub (preserved by builds)
```

`__init__.pyi` is never generated by alloconda, so it is a good place for
package-level re-exports, `type` aliases, and generics. For example:

```python
# python/mypkg/__init__.pyi
from collections.abc import AsyncIterator, Awaitable
from typing import TypeAlias

from ._native import AsyncStream as AsyncStream
from ._native import AwaitableValue as AwaitableValue

ByteString: TypeAlias = bytes | bytearray | memoryview
AsyncReadable: TypeAlias = AsyncIterator[bytes] | Awaitable[bytes]
# Python 3.12+ stubs may also use: type ByteString = bytes | bytearray | memoryview
```

For a complex async binding, the Zig handlers typically accept or return
`py.Object` when they carry futures, awaitables, or custom classes. For example:

```zig
const StreamState = struct {
    limit: i64 = 0,
    current: i64 = 0,
};

const AsyncStream = py.Class("AsyncStream", "An async stream.", .{
    .__init__ = py.method(streamInit, .{ .args = &.{"chunks"} }),
    .__aiter__ = py.method(streamAiter, .{}),
    .__anext__ = py.method(streamAnext, .{}),
    .read = py.method(streamRead, .{ .args = &.{"limit"} }),
}).withPayload(StreamState);

fn streamInit(self: py.Object, chunks: py.Object) !void {
    _ = chunks;
    const state = try AsyncStream.payloadFrom(self);
    state.* = .{};
}

fn streamAiter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn streamAnext(self: py.Object) !py.OwnedObject {
    return streamAwaitable(self);
}

fn streamRead(self: py.Object, limit: i64) !py.OwnedObject {
    _ = limit;
    return streamAwaitable(self);
}

fn streamAwaitable(self: py.Object) !py.OwnedObject {
    // Replace with a Future or custom awaitable from your async runtime.
    return self.incref();
}
```

The generated stub can only describe the declared Zig types, so the
`py.Object` parameters and async slots become `Any`/`Self` unless a handler
sets `.returns`:

```python
# Generated by alloconda. Do not edit.
from typing import Any, Self

class AsyncStream:
    def __init__(self, chunks: Any) -> None: ...
    def __aiter__(self) -> Self: ...
    def __anext__(self) -> Any: ...
    def read(self, limit: int) -> Any: ...
```

Set `.returns` on `streamAnext` or `streamRead` (for example
`.returns = "Awaitable[bytes]"`) to emit an explicit annotation verbatim, but
generated stubs automatically import `Any`, `Self`, and `Iterable` when those
names appear in annotations; they do not synthesize
`Awaitable`/`AsyncIterator` imports or custom type aliases. Keep the generated
artifact for reference, and
ship a hand-written `_native.pyi` (with `py.typed`) when consumers need precise
async types. The stub below also illustrates an `AwaitableValue` class and a
generic `decode` binding that are not shown in the Zig excerpt:

```python
# python/mypkg/_native.pyi
from collections.abc import AsyncIterator, Awaitable, Generator
from typing import Any, Self, TypeAlias, TypeVar

# Python 3.12+ PEP 695 syntax is also valid in stubs:
# type ByteString = bytes | bytearray | memoryview
ByteString: TypeAlias = bytes | bytearray | memoryview

_T = TypeVar("_T")

class AwaitableValue:
    def __init__(self, value: int) -> None: ...
    def __await__(self) -> Generator[Any, Any, int]: ...
    def __iter__(self) -> Self: ...
    def __next__(self) -> int: ...

class AsyncStream:
    def __init__(self, chunks: AsyncIterator[ByteString]) -> None: ...
    def __aiter__(self) -> AsyncIterator[bytes]: ...
    def __anext__(self) -> Awaitable[bytes]: ...
    def read(self, limit: int) -> Awaitable[bytes]: ...

def decode(cls: type[_T], data: ByteString) -> _T: ...
```

Hand-written stubs are expected when:

- a handler returns `py.Object` for an async awaitable/future, custom class,
  protocol object, or generic value and consumers need a precise type;
- the API exposes library-defined `type` aliases, `TypeVar` generics,
  `Protocol`/`TypedDict` types, or union aliases;
- instance attributes are assigned dynamically through `self.setAttr(...)`, or
  `py.buffer` slots/raw method tables are part of the public surface;
- nested submodules need standalone package-style `.pyi` files or an
  `__init__.pyi` for re-exports and aliases.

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

### Supported binding forms

`MethodOptions` fields are accepted only by the binding forms that can honor
them. Unsupported combinations are compile errors.

| Binding form | Definition and receiver | Supported `MethodOptions` | `.py_self` |
|--------------|------------------------|--------------------------|------------|
| Function | `py.function(fn, .{...})`; no receiver | `.name`, `.doc`, `.returns`, `.args` (names, `/`, `*`, `*args`, `**kwargs`), `.defaults`, `.options_param`, `.options_positional`, `.bytes`; `.module_state` for module-level state injection | No |
| Instance method | `py.method(fn, .{...})`; `self: py.Object`/`?py.Object` or `*Payload` | `.name`, `.doc`, `.returns`, `.args`, `.defaults`, `.options_param`, `.options_positional`, `.bytes`; `.py_self` with a `*Payload` receiver | Yes, with `*Payload` only |
| Class method | `py.classmethod(fn, .{...})`; `cls: py.Object` or `?py.Object` | `.name`, `.doc`, `.returns`, `.args`, `.defaults`, `.options_param`, `.options_positional`, `.bytes` | No |
| Static method | `py.staticmethod(fn, .{...})`; no receiver | `.name`, `.doc`, `.returns`, `.args`, `.defaults`, `.options_param`, `.options_positional`, `.bytes` | No |
| `__init__` | Must be `py.method`; instance receiver (`self: py.Object`/`?py.Object` or `*Payload`); name fixed | `.doc`, `.returns`, `.args`, `.defaults`, `.options_param`, `.options_positional`, `.bytes`; `.py_self` with `*Payload` | Yes, with `*Payload` only |
| `__new__` | Must be `py.classmethod`; `cls: py.Object` or `?py.Object`; name fixed | `.doc`, `.returns`, `.args`, `.defaults`, `.options_param`, `.options_positional`, `.bytes` | No (classmethod) |
| `__call__` | Must be `py.method`; instance receiver (`self: py.Object`/`?py.Object` or `*Payload`); name fixed | `.doc`, `.returns`, `.args`, `.defaults`, `.options_param`, `.options_positional`, `.bytes`; `.py_self` with `*Payload` | Yes, with `*Payload` only |
| Property (`py.property`) | `py.property(.{ .doc, .get, .set, .del })`; each handler is an instance `py.method` with fixed `(self)`/`(self, value)`/`(self)` or `*Payload` receiver | Property accepts `.doc`, `.get`, `.set`, `.del`; getter `py.method` handlers accept `.returns`, and getter/setter `py.method` handlers accept `.bytes`; handlers are fixed-arity and reject `.args` markers/variadic captures, `.defaults`, `.options_param`, `.options_positional`, and `.py_self` | No |
| Fixed-arity dunder slots | `py.method` on an instance; exact handler arity; name fixed | `.doc`, `.returns`, `.bytes`, and optional plain `.args` names matching the arity (no `/`/`*` markers or variadic captures); `.defaults`, `.options_param`, `.options_positional`, and `.py_self` are rejected | No |
| Options parameter | Trailing named struct parameter with `.options_param = true` on a function, method, classmethod, staticmethod, `__init__`, `__new__`, or `__call__` | `.options_param = true`; fixed parameters are described by `.args`/`.defaults`; `.bytes` applies to fixed args, options fields, and the return value; options fields are keyword-only by default, or positional-or-keyword in declaration order with `.options_positional = true` | Inherits the receiver rules; rejected on properties and fixed-arity dunders |

Notes:

- `.name` renames ordinary `PyMethodDef` bindings (`py.function`, `py.method`,
  `py.classmethod`, `py.staticmethod`). Slot-bound names (`__init__`, `__new__`,
  `__call__`, and fixed-arity dunders) are fixed by the Python protocol and
  should not be renamed with `.name`. `.doc` is accepted on all `MethodOptions`
  bindings and is emitted in generated stubs; property docstrings use
  `py.property(.{ .doc = ... })`.
- `.module_state = true` is accepted only on module-level `py.function`
  bindings and injects the module's per-module state pointer (`Module.withState`)
  as a hidden first `*State` parameter. It is excluded from `.args`,
  `.defaults`, and generated stub parameters; combining it with `.py_self` or
  another binding form is a compile error.
- `.returns` sets the Python return annotation emitted in generated stubs and
  has no runtime effect. It is accepted on all `MethodOptions` bindings and
  emitted verbatim; use it for object-returning methods and properties or to
  override derived annotations and built-in dunder defaults (`__repr__`/`__str__`
  render `str` when returning `py.Object`, comparisons render `bool`,
  self-returning dunders render `Self`, and `__new__` renders `Self`). For
  properties, set `.returns` on the getter's `py.method` options; setter
  annotations still derive from the setter value parameter and render `-> None`.
  The value must be a non-empty single-line Python type expression; generated
  stubs do not synthesize imports for names it references.
- `.bytes = true` opts the binding into mapping byte slices (`[]u8`,
  `[]const u8`, and sentinel variants) to and from Python `bytes` instead of
  the default `str`. The flag applies to parameters, return values, string
  defaults for byte-slice parameters, nested tuple/array/struct fields,
  options-struct fields, and generated stub annotations; it has no effect on unrelated types. Without
  `.bytes`, existing `str` behavior is unchanged. Properties set `.bytes` on
  each handler's `py.method` options (for example the getter and setter).
  Outside bindings, use `py.fromPyBytes`, `py.fromPyAllocBytes`, and
  `py.toPyBytes`; `py.fromPy`, `py.fromPyAlloc`, and `py.toPy` remain on the
  default `str` mapping.
- `__init__` and `__call__` are instance bindings, so they must use `py.method`;
  `__new__` is a class binding and must use `py.classmethod`. Property handlers
  and fixed-arity dunders must also use `py.method`.
- Fixed-arity dunder/slot bindings include `__del__`, `__repr__`, `__str__`,
  `__hash__`, `__iter__`, `__next__`, `__await__`, `__aiter__`, `__anext__`,
  the slot-only `__send__` (`Py_am_send`, skipped in stubs), attribute and
  descriptor hooks (`__getattribute__`, `__getattr__`, `__setattr__`,
  `__delattr__`, `__get__`, `__set__`, `__delete__`), mapping/sequence hooks
  (`__getitem__`, `__setitem__`, `__delitem__`, `__len__`, `__contains__`),
  rich comparisons, and numeric/in-place slots (`__add__`, `__iadd__`, and
  related operators). Dunders that are not wired to slots (for example
  `__enter__`, `__exit__`, `__aenter__`, `__aexit__`, or `__format__`) are
  ordinary method-table entries and accept the normal `py.method` options.
- `py.buffer(.{ ... })` is a separate buffer-protocol slot API, not a
  `MethodOptions` binding; its handlers are plain functions with the receiver
  and signature documented under [Buffer protocol slots](#buffer-protocol-slots).

#### Stub return annotations

`MethodOptions.returns` provides an explicit Python return annotation for
stub generation. It has no runtime effect and is emitted verbatim in the
generated `.pyi` file:

```zig
fn getToken(self: py.Object) !py.OwnedObject {
    return self.getAttr("token");
}

fn getLabel(self: py.Object) !?[]const u8 {
    return null;
}

.token = py.method(getToken, .{
    .doc = "Return the active token.",
    .returns = "Token",
}),
.label = py.method(getLabel, .{ .returns = "str | None" }),
.token_prop = py.property(.{
    .doc = "Active token.",
    .get = py.method(getToken, .{ .returns = "Token" }),
}),
```

For a property, only the getter annotation is affected: the getter's
`.returns` value overrides the annotation derived from its Zig return type
(including `py.Object` properties), while the setter keeps its derived value
annotation and `-> None` return. `.returns` also takes precedence over the
built-in dunder rules, such as rendering `__repr__`/`__str__` returning
`py.Object` as `str` and standard self-returning dunders as `Self`.

Use a standard Python type expression that is available in the generated stub,
for example a built-in name, a union such as `"str | None"`, or a class defined
in the same module's stub. Generated stubs do not synthesize imports or type
aliases for explicit annotations; hand-written `.pyi` stubs remain the escape
hatch for precise object graphs, imported types, protocols, aliases, and
generics.

#### `.py_self` restrictions

`.py_self = true` is available only for an instance `py.method` binding whose
first parameter is a `*Payload` receiver and whose second parameter is
`py.Object` or `?py.Object`: `fn(state: *Payload, py_self: py.Object, ...)`.
This covers ordinary instance methods and the instance slots `__init__` and
`__call__` on payload classes. It is rejected at compile time for:

- `py.function`, `py.classmethod`, and `py.staticmethod` (there is no `*Payload`
  instance receiver); `__new__` is a classmethod and also rejects `.py_self`;
- property getters, setters, and deleters;
- all fixed-arity dunder slots, including `__del__`, comparisons, item/attribute
  hooks, and async slots.

Properties and fixed-arity dunders that need payload access should use a direct
`*Payload` receiver instead. The hidden `py_self` parameter is not part of the
Python-visible arguments, `.args`, or `.defaults`; without `.py_self = true`, a
second `py.Object` parameter is a normal visible argument. When `.options_param`
is also enabled, both hidden receivers (`*Payload` and `py_self`) are skipped
before locating the trailing options struct.

#### Options-parameter interactions

`options_param = true` works with `py.function`, `py.method`, `py.classmethod`,
`py.staticmethod`, `__init__`, `__new__`, and `__call__`. It is rejected at
compile time on all fixed-arity dunder slots (including `__del__`) and on
property handlers.

- The trailing Python-visible handler parameter must be a named (non-tuple)
  struct; its non-`comptime` fields become keyword-only Python arguments in
  declaration order, or positional-or-keyword parameters in declaration order
  when `.options_positional = true`. An empty options struct is allowed.
- `.args` describes only the fixed parameters before the options struct, and
  `.defaults` applies only to those fixed parameters. `.args` still supports
  `/`, `*`, `*args`, and `**kwargs` for fixed parameters, and `.defaults`
  continues to map to trailing fixed parameters.
- A fixed `**kwargs` capture receives only keywords that match neither a fixed
  parameter nor an options field. In keyword-only mode extra positional
  arguments always belong to a fixed `*args` capture (when present), never to
  options fields; in positional mode fixed positional parameters are filled
  first, then options fields, and only remaining positionals go to `*args`.
- Options field names must be valid Python identifiers and cannot duplicate a
  fixed parameter name; duplicates are compile errors. Missing required fields
  raise `TypeError: missing required keyword argument '...'` in keyword-only
  mode and `TypeError: missing required argument '...'` in positional mode;
  unknown keywords raise `TypeError: unexpected keyword argument '...'` unless
  captured by the fixed `**kwargs`.
- Options fields support the normal `fromPy` conversions (scalars, optionals,
  `py.Maybe(T)` omitted-vs-`None` sentinels, nested named structs from dicts,
  tuple structs, fixed arrays, and supported wrapper types).
  Pointer/reference fields other than `[]const u8`/`[:0]const u8`, non-byte
  slices requiring an allocator, and unsupported wrapper types are compile
  errors naming the field. `comptime` fields are skipped.
- Optional fields without an explicit Zig default default to `None`; explicit
  `None` maps to `null` even when the field has a non-null default. A
  `py.Maybe(T)` field without a default instead maps omission to `.unset` and
  explicit `None` to `.none`, even when a Zig default `.value(...)` is present.
  Generated stubs render options fields as keyword-only parameters by default,
  or positional-or-keyword parameters with `.options_positional = true`, with
  annotations and defaults from the struct.

### Default argument values

Pass `.defaults` to give trailing parameters default values. `py.default(...)`
builds a comptime `DefaultValue` from `null` (Python `None`), a bool, a signed
or unsigned integer, a float, a string slice/literal, a Zig enum value, or a
Zig tuple literal. Byte defaults use `py.defaultBytes(...)` (or a non-sentinel
byte array/pointer):

```zig
const Mode = enum { fast, slow };
const Pair = struct { i64, []const u8 };

fn example(mode: Mode, pair: Pair, data: []const u8, count: i64) !py.OwnedTuple {
    return py.Tuple.from(.{ @tagName(mode), pair[0], pair[1], data, count });
}

.example = py.function(example, .{
    .args = &.{ "mode", "pair", "data", "count" },
    .defaults = &.{
        py.default(Mode.fast),       // Python str tag name "fast"
        py.default(.{ 1, "x" }),     // Python tuple (1, "x")
        py.defaultBytes("raw\x00"), // Python bytes b"raw\x00"
        py.default(1),
    },
}),
```

Supported default categories and representation:

- **Bytes:** `py.defaultBytes(data)` creates an explicit Python `bytes`
  default; byte-array literals (`[N]u8` / non-sentinel `*const [N]u8`) also map
  to `bytes`, while string literals and slices (`[]const u8`, `[:0]const u8`,
  `*const [N:0]u8`) remain `str`. Existing `.string` defaults still materialize
  as `bytes` for byte-slice parameters on bindings with `.bytes = true`.
  Explicit bytes defaults are valid for bytes-mapped byte slices and bytes-like
  wrappers (`py.Bytes`, `py.OwnedBytes`, `py.BytesView`, `py.Buffer`,
  `py.StrOrBytes`, `py.OwnedByteArray`), as well as `py.Object` /
  `py.OwnedObject`.
- **Enums:** Zig enum values map to Python `str` using their tag name (the same
  mapping used by `fromPy`/`toPy` enum conversions, where Python passes tag
  names and unknown names raise `TypeError`). Enum defaults work for Zig enum
  parameters, non-bytes string parameters, and `py.Object` / `py.OwnedObject`.
- **Tuples:** Zig tuple literals and tuple struct values build Python tuples
  recursively. Tuple defaults are validated against tuple-struct and fixed
  array parameter types (including element count and each element type),
  `py.Tuple` / `py.OwnedTuple`, and `py.Object` / `py.OwnedObject`. Nested
  tuples, optional elements, enums, strings, and bytes defaults may be nested
  inside tuples.
- **Options structs:** Zig field defaults on options structs use the same enum
  (`str` tag name), tuple, optional, and bytes-aware formatting for runtime
  values and generated stubs.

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
them passes `null`. The same distinction applies to enum, bytes, and tuple
defaults: an omitted argument uses the default, while an explicitly passed
`None` maps an optional parameter to `null`.

### Omitted vs explicit `None`: `py.Maybe(T)`

Optional `?T` parameters collapse an omitted argument and an explicit Python
`None` into the same Zig `null`. To distinguish both from a supplied value,
use the opt-in three-state `py.Maybe(T)` type (and the exported `py.Unset` /
`py.unset` sentinel):

```zig
const ConnectOptions = struct {
    server_name: py.Maybe([]const u8),           // omitted -> .unset
    trust: py.Maybe(py.Object),                  // explicit None -> .none
    timeout: py.Maybe(f64) = .{ .value = 30.0 }, // omitted -> .value(30.0)
};

fn connect(server_name: py.Maybe([]const u8), opts: ConnectOptions) void {
    switch (server_name) {
        .unset => {},       // argument omitted
        .none => {},        // explicit Python None
        .value => |name| _ = name,
    }
    _ = opts;
}
```

`py.Maybe(T)` is a tagged union with three states and small helpers:

- `.unset`: argument not supplied (no default), or a manual conversion passed
  a null object pointer.
- `.none`: Python `None` was supplied explicitly.
- `.value: T`: a non-`None` Python value converted to `T`.
- Methods: `isUnset()`, `isNone()`, `get()`, `getOr(fallback)`,
  `fromOptional(?T)`, and `toOptional()`. `get()`/`toOptional()` return `null`
  for both `.unset` and `.none`.

`py.Maybe(T)` works as a fixed binding parameter type, an options-struct field
type, a return type, and with the manual conversion helpers:

- Fixed parameters and options fields without a default accept omission: an
  omitted argument produces `.unset`, explicit `None` produces `.none`, and
  any other value produces `.value`. A `py.Maybe(T)` parameter or field is
  optional-like for positional ordering (it may be omitted), just like `?T`.
- With `.defaults`, omission applies the default: a non-`None` default
  produces `.value(default)`, while `py.default(null)` produces `.none`.
  Explicit Python `None` still produces `.none`. For options structs, a Zig
  field default can be `.unset`, `.none`, or `.{ .value = ... }`; omitted uses
  the field default while explicit `None` still produces `.none`.
- `py.Maybe(py.Object)` is the clean replacement for the old `??py.Object`
  non-null-default binder trick: `.value` holds a borrowed `py.Object` for any
  non-`None` object, `.none` records explicit `None`, and `.unset` records
  omission. Nested payloads convert through normal `fromPy` rules (for example
  `py.Maybe(?[]const u8)` or `py.Maybe(py.Tuple)`).
- Return values: `.unset` and `.none` convert to Python `None`, and `.value`
  converts the payload through the normal return conversion. Generated stubs
  render `py.Maybe(T)` as `T | None` (or `Any | None` for `py.Object`) with a
  `= None` default when no explicit default is present; an options field
  defaulted to `.value(x)` renders `= x`, while `.unset`/`.none` render
  `= None`. Python stubs cannot express a three-state default, so the stub is
  intentionally the same as an optional parameter.
- Manual binders: `py.fromPy(py.Maybe(T), obj)` (also `fromPyBytes`,
  `fromPyAlloc`, and `fromPyAllocBytes`) returns `.unset` when `obj` is `null`,
  `.none` when `obj` is Python `None`, and `.value` for any other object.
  `py.toPy(py.Maybe(T), value)` maps `.unset` and `.none` to Python `None` and
  `.value` to the converted payload. `py.Maybe(T)` is a Zig-side type only; it
  does not introduce a runtime sentinel object visible to Python.

Limitations and notes:

- Existing `?T` parameters/fields keep their two-state behavior; only types
  explicitly written as `py.Maybe(T)` opt into omitted vs `None` tracking.
- The payload `T` is normally non-optional. An optional payload such as
  `py.Maybe(?[]const u8)` is accepted, but explicit `None` is still classified
  as `.none` and non-`None` values become `.value`; code that wants a plain
  two-state optional should use `?T`.
- `py.Maybe(T)` is supported for fixed parameters, options fields, returns,
  and public conversion helpers. Variadic capture types (`*args`/`**kwargs`)
  and fixed-arity dunder slot arguments still use their existing types.
- `comptime` options fields are skipped as usual; a `py.Maybe(T)` options
  field with a Zig default must be written as a comptime value (`.unset`,
  `.none`, or `.{ .value = ... }`).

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
  not Python keywords). With `.options_positional = true` they are also
  accepted positionally in declaration order, as described below.
- Field types use the normal `fromPy` conversion rules, including nested
  structs from dicts, tuple structs, arrays, optionals, `py.Maybe(T)`, strings,
  and wrapper types. Pointer/reference fields (other than
  `[]const u8`/`[:0]const u8`), non-byte slices requiring an allocator, and
  wrapper types unsupported by `fromPy` are rejected at compile time with the
  field name.
- Zig field defaults (`field: T = value`) become Python defaults and are used
  when the keyword is omitted. Fields without a default are required unless
  their type is optional (`?T`) or `py.Maybe(T)`: omitting an optional field
  without an explicit default passes `null` (Python `None`), while omitting a
  `py.Maybe(T)` field produces `.unset`. Explicitly passing `None` maps to
  `null` for any optional field, including one with a non-null default, and to
  `.none` for a `py.Maybe(T)` field.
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

#### Positional-or-keyword options fields (`.options_positional`)

By default options fields are keyword-only. Set
`MethodOptions.options_positional = true` alongside `.options_param = true`
to make the same fields positional-or-keyword in declaration order:

```zig
const ConnectOptions = struct {
    host: []const u8,
    port: u16 = 5432,
    server_name: ?[]const u8 = "default",
    trust: bool = true,
};

fn connect(opts: ConnectOptions) !void {
    _ = opts;
}

.connect = py.function(connect, .{
    .options_param = true,
    .options_positional = true,
}),
// Python signature:
// def connect(host: str, port: int = 5432,
//             server_name: str | None = "default",
//             trust: bool = True) -> None
```

Callers can now use either form, including mixed positional and keyword
arguments; duplicate values for a field raise `TypeError: got multiple values
for argument '...'`:

```python
connect("localhost")                         # defaults
connect("localhost", 5432, None, False)       # positional
connect("localhost", port=6432, trust=False)  # mixed
connect("localhost", host="other")            # TypeError: duplicate 'host'
```

Positional option fields are inserted into the Python signature after the
fixed positional parameters and before any fixed `*`/`*args` keyword-only
section or `**kwargs` capture. With `.args = &.{ "a", "*args", "b", "**kwargs" }`
and options fields `tag = "tag"` and `count = 1`, the signature is
`def f(a, tag="tag", count=1, *args, b=<default>, **kwargs)`: positional
arguments fill `a`, then `tag`, then `count`, and any remaining positional
values are captured by `*args` (as in Python). Keyword-only fixed parameters
such as `b` stay keyword-only. With a bare `*` marker, options fields are
inserted before the `*` and fixed keyword-only parameters after it remain
keyword-only. When `.args` is omitted, fixed parameters remain positional-only
(`arg0, /`) and options fields follow as positional-or-keyword parameters.

Rules and interactions:

- `.options_positional = true` requires `.options_param = true` and works with
  the same binding forms as `.options_param`; properties and fixed-arity dunder
  slots reject it at compile time.
- Required/default/optional ordering follows Python's positional rules: a
  required (non-optional, non-defaulted) fixed positional or options field may
  not follow any optional or defaulted one; such a declaration is a compile
  error (`optional or defaulted parameters must be trailing`). Optional `?T`
  and `py.Maybe(T)` fields are defaultable, as are fields with a Zig default.
  Keyword-only fixed parameters after `*`/`*args` are not part of this
  positional ordering and may be required.
- Missing required option fields in positional mode raise `TypeError: missing
  required argument '...'` (keyword-only mode keeps `missing required keyword
  argument '...'`). Passing too many positional arguments names the first
  fixed keyword-only parameter when one exists, otherwise reports an argument
  count error; extra positionals are captured by a fixed `*args` when present.
- Fixed `.args` duplicate/positional-only/keyword-only rules are unchanged;
  options field names still cannot duplicate fixed parameter names, and
  `**kwargs` still receives only keywords matching neither fixed parameters
  nor options fields.
- Generated stubs place positional-or-keyword options fields in declaration
  order without a preceding `*`, before any `*args`/`*` keyword-only section
  and before `**kwargs`, with defaults and annotations derived from the struct
  fields. Keyword-only mode remains the default when `.options_positional` is
  `false` or omitted.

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
fn box_add(state: *BoxState, py_self: py.Object, delta: i64) !py.OwnedObject {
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
- `Object.isInstance(py_type) PyError!bool` accepts a borrowed or owned
  wrapper (or raw `*c.PyObject`) holding any runtime Python type object (or
  tuple of types), including stdlib types and Zig classes, using
  `PyObject_IsInstance`. Non-type arguments raise `TypeError`, and errors from a
  custom `__instancecheck__` propagate.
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
serialized automatically). CPython's default `object.__getstate__` rejects
classes whose `tp_basicsize` exceeds its computed `__dict__`/`__slots__` size,
so classes with inline payloads raise `TypeError: cannot pickle ...` unless
they define custom `__getstate__`/`__setstate__` methods; ABI3 builds targeting
Python 3.11–3.14 also reserve a trailing finalization byte for `__del__`
classes, which triggers the same check. Declaring an explicit `__dict__` member
in the class methods struct suppresses the automatic descriptor.

### No-dict (slots-only) classes

Call `.withNoDict()` (or its alias `.withSlots()`) on a `py.Class`/`py.BaseClass`
result to disable per-instance dictionaries. This is the preferred layout for
high-volume wrapper classes (tokens, nodes, events, small value objects) where
instances are allocated in large numbers and dynamic attributes are not needed:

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
raises `TypeError`, matching Python `__slots__` behavior. Methods, properties,
`Class.payloadFrom` / `payloadFromOrNull`, direct `*Payload` receivers,
`Class.new()` / `newWithPayload()`, and payload GC hooks continue to work.
Classes keep the default dict-enabled behavior unless `.withNoDict()` is used.

#### Instance size and `__basicsize__` expectations

No-dict classes omit per-instance dictionary storage. On 64-bit targets:

- The header before inline payload storage is `@sizeOf(py.c.PyObject)` = 16
  bytes on every supported Python version (3.11–3.15). Payload storage starts
  at `alignForward(16, @alignOf(Payload))`, so a normally aligned payload starts
  at byte 16. `__basicsize__` is the payload offset plus `@sizeOf(Payload)`;
  without a payload it is 16 bytes. ABI3 builds targeting Python 3.11–3.14
  with `__del__` reserve one trailing finalization byte, so expect
  `__basicsize__` to be one byte larger; ABI3 builds targeting Python 3.15+ use
  `PyObject_CallFinalizerFromDealloc` and do not reserve the extra byte.
- On Python 3.11 (and in ABI3 builds), dict-enabled classes store an inline
  `__dict__` pointer in the object header, so their base is 24 bytes on 64-bit
  targets and payload storage starts after that aligned offset. A no-dict class
  removes that 8-byte header penalty as well as the runtime dictionary.
- On Python 3.12+ non-ABI3 builds, dict-enabled classes use managed dicts and
  have the same 16-byte header before payload storage as no-dict classes, so
  `__basicsize__` can be equal for the same payload. The memory win is still
  real: no-dict instances omit `Py_TPFLAGS_MANAGED_DICT` and its managed-dict
  preheader/values storage, avoid the per-instance dictionary allocation, and
  are non-GC when their payload has no GC hooks. Compare with `sys.getsizeof`
  or total allocation rather than only `__basicsize__` on 3.12+.
- `sys.getsizeof` includes the 16-byte GC header on 64-bit CPython for
  GC-tracked instances. A non-GC no-dict instance reports `sys.getsizeof(obj) ==
  __basicsize__`; a GC-tracked no-dict instance (payload `traverse`/`clear`
  present) reports 16 bytes more before any payload-owned external memory.
  Dict-enabled instances additionally carry managed-dict/dict storage.
- The no-dict layout is stable across Python 3.11–3.15 on a given architecture
  (aside from the pre-3.15 ABI3 `__del__` byte), so `Class.__basicsize__`
  assertions are predictable across the supported target range. For example, a
  class with a 16-byte header and an 80-byte inline payload reports
  `Token.__basicsize__ == 96` on 64-bit targets.

#### GC tracking, payloads, and Python versions

A no-dict class is GC-tracked only when its payload defines `traverse`/`clear`
(in all builds, including ABI3); otherwise it allocates as a plain non-GC
object. When `traverse` and `clear` are present, the type is GC-tracked on
every supported Python version, including 3.11 and no-dict classes without
managed dicts: it installs `tp_traverse`, `tp_clear`, and `tp_free`
(`PyObject_GC_Del`) and visits the type, the (empty) instance dict, and the
payload. ABI3 builds resolve `tp_free` through the stable
`PyType_GetSlot(type, Py_tp_free)` call, so non-GC no-dict ABI3 classes use
`PyObject_Free` just like non-ABI3 builds; dict-enabled ABI3 classes remain
GC-tracked to traverse their inline instance dict. The usual payload lifecycle
rules still apply (define `deinit` plus `traverse`/`clear` when the payload owns
Python references; `tp_clear` may run before `deinit`, so make `clear`
idempotent and `deinit` safe after `clear`).

Payload layout for `.withNoDict()`/`.withSlots()` classes is used consistently
by `payloadFrom`, `payloadFromOrNull`, `new()`, `newWithPayload()`, direct
`*Payload` receivers, properties, buffer handlers, and lifecycle hooks. The
checked payload receiver verifies the instance size (`tp_basicsize`, or
`__basicsize__` under the limited API) and raises `TypeError` instead of
reading out of bounds. Python subclasses follow normal Python rules: a subclass
without `__slots__` gets its own instance dictionary (and is GC-tracked by
CPython), while `class Sub(Base): __slots__ = ()` remains dict-free; the
inherited payload stays at the base class's layout offset and the subclass
`__basicsize__` grows from there.

#### High-volume wrapper example

A compact `Token`-style wrapper with an owned source reference and scalar
fields:

```zig
const TokenState = struct {
    source: ?py.OwnedObject = null,
    start: u64 = 0,
    end: u64 = 0,
    line: u32 = 0,
    column: u32 = 0,
    kind: u32 = 0,
    flags: u32 = 0,
    hash: u64 = 0,
    index: u64 = 0,
    extra: u64 = 0,

    pub fn init(self: *TokenState) void {
        self.* = .{};
    }

    pub fn deinit(self: *TokenState) void {
        py.clearOptional(&self.source);
    }

    pub fn traverse(self: *TokenState, visitor: py.Visitor) bool {
        return visitor.visitOptional(self.source);
    }

    pub fn clear(self: *TokenState) void {
        py.clearOptional(&self.source);
    }
};

const Token = py.BaseClass("Token", "Compact token wrapper.", .{
    .kind = py.property(.{
        .doc = "Token kind.",
        .get = py.method(tokenKind, .{}),
    }),
    .source = py.property(.{
        .doc = "Optional source object.",
        .get = py.method(tokenSourceGet, .{}),
        .set = py.method(tokenSourceSet, .{}),
    }),
}).withSlots().withPayload(TokenState);

fn tokenKind(state: *TokenState) u32 {
    return state.kind;
}

fn tokenSourceGet(state: *TokenState) ?py.OwnedObject {
    if (state.source) |obj| return obj.incref();
    return null;
}

fn tokenSourceSet(state: *TokenState, value: ?py.Object) void {
    const next = if (value) |obj| obj.incref() else null;
    py.clearOptional(&state.source);
    state.source = next;
}
```

On 64-bit CPython 3.11–3.15, check the layout and the `__slots__`-style
behavior from Python:

```python
import sys

token = Token()
token.source = b"input"
assert Token.__basicsize__ == 96  # 16-byte header + 80-byte payload (64-bit)
assert sys.getsizeof(token) == 112  # + 16-byte GC header (traverse/clear present)
assert not hasattr(token, "__dict__")

# Dynamic attributes are rejected, just like __slots__.
try:
    token.extra = 1
except AttributeError:
    pass
```

If the payload stores only scalar data and owns no Python references, omit
`traverse`/`clear` (and `deinit` if there is nothing to release) to keep the
class non-GC and avoid the 16-byte GC header; add the hooks as soon as the
payload stores an owned `py.Object` or other owning wrapper so cycles can be
collected. Use `class Sub(Token): __slots__ = ()` when a Python subclass should
remain dict-free.

### Payload lifecycle and GC hooks

Payload types can opt into lifecycle hooks by exposing public declarations with
these signatures:

```zig
const State = struct {
    child: ?py.OwnedObject = null,

    pub fn init(self: *State) void {
        self.* = .{};
    }

    pub fn deinit(self: *State) void {
        py.clearOptional(&self.child);
        self.* = undefined;
    }

    pub fn traverse(self: *State, visitor: py.Visitor) bool {
        return visitor.visitOptional(self.child);
    }

    pub fn clear(self: *State) void {
        py.clearOptional(&self.child);
    }
};
```

- Hook declarations must be `pub`; private declarations are ignored. The names
  `init`, `deinit`, `traverse`, and `clear` are reserved on payload types.
  Declaring `init`, `deinit`, or `clear` with a signature other than
  `fn (*Payload) void`, or `traverse` with an unsupported signature, is a
  compile error. Supported `traverse` signatures are:
  - `fn (*Payload, py.Visitor) bool`: use `visitor.visit(...)` /
    `visitor.visitOptional(...)`; `true` continues traversal and `false`
    reports a failed visit.
  - `fn (*Payload, py.Visitor) py.VisitError!void`: use
    `try visitor.visitOrError(...)` / `try visitor.visitOptionalOrError(...)`.
  - Raw compatibility form `fn (*Payload, py.VisitProc, py.VisitArg) c_int`:
    use `py.visit(...)` / `py.visitOptional(...)` and propagate the visit
    return code. `py.VisitProc` aliases `c.visitproc` and `py.VisitArg`
    aliases `?*anyopaque`.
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
  Python subclasses are collected safely. In the `bool` and `!void` forms,
  `false` or `error.VisitFailed` maps to a nonzero traversal status; the raw
  form propagates its `c_int` result unchanged.
- A payload that owns Python references needs both `deinit` and
  `traverse`/`clear`. `traverse`/`clear` without `deinit` leaks on ordinary
  deallocation because GC hooks do not run when the last reference drops.
- When releasing owned Python references, clear or replace the payload field
  before releasing the old reference (`Py_CLEAR`/`Py_SETREF` order). A
  reentrant `__del__` can otherwise observe a dangling reference.
  `py.clearOptional(&slot)` implements this order for optional owning slots
  (`?py.OwnedObject`, `?py.OwnedList`, `?py.OwnedBytes`, and other optionals
  whose child is an owning wrapper or declares `deinit`): it copies the value
  out, sets the slot to null, then deinits the old value. Optionals of borrowed
  wrappers such as `?py.Object` are rejected at compile time because borrowed
  wrappers have no callable `deinit()`.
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
`PyAsyncMethods` table). Define the slot-only `.__send__` field to wire
`Py_am_send` (`sendfunc`). These fields are validated at comptime like other
fixed-arity dunder slots: each must be an instance `py.method` with a
`py.Object`, `?py.Object`, or `*Payload` receiver. `__await__`, `__aiter__`,
and `__anext__` are also emitted as Python methods; `.__send__` is slot-only
and is not added to the method table or generated stubs.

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

fn awaitableAwait(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn awaitableIter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn awaitableNext(self: py.Object) !i64 {
    const state = try AwaitableValue.payloadFrom(self);
    if (state.done) return py.raise(.StopIteration, "");
    state.done = true;
    const value_obj: py.OwnedObject = try .from(state.value);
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

fn counterAiter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn counterAnext(self: py.Object) !py.OwnedObject {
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

`__await__`, `__aiter__`, `__anext__`, and `.__send__` must be instance
`py.method` specs; invalid kinds, receivers, or signatures fail at comptime.

#### `Py_am_send` and `Object.send`

`Py_am_send` is the C-level send slot used by `PyIter_Send` and by Python's
`asyncio` C Task / coroutine `SEND` machinery to step awaitable iterators. Bind
it with the slot-only `.__send__` field. The handler takes `(self, value)`
where `value` converts through the normal argument rules (use `py.Object` or
`?py.Object` for an arbitrary sent object) and returns
`py.SendResult(T)` (optionally wrapped in `py.PyError!`):

```zig
const SendState = struct {
    value: i64,
    done: bool = false,
};

const SendAwaitable = py.Class("SendAwaitable", "Awaitable driven by am_send.", .{
    .__init__ = py.method(sendInit, .{ .args = &.{"value"} }),
    .__await__ = py.method(sendAwait, .{}),
    .__iter__ = py.method(sendIter, .{}),
    .__next__ = py.method(sendNext, .{}), // fallback for non-am_send paths
    .__send__ = py.method(sendStep, .{}),
}).withPayload(SendState);

fn sendInit(self: py.Object, value: i64) !void {
    (try SendAwaitable.payloadFrom(self)).* = .{ .value = value };
}

fn sendAwait(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn sendIter(self: py.Object) !py.OwnedObject {
    return self.incref();
}

fn sendNext(_: py.Object) !i64 {
    return py.raise(.RuntimeError, "am_send slot was bypassed");
}

fn sendStep(state: *SendState, _: py.Object) py.PyError!py.SendResult(?i64) {
    if (state.done) return .{ .returned = state.value };
    state.done = true;
    return .{ .yielded = null }; // PYGEN_NEXT: yield None, resume next step
}
```

`py.SendResult(T)` has two variants:

- `.yielded` maps to `PYGEN_NEXT` (the iterator yielded a value).
- `.returned` maps to `PYGEN_RETURN` (the iterator returned a value, such as
  an awaitable's final result).

Returning an error (`py.PyError!py.SendResult(T)`) maps to `PYGEN_ERROR`; the
result out-parameter is always a new reference owned by CPython. `T` converts
with the normal return conversion rules (including `py.Object`/`py.OwnedObject`,
primitives, optionals, and `void` -> `None`). The slot is ABI3-safe: alloconda
defines the callback typedef itself when `cpython/object.h`'s `sendfunc` is
hidden by `Py_LIMITED_API`, and uses the target's `Py_am_send` slot constant.

Step iterators directly from Zig with `Object.send(value)` (or
`py.ffi.PyIter.send(iter, value)` for the raw wrapper). `value` is borrowed
when it is a wrapper or raw pointer and is converted with a temporary
reference otherwise; it is never consumed. Python exceptions propagate as
`error.PythonError`. `Object.send` returns `py.SendOutcome`, an alias for
`py.SendResult(py.OwnedObject)`:

```zig
const outcome = try iter_obj.send(py.none());
switch (outcome) {
    .yielded => |value| {
        defer value.deinit();
        // PYGEN_NEXT: value is a new reference
    },
    .returned => |value| {
        defer value.deinit();
        // PYGEN_RETURN: value is the iterator's return value
    },
}
```

`py.ffi.PyIter.send` exposes the same operation at the FFI layer as
`PyIter.SendResult{ .kind, .value }`, where `kind` is `.yielded` or `.returned`
and `value` is a new `*py.c.PyObject` reference owned by the caller.

#### Async generator wrapper

`py.AsyncGenerator` (borrowed) and `py.OwnedAsyncGenerator` (owned) wrap Python
async generator objects (`types.AsyncGeneratorType`). Use
`Object.isAsyncGenerator()` for the runtime check, and `py.fromPy`/parameters
of type `py.AsyncGenerator` validate and borrow automatically. Helper methods
call the Python methods and return the resulting awaitable as a new owned
`py.OwnedObject`; alloconda does not drive the awaitable for you:

- `asend(value)` calls `asend()`, `anext()` calls `__anext__()`, and `aiter()`
  calls `__aiter__()`.
- `athrow(exc)` calls the modern single-argument `athrow()`; `athrowWithTraceback(typ, value, tb)`
  calls the legacy three-argument form.
- `aclose()` calls `aclose()`.
- `fromObject(obj)` borrows and validates; `fromObjectOwned(obj)` returns an
  owned wrapper. The usual `borrow`, `incref`, `toObject`, `toPyObject`,
  `intoObject`, and `deinit` ownership helpers are available.

```zig
fn collect_first(agen: py.AsyncGenerator) !py.OwnedObject {
    return agen.asend(py.none()); // returns an awaitable; await it in Python
}
```

#### Explicit asyncio integration

**Decision (#81):** alloconda remains protocol and plumbing only. It does not
run an event loop, start a background loop or thread, provide an async runtime,
or drive coroutines implicitly. This keeps extensions composable with Python's
`asyncio` and any other Python event loop and avoids hiding runtime policy from
the application.

From Zig handlers, use ordinary Python calls on the running loop:

- `asyncio.get_running_loop()` returns the loop for the current thread and
  raises `RuntimeError` when no loop is running. Do not call `asyncio.run()`
  from inside a running loop; reserve `asyncio.run()` for entry points that
  know no loop is active.
- `loop.create_task(coro)` / `asyncio.create_task(coro)` schedules a coroutine
  and returns a `Task`; `task.cancel()` requests cancellation and awaiting it
  raises `asyncio.CancelledError`.
- `loop.create_future()` creates a `Future` that can be returned to an awaiting
  coroutine; resolve it with `future.set_result(value)` or fail it with
  `future.set_exception(exc)`. Check `future.done()` / `future.cancelled()`
  before resolving (or clear `InvalidStateError`) so cancellation wins.
- `loop.call_soon(callback, *args)` schedules a callback on the next loop turn;
  `loop.call_later(delay, callback, *args)` returns a cancellable
  `TimerHandle`. Cancel timer handles during teardown.
- `loop.add_reader(fd, callback)` / `loop.add_writer(fd, callback)` register
  readiness callbacks; remove them with `remove_reader(fd)` / `remove_writer(fd)`
  before closing the fd or in payload teardown. Never close a loop obtained
  from `get_running_loop()`; asyncio owns it.

Cancellation caveats: cancellation is delivered through the Python task or
future, so a Zig handler that stores a Future must re-check `done()` /
`cancelled()` before resolving it and must release unregister callbacks/timers
in its payload `clear`/`deinit` hooks. A pending Future awaited by a task that
is cancelled is itself cancelled by asyncio. Do not block the loop inside
callbacks; release the GIL only around pure native work and call
`py.checkSignals()` after restoring it. The [Cookbook](cookbook.md#asyncio-io-integration)
walks through a complete `add_reader`/`add_writer`/`Future` payload example.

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
`py.Iterator`, `py.AsyncGenerator`/`py.OwnedAsyncGenerator`) instead of raw
CPython calls. Use `py.ffi.c` only when the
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
`PyObject_GetIter`/`PyIter_Next`, `Object.send()` wraps `PyIter_Send`, and
`Object.mappingItems()` wraps `PyMapping_Items`. In payload and module-state
`traverse` hooks, the preferred
form takes `visitor: py.Visitor` and returns `bool` or `py.VisitError!void`:
`visitor.visit(obj)` / `visitor.visitOptional(opt)` return `true` when
traversal should continue, while `visitor.visitOrError(obj)` /
`visitor.visitOptionalOrError(opt)` return `py.VisitError!void` for use with
`try`. The raw hook form and helpers remain fully supported:
`fn (*State, py.VisitProc, py.VisitArg) c_int` with
`py.visit(obj, visit, arg)` / `py.visitOptional(opt, visit, arg)` (which handle
the null callback check and propagate the visit return code). `py.VisitProc`
aliases `c.visitproc` and `py.VisitArg` aliases `?*anyopaque`.

`Object.callKw(args, kwargs)` and `Object.callMethodKw(name, args, kwargs)` call
with positional arguments from a tuple literal and keyword arguments from a
named struct literal (field names become keyword names; optional null fields
are omitted) or a `py.Dict`/`py.OwnedDict` or `py.Object`/`py.OwnedObject`
holding a dict. Arguments are not consumed, results are owned, and exceptions
propagate:

```zig
const parsed = try text.callMethodKw("split", .{}, .{ .sep = "," });
defer parsed.deinit();

const uuid_mod = try py.importModule("uuid");
defer uuid_mod.deinit();
const uuid_type = try uuid_mod.getAttr("UUID");
defer uuid_type.deinit();
const value = try uuid_type.callKw(.{}, .{ .bytes = raw_bytes });
defer value.deinit();
```

`Object.isInstance(py_type)` calls `PyObject_IsInstance` against any runtime
Python type object (or tuple of types) and returns `bool`, propagating
`TypeError` for non-types and errors from `__instancecheck__`. For
overflow-checked integer extraction, `Object.asI64Overflow()` and
`py.Long.asI64Overflow(obj)` return `py.LongOverflow` with `value: i64` and
`overflow: c_int` (0 in range, positive/negative on overflow, with no Python
exception set); non-int inputs raise `TypeError`. The lower-level
`py.ffi.PyObject.call(obj, args, kwargs)` wraps `PyObject_Call` directly.

### Interned names and fast method calls

`py.InternedName` wraps an interned Python `str` so repeated method calls avoid
allocating and decoding a temporary name string. `init(name)` requires the GIL
and returns an owning, move-only handle holding one strong reference;
`deinit()` releases it and also requires the GIL. Keep long-lived names in
module state or another owning payload (using `py.visitOptional` and
`py.clearOptional`), or release call-scoped names with `defer`. A handle is tied
to the interpreter that created it and must not outlive that interpreter or be
shared with another interpreter:

```zig
const Names = struct {
    done: ?py.InternedName = null,
    set_result: ?py.InternedName = null,

    pub fn init(self: *Names, module_obj: py.Object) py.PyError!void {
        _ = module_obj;
        self.* = .{
            .done = try .init("done"),
            .set_result = try .init("set_result"),
        };
    }

    pub fn traverse(self: *Names, visit: py.VisitProc, arg: py.VisitArg) c_int {
        const rc = py.visitOptional(self.done, visit, arg);
        if (rc != 0) return rc;
        return py.visitOptional(self.set_result, visit, arg);
    }

    pub fn clear(self: *Names) void {
        py.clearOptional(&self.done);
        py.clearOptional(&self.set_result);
    }

    pub fn deinit(self: *Names) void {
        py.clearOptional(&self.done);
        py.clearOptional(&self.set_result);
    }
};

fn complete(state: *Names, future: py.Object, value: py.Object) !void {
    const done = state.done orelse return py.raise(.RuntimeError, "missing state");
    const is_done = try future.callMethodObjNoArgs(&done);
    defer is_done.deinit();
    if (try is_done.isTrue()) return;
    const set_result = state.set_result orelse return py.raise(.RuntimeError, "missing state");
    const result = try future.callMethodObjOneArg(set_result, value);
    result.deinit();
}
```

- `Object.callMethodObj(name, args)` accepts a `py.InternedName` (by value or
  pointer), a `py.Object`/`py.OwnedObject` holding a `str`, or a raw
  `*py.c.PyObject` as the name object. The name is borrowed, not consumed, and
  no temporary name string is allocated for any arity. Empty and single-argument
  calls dispatch to the fast helpers; other arities use `PyObject_GetAttr` and
  `Object.call`.
- `Object.callMethodObjNoArgs(name)` and `Object.callMethodObjOneArg(name, arg)`
  mirror CPython's `PyObject_CallMethodNoArgs`/`PyObject_CallMethodOneArg` fast
  paths via `PyObject_VectorcallMethod` (available on Python 3.12+ and
  non-limited builds) with a `PyObject_CallMethodObjArgs` fallback for the
  Python 3.11 limited API. `arg` is not consumed: wrapper arguments are passed
  as borrowed pointers, while other Zig values are converted with a temporary
  reference.
- All helpers return an owned `py.OwnedObject`; missing methods, wrong
  argument counts, non-`str` names, and exceptions raised by the method
  propagate as `error.PythonError`. Use `callMethodKw` when keyword arguments
  are needed and `callMethod` for one-off string names.

The consuming setters `List.setOwned(index, value)` and
`Tuple.setOwned(index, value)` complement the non-consuming `set` helpers for
tight decoding loops. Wrapper values are consumed with `intoObject()`
semantics: an owned wrapper transfers its reference without an extra incref,
and a borrowed wrapper is incref'd once. CPython's `PyList_SetItem` and
`PyTuple_SetItem` steal the reference even on an out-of-range index error, so
the value is consumed on both success and error and must not be used or
`deinit()`ed afterwards. Non-wrapper values are converted with a fresh
reference; `set` remains non-consuming.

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
- A Zig `enum` converts to/from a Python `str` tag name (`@tagName` on return,
  `std.meta.stringToEnum` on input); unknown tag names raise `TypeError`.
  Enum field defaults render as Python string literals, and options-struct enums
  use the same mapping.
- `[]const u8`, `[]u8`, and sentinel variants keep their existing Python `str`
  mapping by default. Opt into Python `bytes` per binding with
  `MethodOptions.bytes = true`; this switches runtime parameter, return,
  nested-field, and stub annotations for byte slices. Standalone helpers
  `py.fromPyBytes(T, obj)`, `py.fromPyAllocBytes(T, obj, allocator)`, and
  `py.toPyBytes(T, value)` provide the same mode outside bindings. Explicit
  byte wrappers (`py.Bytes`, `py.ByteArray`, `py.BytesView`, `py.StrOrBytes`)
  remain available for byte-oriented data.

Incoming slice parameters are not converted automatically because Python
containers do not store contiguous Zig values. Use `py.fromPyAlloc` with an
allocator inside a helper:

```zig
fn sumValues(obj: py.Object) py.PyError!i64 {
    const values = try py.fromPyAlloc([]const i64, obj.ptr, py.memAllocator);
    defer py.freePyAlloc([]const i64, values, py.memAllocator);
    var total: i64 = 0;
    for (values) |value| total += value;
    return total;
}
```

`fromPyAlloc` recursively materializes Python sequences into newly allocated
slices, including slices of slices and slices nested inside fixed arrays, tuple
structs, named structs, and optionals. Slice defaults used for missing struct
keys are copied into allocations so the result has a uniform ownership rule.
`py.freePyAlloc(T, value, allocator)` recursively frees those slices and
releases owned wrappers/adapters created during conversion; partial conversion
failures clean up already allocated slices. By default byte slices copy from `str`/bytes-like inputs; use
`fromPyAllocBytes` to require Python `bytes` for byte-slice fields. The caller
owns the result and must free it with the same `T` and allocator. See
[Working with Python types](types.md#tuple-array-slice-and-struct-conversions)
for defaults, error behavior, and limitations.

`py.Set`, `py.FrozenSet`, and `py.ByteArray` follow the same wrapper patterns as
`List`/`Dict`/`Tuple`: borrowed aliases on method arguments, owned aliases when
constructed:

```zig
var values: py.OwnedSet = try .init();
defer values.deinit();
try values.add(1);
if (try values.contains(1)) {
    const as_list: py.OwnedList = try .fromSlice(i64, &.{1});
    defer as_list.deinit();
}

var buffer: py.OwnedByteArray = try .fromSlice("abc");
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
