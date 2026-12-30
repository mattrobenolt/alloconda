"""Tests for nested submodules."""

import gc
import importlib
import importlib.abc
import importlib.machinery
import importlib.util
import pickle
import sys
import types
import weakref

import allotest._allotest.sub  # ty: ignore[import-not-found]
import allotest._allotest.sub as sub_alias  # ty: ignore[import-not-found]
import allotest._allotest.sub.deep  # ty: ignore[import-not-found]
import allotest._allotest.sub.deep.leaf  # ty: ignore[import-not-found]
import allotest._allotest.sub.deep.leaf as leaf_alias  # ty: ignore[import-not-found]
import pytest
from allotest._allotest.sub import (  # ty: ignore[import-not-found]
    SubAdder,
    SubBox,
    SubError,
    sub_add,
    sub_error_type,
    sub_raise_error,
)
from allotest._allotest.sub.deep import (  # ty: ignore[import-not-found]
    DeepBox,
    DeepError,
    deep_ping,
)
from allotest._allotest.sub.deep.leaf import leaf_value  # ty: ignore[import-not-found]

import allotest
import allotest._allotest as extension
from allotest._allotest import extra as extra_alias
from allotest._allotest import sub as imported_sub


def _module_spec(module: types.ModuleType) -> importlib.machinery.ModuleSpec:
    spec = module.__spec__
    assert isinstance(spec, importlib.machinery.ModuleSpec)
    return spec


class TestSubmoduleCreation:
    """Test parent/child module creation and metadata."""

    def test_parent_exposes_children(self) -> None:
        assert isinstance(extension.sub, types.ModuleType)
        assert isinstance(extension.extra, types.ModuleType)
        assert extension.sub is not extension.extra
        assert extension.sub.deep is not extension.sub
        assert extension.sub.deep.leaf is not extension.sub.deep

    def test_child_module_metadata(self) -> None:
        assert extension.sub.__name__ == "allotest._allotest.sub"
        assert extension.sub.__package__ == "allotest._allotest"
        assert extension.sub.__doc__ == "Child test module."

    def test_nested_module_metadata(self) -> None:
        deep = extension.sub.deep
        leaf = deep.leaf
        assert deep.__name__ == "allotest._allotest.sub.deep"
        assert deep.__package__ == "allotest._allotest.sub"
        assert deep.__doc__ == "Deep child module."
        assert leaf.__name__ == "allotest._allotest.sub.deep.leaf"
        assert leaf.__package__ == "allotest._allotest.sub.deep"
        assert leaf.__doc__ == "Leaf child module."

    def test_sibling_module_metadata(self) -> None:
        assert extension.extra.__name__ == "allotest._allotest.extra"
        assert extension.extra.__package__ == "allotest._allotest"
        assert extension.extra.__doc__ == "Sibling child module."

    def test_child_attributes_and_functions(self) -> None:
        assert extension.sub.SUB_VERSION == "1.2.3"
        assert extension.sub.SUB_COUNT == 7
        assert extension.sub.sub_add(2, 3) == 5
        assert extension.sub.sub_add(-4, 10) == 6
        assert extension.extra.EXTRA_TAG == "extra"
        assert extension.extra.extra_id() == 1234

    def test_nested_attributes_and_functions(self) -> None:
        assert extension.sub.deep.DEEP_VERSION == "2.5.0"
        assert extension.sub.deep.deep_ping() == "deep-pong"
        assert extension.sub.deep.leaf.LEAF_TAG == 99
        assert extension.sub.deep.leaf.leaf_value() == 99

    def test_child_class(self) -> None:
        box = extension.sub.SubBox(21)
        assert isinstance(box, extension.sub.SubBox)
        assert box.get() == 21
        assert extension.sub.SubBox.__module__ == "allotest._allotest.sub"
        assert extension.sub.SubBox.__name__ == "SubBox"
        assert extension.sub.SubBox.__qualname__ == "SubBox"

    def test_child_class_pickle_roundtrip(self) -> None:
        adder = extension.sub.SubAdder()
        assert adder.add(2, 3) == 5
        assert extension.sub.SubAdder.__module__ == "allotest._allotest.sub"
        restored = pickle.loads(pickle.dumps(adder))
        assert type(restored) is extension.sub.SubAdder
        assert restored.add(4, 5) == 9

    def test_nested_class(self) -> None:
        box = extension.sub.deep.DeepBox(4)
        assert box.double() == 8
        assert extension.sub.deep.DeepBox.__module__ == "allotest._allotest.sub.deep"
        assert extension.sub.deep.DeepBox.__name__ == "DeepBox"

    def test_child_exception(self) -> None:
        exc_type = extension.sub.SubError
        assert issubclass(exc_type, ValueError)
        assert exc_type.__module__ == "allotest._allotest.sub"
        assert exc_type.__name__ == "SubError"
        assert exc_type.__qualname__ == "SubError"
        assert exc_type.__doc__ == "Exception defined in a child module."
        assert extension.sub.sub_error_type() is exc_type
        assert extension.sub.sub_error_type() is sub_error_type()
        err = exc_type("bad input", 3)
        assert isinstance(err, ValueError)
        assert err.args == ("bad input", 3)

    def test_child_exception_raise(self) -> None:
        with pytest.raises(extension.sub.SubError, match="child boom") as exc_info:
            extension.sub.sub_raise_error("child boom")
        assert exc_info.value.args == ("child boom",)

    def test_child_exception_pickle_roundtrip(self) -> None:
        err = extension.sub.SubError("x", 1)
        restored = pickle.loads(pickle.dumps(err))
        assert type(restored) is extension.sub.SubError
        assert restored.args == ("x", 1)

    def test_nested_exception(self) -> None:
        exc_type = extension.sub.deep.DeepError
        assert issubclass(exc_type, RuntimeError)
        assert exc_type.__module__ == "allotest._allotest.sub.deep"
        assert exc_type.__name__ == "DeepError"
        assert exc_type.__qualname__ == "DeepError"
        assert exc_type.__doc__ == "Exception defined in a nested child module."
        restored = pickle.loads(pickle.dumps(exc_type("nested")))
        assert type(restored) is exc_type
        assert restored.args == ("nested",)


