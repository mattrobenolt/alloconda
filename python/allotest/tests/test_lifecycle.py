"""Tests for payload lifecycle hooks and GC integration."""

import gc
import weakref
from typing import Any

import allotest


class _WeakTarget:
    """Weak-referenceable Python object for release assertions."""


class _Reentrant:
    """Call back into a GcBox when finalized, observing reference order."""

    def __init__(self, box: allotest.GcBox, seen: list[Any]) -> None:
        self.box = box
        self.seen = seen

    def __del__(self) -> None:
        self.seen.append(self.box.get_ref())


class TestPayloadLifecycle:
    """Test payload init and deinit hooks."""

    def test_init_runs_on_python_construction(self) -> None:
        allotest.reset_lifecycle_counts()
        box = allotest.LifecycleBox()
        assert box.value == 7
        assert allotest.get_lifecycle_init_count() == 1
        assert allotest.get_lifecycle_deinit_count() == 0
        del box
        gc.collect()
        assert allotest.get_lifecycle_deinit_count() == 1

    def test_init_runs_on_class_new(self) -> None:
        allotest.reset_lifecycle_counts()
        box = allotest.make_lifecycle_new()
        assert box.value == 7
        assert allotest.get_lifecycle_init_count() == 1
        del box
        gc.collect()
        assert allotest.get_lifecycle_deinit_count() == 1

    def test_new_with_payload_skips_init(self) -> None:
        allotest.reset_lifecycle_counts()
        box = allotest.make_lifecycle_with_payload(42)
        assert box.value == 42
        assert allotest.get_lifecycle_init_count() == 0
        del box
        gc.collect()
        assert allotest.get_lifecycle_deinit_count() == 1

    def test_set_value_after_init(self) -> None:
        allotest.reset_lifecycle_counts()
        box = allotest.LifecycleBox()
        box.set_value(99)
        assert box.value == 99
        del box
        gc.collect()
        assert allotest.get_lifecycle_deinit_count() == 1

    def test_multiple_instances_lifecycle(self) -> None:
        allotest.reset_lifecycle_counts()
        boxes = [allotest.LifecycleBox() for _ in range(5)]
        assert allotest.get_lifecycle_init_count() == 5
        assert all(box.value == 7 for box in boxes)
        del boxes
        gc.collect()
        assert allotest.get_lifecycle_deinit_count() == 5

    def test_custom_new_with_payload_deinit(self) -> None:
        allotest.reset_newpayload_counts()
        box = allotest.NewPayloadBox(12)
        assert box.get() == 12
        del box
        gc.collect()
        assert allotest.get_newpayload_deinit_count() == 1

    def test_non_struct_payload(self) -> None:
        box = allotest.IntBox(41)
        assert box.get() == 41
        box.set(99)
        assert box.get() == 99
        del box
        gc.collect()


