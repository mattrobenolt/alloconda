"""Tests for no-dict / slots-only classes."""

import gc
import sys
from typing import Any

import pytest

import allotest


class TestNoDictBasics:
    """No-dict instances reject dynamic attributes and __dict__."""

    def test_dynamic_attributes_rejected(self) -> None:
        obj = allotest.NoDictBox(1)
        with pytest.raises(AttributeError):
            obj.extra = 2  # ty: ignore[missing-attribute]
        with pytest.raises(AttributeError):
            _ = obj.__dict__
        with pytest.raises(AttributeError):
            del obj.extra  # ty: ignore[missing-attribute]
        with pytest.raises(TypeError):
            vars(obj)
        assert not hasattr(obj, "__dict__")
        assert "__dict__" not in allotest.NoDictBox.__dict__

    def test_dict_enabled_default_preserved(self) -> None:
        obj = allotest.DictBox(1)
        obj.extra = 2  # ty: ignore[missing-attribute]
        assert vars(obj) == {"extra": 2}
        assert obj.__dict__ == {"extra": 2}
        if sys.version_info >= (3, 12):
            assert "__dict__" in allotest.DictBox.__dict__

    def test_instance_size_is_smaller(self) -> None:
        nodict = allotest.NoDictBox(1)
        dict_box = allotest.DictBox(1)
        assert sys.getsizeof(nodict) < sys.getsizeof(dict_box)

    def test_methods_properties_and_payload(self) -> None:
        obj = allotest.NoDictBox(5)
        assert obj.get() == 5
        assert obj.value == 5
        assert obj.doubled == 10
        obj.set(7)
        assert obj.value == 7
        obj.value = 9
        assert obj.get() == 9
        with pytest.raises(AttributeError):
            obj.doubled = 1  # type: ignore[misc]
        assert obj.value == 9
        assert allotest.nodict_payload_from(obj) == 9
        assert allotest.nodict_payload_from_or_null(obj) == 9
        assert allotest.nodict_payload_from_or_null(object()) is None
        with pytest.raises(TypeError):
            allotest.nodict_payload_from(object())

    def test_class_new_and_new_with_payload(self) -> None:
        gc.collect()
        allotest.reset_nodict_counts()
        box = allotest.make_nodict_new()
        assert box.get() == 0
        assert allotest.get_nodict_init_count() == 1
        box2 = allotest.make_nodict_with_payload(42)
        assert box2.get() == 42
        assert allotest.get_nodict_init_count() == 1
        del box, box2
        gc.collect()
        assert allotest.get_nodict_deinit_count() == 2

    def test_subclass_has_dict_and_inherits_behavior(self) -> None:
        class Sub(allotest.NoDictBox):
            pass

        obj = Sub(5)
        assert isinstance(obj, allotest.NoDictBox)
        assert obj.get() == 5
        assert obj.doubled == 10
        obj.value = 8
        assert obj.get() == 8
        obj.dynamic = "ok"  # ty: ignore[missing-attribute]
        assert vars(obj) == {"dynamic": "ok"}
        assert allotest.nodict_payload_from(obj) == 8

        empty = Sub(1)
        del empty
        assert sys.getsizeof(obj) > sys.getsizeof(allotest.NoDictBox(1))

    def test_subclass_cycle_collected(self) -> None:
        allotest.reset_nodict_counts()

        class Derived(allotest.NoDictBox):
            pass

        box = Derived(3)
        box.self_ref = box  # ty: ignore[missing-attribute]
        del box
        gc.collect()
        assert allotest.get_nodict_clear_count() >= 1
        assert allotest.get_nodict_deinit_count() >= 1

    def test_payload_cycle_collected(self) -> None:
        allotest.reset_nodict_counts()
        box = allotest.NoDictBox(1)
        cycle: list[Any] = [box]
        box.set_ref(cycle)
        assert box.get_ref() is cycle
        del box, cycle
        gc.collect()
        assert allotest.get_nodict_clear_count() >= 1
        assert allotest.get_nodict_deinit_count() >= 1

    def test_alias_with_slots_matches_no_dict(self) -> None:
        obj = allotest.NoDictBuffer(b"slots")
        with pytest.raises(AttributeError):
            obj.extra = 1  # ty: ignore[missing-attribute]
        assert bytes(memoryview(obj)) == b"slots"  # ty: ignore[invalid-argument-type]


class TestNoDictPlain:
    """Non-GC no-dict base classes still subclass cleanly."""

    def test_non_gc_payload_methods_and_size(self) -> None:
        obj = allotest.NoDictPlain(3)
        assert obj.get() == 3
        assert not gc.is_tracked(obj)
        assert sys.getsizeof(obj) == type(obj).__basicsize__
        with pytest.raises(AttributeError):
            obj.extra = 1  # ty: ignore[missing-attribute]
        with pytest.raises(TypeError):
            vars(obj)

    def test_non_gc_subclass_cycle_collected(self) -> None:
        allotest.reset_nodict_plain_counts()
        plain = allotest.NoDictPlain(1)

        class Derived(allotest.NoDictPlain):
            pass

        derived = Derived(2)
        assert derived.get() == 2
        derived.self_ref = derived  # ty: ignore[missing-attribute]
        del plain, derived
        gc.collect()
        assert allotest.get_nodict_plain_deinit_count() == 2