class TestSubmoduleImports:
    """Test dotted and from-import forms for nested modules."""

    def test_sys_modules_registration(self) -> None:
        assert sys.modules["allotest._allotest.sub"] is extension.sub
        assert sys.modules["allotest._allotest.sub.deep"] is extension.sub.deep
        assert (
            sys.modules["allotest._allotest.sub.deep.leaf"] is extension.sub.deep.leaf
        )
        assert sys.modules["allotest._allotest.extra"] is extension.extra

    def test_dotted_import_statements(self) -> None:
        assert allotest._allotest.sub is extension.sub
        assert sub_alias is extension.sub
        assert leaf_alias is extension.sub.deep.leaf

    def test_from_import_forms(self) -> None:
        assert imported_sub is extension.sub
        assert extra_alias is extension.extra
        assert SubBox is extension.sub.SubBox
        assert SubAdder is extension.sub.SubAdder
        assert SubError is extension.sub.SubError
        assert sub_add(4, 5) == 9
        assert sub_raise_error is extension.sub.sub_raise_error
        assert DeepBox is extension.sub.deep.DeepBox
        assert DeepError is extension.sub.deep.DeepError
        assert deep_ping() == "deep-pong"
        assert leaf_value() == 99

    def test_importlib_import_module(self) -> None:
        assert importlib.import_module("allotest._allotest.sub") is extension.sub
        assert (
            importlib.import_module("allotest._allotest.sub.deep") is extension.sub.deep
        )
        assert (
            importlib.import_module("allotest._allotest.sub.deep.leaf")
            is extension.sub.deep.leaf
        )
        assert importlib.import_module("allotest._allotest.extra") is extension.extra


