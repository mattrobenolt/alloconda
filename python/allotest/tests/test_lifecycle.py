"""Tests for payload lifecycle hooks and GC integration."""

import gc

import allotest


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

    def test_reference_released_on_dealloc(self) -> None:
        allotest.reset_gc_counts()
        box = allotest.GcBox()
        data = {"nested": [1, 2, 3]}
        box.set_ref(data)
        assert box.get_ref() is data
        del data
        del box
        gc.collect()
        assert allotest.get_gc_deinit_count() >= 1

    def test_replace_reference(self) -> None:
        allotest.reset_gc_counts()
        box = allotest.GcBox()
        first = [1]
        second = [2]
        box.set_ref(first)
        box.set_ref(second)
        assert box.get_ref() is second
        assert box.get_ref() is not first
        del first
        del second
        del box
        gc.collect()
        assert allotest.get_gc_deinit_count() >= 1