class TestPayloadGC:
    """Test payload traverse/clear hooks with reference cycles."""

    def test_cycle_with_payload_reference_is_collected(self) -> None:
        allotest.reset_gc_counts()
        box = allotest.GcBox()
        cycle = [box]
        box.set_ref(cycle)
        assert box.get_ref() is cycle
        assert allotest.get_gc_init_count() == 1
        del box
        del cycle
        gc.collect()
        assert allotest.get_gc_clear_count() >= 1
        assert allotest.get_gc_deinit_count() >= 1

    def test_cycle_through_instance_dict_is_collected(self) -> None:
        allotest.reset_gc_counts()
        box = allotest.GcBox()
        object.__setattr__(box, "self_ref", box)
        del box
        gc.collect()
        assert allotest.get_gc_clear_count() >= 1
        assert allotest.get_gc_deinit_count() >= 1

    def test_subclass_payload_hooks(self) -> None:
        allotest.reset_gc_counts()

        class Derived(allotest.GcBox):
            pass

        box = Derived()
        assert isinstance(box, allotest.GcBox)
        assert allotest.get_gc_init_count() == 1
        cycle = [box]
        box.set_ref(cycle)
        assert box.get_ref() is cycle
        del box
        del cycle
        gc.collect()
        assert allotest.get_gc_clear_count() >= 1
        assert allotest.get_gc_deinit_count() >= 1

    def test_subclass_type_cycle_is_collected(self) -> None:
        allotest.reset_gc_counts()

        class Derived(allotest.GcBox):
            pass

        class_ref = weakref.ref(Derived)
        obj = Derived()
        Derived.holder = obj  # type: ignore
        del obj
        del Derived
        gc.collect()
        assert class_ref() is None
        assert allotest.get_gc_deinit_count() >= 1

    def test_reference_released_on_dealloc(self) -> None:
        allotest.reset_gc_counts()
        box = allotest.GcBox()
        data = _WeakTarget()
        data_ref = weakref.ref(data)
        box.set_ref(data)
        assert box.get_ref() is data
        del data
        assert data_ref() is not None
        del box
        gc.collect()
        assert data_ref() is None
        assert allotest.get_gc_deinit_count() >= 1

    def test_replace_reference(self) -> None:
        allotest.reset_gc_counts()
        box = allotest.GcBox()
        first = _WeakTarget()
        first_ref = weakref.ref(first)
        second = _WeakTarget()
        second_ref = weakref.ref(second)
        box.set_ref(first)
        del first
        assert first_ref() is not None
        box.set_ref(second)
        assert first_ref() is None
        assert box.get_ref() is second
        del second
        del box
        gc.collect()
        assert second_ref() is None
        assert allotest.get_gc_deinit_count() >= 1

    def test_replace_reference_reentrant_del(self) -> None:
        allotest.reset_gc_counts()
        box = allotest.GcBox()
        seen: list[Any] = []
        first = _Reentrant(box, seen)
        box.set_ref(first)
        del first
        second = _WeakTarget()
        box.set_ref(second)
        assert len(seen) == 1
        assert seen[0] is second
        del second
        del box
        gc.collect()
        assert allotest.get_gc_deinit_count() >= 1


class TestVisitorPayloadGC:
    """Test alternate py.Visitor traverse hook forms."""

    def test_visitor_bool_cycle_is_collected(self) -> None:
        allotest.reset_visitor_gc_counts()
        box = allotest.VisitorGcBox()
        cycle = [box]
        box.set_ref(cycle)
        assert box.get_ref() is cycle
        assert allotest.get_visitor_gc_init_count() == 1
        del box
        del cycle
        gc.collect()
        assert allotest.get_visitor_gc_traverse_count() >= 1
        assert allotest.get_visitor_gc_clear_count() >= 1
        assert allotest.get_visitor_gc_deinit_count() >= 1

    def test_visitor_bool_releases_reference_on_dealloc(self) -> None:
        allotest.reset_visitor_gc_counts()
        box = allotest.VisitorGcBox()
        data = _WeakTarget()
        data_ref = weakref.ref(data)
        box.set_ref(data)
        del data
        assert data_ref() is not None
        del box
        gc.collect()
        assert data_ref() is None
        assert allotest.get_visitor_gc_deinit_count() >= 1

    def test_visitor_bool_replace_reference(self) -> None:
        allotest.reset_visitor_gc_counts()
        box = allotest.VisitorGcBox()
        first = _WeakTarget()
        first_ref = weakref.ref(first)
        box.set_ref(first)
        del first
        assert first_ref() is not None
        box.set_ref(_WeakTarget())
        assert first_ref() is None
        del box
        gc.collect()
        assert allotest.get_visitor_gc_deinit_count() >= 1

    def test_visitor_error_cycle_is_collected(self) -> None:
        allotest.reset_visitor_err_counts()
        box = allotest.VisitorErrBox()
        cycle = [box]
        box.set_ref(cycle)
        assert box.get_ref() is cycle
        assert allotest.get_visitor_err_init_count() == 1
        del box
        del cycle
        gc.collect()
        assert allotest.get_visitor_err_traverse_count() >= 1
        assert allotest.get_visitor_err_clear_count() >= 1
        assert allotest.get_visitor_err_deinit_count() >= 1

    def test_visitor_error_releases_reference_on_dealloc(self) -> None:
        allotest.reset_visitor_err_counts()
        box = allotest.VisitorErrBox()
        data = _WeakTarget()
        data_ref = weakref.ref(data)
        box.set_ref(data)
        del data
        assert data_ref() is not None
        del box
        gc.collect()
        assert data_ref() is None
        assert allotest.get_visitor_err_deinit_count() >= 1