class TestSubmoduleLifecycle:
    """Test repeated imports and garbage collection of nested modules."""

    def test_repeated_imports_return_same_objects(self) -> None:
        for _ in range(50):
            assert importlib.import_module("allotest._allotest.sub") is extension.sub
            assert (
                importlib.import_module("allotest._allotest.sub.deep.leaf")
                is extension.sub.deep.leaf
            )
            gc.collect()
        assert extension.sub.sub_add(1, 2) == 3
        assert extension.sub.deep.leaf.leaf_value() == 99

    def test_children_survive_gc_while_registered(self) -> None:
        ref = weakref.ref(extension.sub)
        leaf_ref = weakref.ref(extension.sub.deep.leaf)
        assert gc.is_tracked(extension.sub)
        assert gc.is_tracked(extension.sub.deep)
        gc.collect()
        gc.collect()
        assert ref() is extension.sub
        assert leaf_ref() is extension.sub.deep.leaf
        assert sys.modules["allotest._allotest.sub"] is extension.sub
        assert (
            sys.modules["allotest._allotest.sub.deep.leaf"] is extension.sub.deep.leaf
        )


class TestSubmoduleImportSpecs:
    """Test import-system metadata, specs, finders, and reloads."""

    def test_root_module_has_synthetic_package_path(self) -> None:
        assert extension.__path__ == []
        assert isinstance(extension.__spec__, importlib.machinery.ModuleSpec)

    def test_child_module_specs_loaders_and_paths(self) -> None:
        expected = [
            (extension.sub, "allotest._allotest", True),
            (extension.extra, "allotest._allotest", False),
            (extension.sub.deep, "allotest._allotest.sub", True),
            (extension.sub.deep.leaf, "allotest._allotest.sub.deep", False),
        ]
        for module, parent_name, is_package in expected:
            spec = _module_spec(module)
            loader = spec.loader
            assert loader is not None
            assert spec.name == module.__name__
            assert loader is module.__loader__
            assert isinstance(loader, importlib.abc.Loader)
            assert callable(loader.create_module)
            assert callable(loader.exec_module)
            assert spec.origin == parent_name
            assert module.__package__ == parent_name
            if is_package:
                assert spec.submodule_search_locations == []
                assert module.__path__ == []
                assert module.__path__ is spec.submodule_search_locations
            else:
                assert spec.submodule_search_locations is None
                assert "__path__" not in vars(module)
                assert not hasattr(module, "__path__")

    def test_child_module_all_lists(self) -> None:
        assert extension.sub.__all__ == [
            "SUB_COUNT",
            "SUB_VERSION",
            "SubAdder",
            "SubBox",
            "SubError",
            "deep",
            "sub_add",
            "sub_error_type",
            "sub_raise_error",
        ]
        assert extension.extra.__all__ == ["EXTRA_TAG", "extra_id"]
        assert extension.sub.deep.leaf.__all__ == ["LEAF_TAG", "leaf_value"]
        for module in (extension.sub, extension.extra, extension.sub.deep.leaf):
            assert module.__all__ == sorted(module.__all__)
            assert all("\x00" not in name for name in module.__all__)
        assert "extra_id" in dir(extension.extra)

    def test_find_spec_discovers_registered_children(self) -> None:
        assert (
            importlib.util.find_spec("allotest._allotest.sub") is extension.sub.__spec__
        )
        assert (
            importlib.util.find_spec("allotest._allotest.sub.deep")
            is extension.sub.deep.__spec__
        )
        assert (
            importlib.util.find_spec("allotest._allotest.sub.deep.leaf")
            is extension.sub.deep.leaf.__spec__
        )
        assert (
            importlib.util.find_spec("allotest._allotest.extra")
            is extension.extra.__spec__
        )
        assert importlib.util.find_spec("allotest._allotest.missing") is None

    def test_reload_preserves_identity_metadata_and_native_types(self) -> None:
        modules = [
            extension.sub,
            extension.extra,
            extension.sub.deep,
            extension.sub.deep.leaf,
        ]
        spec_ids = [id(module.__spec__) for module in modules]
        classes = [
            extension.sub.SubBox,
            extension.sub.SubAdder,
            extension.sub.deep.DeepBox,
        ]
        for module in modules:
            reloaded = importlib.reload(module)
            assert reloaded is module
            assert module.__package__ == (
                "allotest._allotest"
                if module in (extension.sub, extension.extra)
                else "allotest._allotest.sub"
                if module is extension.sub.deep
                else "allotest._allotest.sub.deep"
            )
            assert sys.modules[module.__name__] is module
        assert [id(module.__spec__) for module in modules] == spec_ids
        assert [
            extension.sub.SubBox,
            extension.sub.SubAdder,
            extension.sub.deep.DeepBox,
        ] == classes
        assert extension.sub.sub_add(2, 3) == 5
        assert extension.sub.deep.leaf.leaf_value() == 99
        assert extension.extra.extra_id() == 1234

    def test_loader_create_module_and_exec_module(self) -> None:
        spec = _module_spec(extension.extra)
        loader = spec.loader
        assert loader is not None
        created = loader.create_module(spec)
        assert isinstance(created, types.ModuleType)
        assert created is not extension.extra
        assert created.__name__ == "allotest._allotest.extra"
        assert created.__doc__ == "Sibling child module."
        assert created.__package__ == "allotest._allotest"
        assert created.__spec__ is spec
        assert created.__loader__ is loader
        assert "extra_id" not in vars(created)
        loader.exec_module(created)
        assert created.extra_id() == 1234
        assert created.EXTRA_TAG == "extra"
        assert extension.extra.extra_id() == 1234
        assert sys.modules["allotest._allotest.extra"] is extension.extra


