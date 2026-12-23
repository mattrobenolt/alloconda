"""Tests for nested submodules."""

import gc
import importlib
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