class TestLazySubmodules:
    """Test opt-in lazy population and lazy import behavior."""

    def test_lazy_submodule_metadata_and_deferred_population(self) -> None:
        lazy = extension.lazy_sub
        assert lazy.__name__ == "allotest._allotest.lazy_sub"
        assert lazy.__doc__ == "Lazy child module."
        assert lazy.__package__ == "allotest._allotest"
        assert lazy.__path__ == []
        lazy_spec = _module_spec(lazy)
        lazy_loader = lazy_spec.loader
        assert lazy_loader is not None
        assert lazy_spec.name == "allotest._allotest.lazy_sub"
        assert lazy_spec.origin == "allotest._allotest"
        assert lazy_loader is lazy.__loader__
        assert lazy_spec.submodule_search_locations == []
        expected_all = [
            "LAZY_COUNT",
            "LAZY_VERSION",
            "LazyAdder",
            "LazyBox",
            "LazyError",
            "deep",
            "lazy_add",
            "lazy_error_type",
            "lazy_raise_error",
            "nested_lazy",
        ]
        assert lazy.__all__ == expected_all
        for name in expected_all:
            assert name in dir(lazy)
        assert "lazy_add" not in vars(lazy)
        assert "LAZY_VERSION" not in vars(lazy)
        assert "LazyAdder" not in vars(lazy)
        assert "LazyBox" not in vars(lazy)
        assert "LazyError" not in vars(lazy)
        assert "deep" not in vars(lazy)
        assert "nested_lazy" not in vars(lazy)
        assert "allotest._allotest.lazy_sub.deep" not in sys.modules
        assert importlib.util.find_spec("allotest._allotest.lazy_sub") is lazy_spec
        assert importlib.import_module("allotest._allotest.lazy_sub") is lazy
        assert "lazy_add" not in vars(lazy)

        lazy_module = __import__("allotest._allotest.lazy_sub", fromlist=["lazy_add"])
        assert lazy_module is lazy
        lazy_add = lazy.__dict__["lazy_add"]
        assert callable(lazy_add)
        assert lazy_add(2, 3) == 5
        assert "lazy_add" in vars(lazy)
        assert "LAZY_VERSION" in vars(lazy)
        assert "LazyAdder" in vars(lazy)
        assert "LazyBox" in vars(lazy)
        assert "LazyError" in vars(lazy)
        assert "deep" in vars(lazy)
        assert "nested_lazy" in vars(lazy)
        assert lazy.lazy_add is lazy_add
        assert lazy.lazy_add is lazy_add
        assert sys.modules["allotest._allotest.lazy_sub.deep"] is lazy.deep
        assert lazy.deep.lazy_deep_ping() == "lazy-deep-pong"
        assert lazy.deep.LAZY_DEEP_TAG == 77
        assert lazy.deep.__package__ == "allotest._allotest.lazy_sub"
        assert "lazy_deep_ping" in vars(lazy.deep)
        assert lazy.nested_lazy.__name__ == ("allotest._allotest.lazy_sub.nested_lazy")
        assert "nested_lazy_value" not in lazy.nested_lazy.__dict__
        assert lazy.nested_lazy.nested_lazy_value() == 88
        assert lazy.nested_lazy.NESTED_LAZY_TAG == 88
        assert "nested_lazy_value" in lazy.nested_lazy.__dict__

        first_add = lazy.lazy_add
        first_class = lazy.LazyAdder
        assert lazy.lazy_add is first_add
        assert lazy.LazyAdder is first_class
        assert lazy.LazyBox(7).get() == 7
        assert lazy.LazyAdder().add(4, 5) == 9
        restored_adder = pickle.loads(pickle.dumps(lazy.LazyAdder()))
        assert type(restored_adder) is lazy.LazyAdder
        assert restored_adder.add(6, 7) == 13
        restored_error = pickle.loads(pickle.dumps(lazy.LazyError("boom", 3)))
        assert type(restored_error) is lazy.LazyError
        assert restored_error.args == ("boom", 3)
        assert lazy.lazy_error_type() is lazy.LazyError
        with pytest.raises(lazy.LazyError, match="lazy boom"):
            lazy.lazy_raise_error("lazy boom")

        star_module = __import__("allotest._allotest.lazy_sub", fromlist=["*"])
        assert star_module is lazy
        for name in expected_all:
            assert getattr(star_module, name) is getattr(lazy, name)
        assert star_module.lazy_add is lazy.lazy_add
        assert star_module.LazyAdder is lazy.LazyAdder

        missing_name = "not_an_attribute"
        with pytest.raises(AttributeError) as exc_info:
            getattr(lazy, missing_name)
        assert "not_an_attribute" in str(exc_info.value)

        reloaded = importlib.reload(lazy)
        assert reloaded is lazy
        assert lazy.__package__ == "allotest._allotest"
        assert lazy.lazy_add is first_add
        assert lazy.LazyAdder is first_class
        assert lazy.lazy_add(1, 2) == 3

    def test_lazy_leaf_reload_loader_and_star_import(self) -> None:
        lazy = extension.lazy_leaf
        assert lazy.__name__ == "allotest._allotest.lazy_leaf"
        assert lazy.__doc__ == "Lazy leaf child module."
        assert lazy.__package__ == "allotest._allotest"
        assert "__path__" not in vars(lazy)
        assert not hasattr(lazy, "__path__")
        assert "lazy_leaf_value" not in vars(lazy)
        lazy_spec = _module_spec(lazy)
        assert lazy_spec.submodule_search_locations is None
        assert lazy_spec.origin == "allotest._allotest"
        assert lazy.__all__ == ["LAZY_LEAF_TAG", "lazy_leaf_value"]
        assert "lazy_leaf_value" not in vars(lazy)

        reloaded = importlib.reload(lazy)
        assert reloaded is lazy
        assert lazy.__package__ == "allotest._allotest"
        assert "lazy_leaf_value" not in vars(lazy)

        loader = lazy_spec.loader
        assert loader is not None
        clone = loader.create_module(lazy_spec)
        assert isinstance(clone, types.ModuleType)
        assert clone is not lazy
        assert clone.__name__ == "allotest._allotest.lazy_leaf"
        assert clone.__package__ == "allotest._allotest"
        assert "lazy_leaf_value" not in vars(clone)
        loader.exec_module(clone)
        assert "lazy_leaf_value" not in vars(clone)
        assert clone.lazy_leaf_value() == 66
        assert clone.LAZY_LEAF_TAG == 66
        assert "lazy_leaf_value" not in vars(lazy)

        star_module = __import__("allotest._allotest.lazy_leaf", fromlist=["*"])
        assert star_module is lazy
        assert star_module.lazy_leaf_value() == 66
        assert star_module.LAZY_LEAF_TAG == 66
        assert "lazy_leaf_value" in vars(lazy)
        assert "LAZY_LEAF_TAG" in vars(lazy)
        assert importlib.reload(lazy) is lazy
        assert lazy.lazy_leaf_value() == 66

    def test_lazy_nested_import_forms_and_finder(self) -> None:
        lazy = extension.lazy_dotted
        assert lazy.__package__ == "allotest._allotest"
        assert lazy.__path__ == []
        lazy_spec = _module_spec(lazy)
        assert lazy_spec.submodule_search_locations == []
        assert lazy.__all__ == ["deep", "lazy_dotted_add"]
        assert "lazy_dotted_add" not in vars(lazy)
        assert "deep" not in vars(lazy)
        assert "allotest._allotest.lazy_dotted.deep" not in sys.modules
        assert "deep" in dir(lazy)
        assert "lazy_dotted_add" in dir(lazy)
        assert "lazy_dotted_add" not in vars(lazy)

        deep_spec = importlib.util.find_spec("allotest._allotest.lazy_dotted.deep")
        assert deep_spec is not None
        assert isinstance(deep_spec, importlib.machinery.ModuleSpec)
        assert deep_spec.name == "allotest._allotest.lazy_dotted.deep"
        assert deep_spec.origin == "allotest._allotest.lazy_dotted"
        assert deep_spec.parent == "allotest._allotest.lazy_dotted"
        assert deep_spec.submodule_search_locations is None
        deep_loader = deep_spec.loader
        assert deep_loader is not None
        assert callable(deep_loader.create_module)
        assert callable(deep_loader.exec_module)
        assert "allotest._allotest.lazy_dotted.deep" not in sys.modules
        assert "lazy_dotted_add" not in vars(lazy)

        __import__("allotest._allotest.lazy_dotted.deep")
        deep_module = sys.modules["allotest._allotest.lazy_dotted.deep"]
        assert isinstance(deep_module, types.ModuleType)
        assert deep_module.__name__ == "allotest._allotest.lazy_dotted.deep"
        assert deep_module.__package__ == "allotest._allotest.lazy_dotted"
        assert _module_spec(deep_module).origin == "allotest._allotest.lazy_dotted"
        assert deep_module.deep_value() == 55
        assert deep_module.DEEP_TAG == 55
        assert sys.modules["allotest._allotest.lazy_dotted.deep"] is deep_module
        assert lazy.deep is deep_module
        assert "lazy_dotted_add" not in vars(lazy)
        assert (
            importlib.import_module("allotest._allotest.lazy_dotted.deep")
            is deep_module
        )

        assert lazy.lazy_dotted_add(5, 6) == 11
        assert "lazy_dotted_add" in vars(lazy)
        assert lazy.deep is deep_module
        assert sys.modules["allotest._allotest.lazy_dotted.deep"] is deep_module
        assert deep_module.deep_value() == 55
        assert importlib.reload(deep_module) is deep_module
        assert deep_module.__package__ == "allotest._allotest.lazy_dotted"

        from_module = __import__(
            "allotest._allotest.lazy_dotted.deep", fromlist=["deep_value"]
        )
        assert from_module is deep_module
        assert from_module.deep_value() == 55

    def test_lazy_children_survive_gc_while_registered(self) -> None:
        lazy = extension.lazy_sub
        assert lazy.lazy_add(1, 2) == 3
        ref = weakref.ref(lazy)
        nested_ref = weakref.ref(lazy.nested_lazy)
        assert gc.is_tracked(lazy)
        assert gc.is_tracked(lazy.nested_lazy)
        gc.collect()
        gc.collect()
        assert ref() is lazy
        assert nested_ref() is lazy.nested_lazy
        assert sys.modules["allotest._allotest.lazy_sub"] is lazy
        assert (
            sys.modules["allotest._allotest.lazy_sub.nested_lazy"] is lazy.nested_lazy
        )
