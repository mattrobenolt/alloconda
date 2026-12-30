"""Tests for class definitions, self parameter, and multiple classes."""

import copy
import gc
import pickle
import sys
import weakref

import pytest

import allotest


class TestAdder:
    """Test the Adder class."""

    def test_create_instance(self) -> None:
        adder = allotest.Adder()
        assert adder is not None

    def test_add(self) -> None:
        adder = allotest.Adder()
        assert adder.add(2, 3) == 5
        assert adder.add(0, 0) == 0
        assert adder.add(-1, 1) == 0

    def test_add_large_numbers(self) -> None:
        adder = allotest.Adder()
        assert adder.add(2**30, 2**30) == 2**31

    def test_identity(self) -> None:
        adder = allotest.Adder()
        result = adder.identity()
        assert result is adder

    def test_identity_multiple_calls(self) -> None:
        adder = allotest.Adder()
        for _ in range(10):
            result = adder.identity()
            assert result is adder

    def test_chained_identity(self) -> None:
        adder = allotest.Adder()
        result = adder.identity().identity().identity()
        assert result is adder

    def test_chained_methods(self) -> None:
        adder = allotest.Adder()
        result = adder.identity().add(10, 20)
        assert result == 30

    def test_multiple_instances(self) -> None:
        adder1 = allotest.Adder()
        adder2 = allotest.Adder()
        assert adder1 is not adder2
        assert adder1.add(1, 2) == adder2.add(1, 2)


class TestCounter:
    """Test the Counter class with mutable state."""

    def test_create_instance(self) -> None:
        counter = allotest.Counter()
        assert counter is not None

    def test_initial_value(self) -> None:
        counter = allotest.Counter()
        assert counter.get() == 0

    def test_increment(self) -> None:
        counter = allotest.Counter()
        assert counter.increment() == 1
        assert counter.increment() == 2
        assert counter.increment() == 3

    def test_increment_returns_new_value(self) -> None:
        counter = allotest.Counter()
        for expected in range(1, 11):
            assert counter.increment() == expected

    def test_add_positive(self) -> None:
        counter = allotest.Counter()
        assert counter.add(10) == 10
        assert counter.add(5) == 15

    def test_add_negative(self) -> None:
        counter = allotest.Counter()
        counter.add(10)
        assert counter.add(-3) == 7

    def test_add_zero(self) -> None:
        counter = allotest.Counter()
        counter.add(5)
        assert counter.add(0) == 5

    def test_reset(self) -> None:
        counter = allotest.Counter()
        counter.increment()
        counter.increment()
        counter.reset()
        assert counter.get() == 0

    def test_reset_multiple_times(self) -> None:
        counter = allotest.Counter()
        counter.add(100)
        counter.reset()
        counter.add(50)
        counter.reset()
        assert counter.get() == 0

    def test_get_after_operations(self) -> None:
        counter = allotest.Counter()
        counter.increment()
        counter.add(9)
        assert counter.get() == 10

    def test_multiple_instances_independent(self) -> None:
        counter1 = allotest.Counter()
        counter2 = allotest.Counter()

        counter1.add(10)
        counter2.add(20)

        assert counter1.get() == 10
        assert counter2.get() == 20

        counter1.increment()
        assert counter1.get() == 11
        assert counter2.get() == 20


class TestPayloadBox:
    """Test class with native payload storage."""

    def test_init_and_get(self) -> None:
        box = allotest.PayloadBox(10)
        assert box.get() == 10

    def test_set(self) -> None:
        box = allotest.PayloadBox(1)
        box.set(42)
        assert box.get() == 42

    def test_multiple_instances(self) -> None:
        box1 = allotest.PayloadBox(3)
        box2 = allotest.PayloadBox(7)
        box1.set(9)
        assert box1.get() == 9
        assert box2.get() == 7

    def test_payload_from_ok(self) -> None:
        box = allotest.PayloadBox(12)
        assert allotest.payloadbox_payload_from(box) == 12

    def test_payload_from_wrong_type(self) -> None:
        with pytest.raises(TypeError, match="expected PayloadBox"):
            allotest.payloadbox_payload_from(allotest.Adder())

    def test_frompy_wrong_type(self) -> None:
        with pytest.raises(TypeError, match="expected PayloadBox"):
            allotest.payloadbox_expect(allotest.Adder())


class TestClassHelpers:
    """Test ClassImpl.isInstance and payloadFromOrNull helpers."""

    def test_payload_from_or_null_returns_payload(self) -> None:
        box = allotest.PayloadBox(12)
        assert allotest.payloadbox_payload_from_or_null(box) == 12

    def test_payload_from_or_null_returns_none_for_non_instance(self) -> None:
        assert allotest.payloadbox_payload_from_or_null(allotest.Adder()) is None
        assert allotest.payloadbox_payload_from_or_null("not a box") is None
        assert allotest.payloadbox_payload_from_or_null(None) is None

    def test_is_instance(self) -> None:
        assert allotest.payloadbox_is_instance(allotest.PayloadBox(1)) is True
        assert allotest.payloadbox_is_instance(allotest.Adder()) is False
        assert allotest.payloadbox_is_instance("not a box") is False

    def test_is_instance_accepts_subclasses(self) -> None:
        class PyAdder(allotest.BaseAdder):
            pass

        assert allotest.baseadder_is_instance(allotest.BaseAdder()) is True
        assert allotest.baseadder_is_instance(PyAdder()) is True
        assert allotest.baseadder_is_instance(allotest.Adder()) is False


class TestMultipleClasses:
    """Test having multiple classes in one module."""

    def test_both_classes_exist(self) -> None:
        assert hasattr(allotest, "Adder")
        assert hasattr(allotest, "Counter")

    def test_classes_are_different(self) -> None:
        assert allotest.Adder is not allotest.Counter

    def test_instances_are_different_types(self) -> None:
        adder = allotest.Adder()
        counter = allotest.Counter()
        assert type(adder) is not type(counter)
        assert isinstance(adder, allotest.Adder)
        assert isinstance(counter, allotest.Counter)

    def test_interleaved_usage(self) -> None:
        adder = allotest.Adder()
        counter = allotest.Counter()

        counter.increment()
        result = adder.add(counter.get(), 10)
        assert result == 11

        counter.add(result)
        assert counter.get() == 12


class TestSubclassing:
    """Test subclassing Zig-backed classes."""

    def test_subclass_custom_method(self) -> None:
        class PyAdder(allotest.BaseAdder):
            def extra_method(self) -> int:
                return self.add(1, 2)

        inst = PyAdder()
        assert inst.extra_method() == 3
        assert isinstance(inst, allotest.BaseAdder)

    def test_subclass_override(self) -> None:
        class PyAdder(allotest.BaseAdder):
            def add(self, a: int, b: int) -> int:
                return super().add(a, b) + 1

        inst = PyAdder()
        assert inst.add(2, 3) == 6


class TestClassRefs:
    """Test class wrapper type checks."""

    def test_baseadder_frompy_accepts_base(self) -> None:
        assert allotest.baseadder_expect(allotest.BaseAdder()) is True

    def test_baseadder_frompy_accepts_subclass(self) -> None:
        class PyAdder(allotest.BaseAdder):
            pass

        assert allotest.baseadder_expect(PyAdder()) is True

    def test_baseadder_frompy_exact_rejects_subclass(self) -> None:
        class PyAdder(allotest.BaseAdder):
            pass

        with pytest.raises(TypeError, match="expected BaseAdder"):
            allotest.baseadder_expect_exact(PyAdder())

    def test_baseadder_frompy_exact_accepts_base(self) -> None:
        assert allotest.baseadder_expect_exact(allotest.BaseAdder()) is True


class TestClassDocstrings:
    """Test that class docstrings are preserved."""

    def test_adder_has_docstring(self) -> None:
        assert allotest.Adder.__doc__ is not None
        assert "adder" in allotest.Adder.__doc__.lower()

    def test_counter_has_docstring(self) -> None:
        assert allotest.Counter.__doc__ is not None
        assert "counter" in allotest.Counter.__doc__.lower()


class TestClassModuleAndPickle:
    """Test runtime __module__ metadata and pickle round-trips."""

    def test_classes_use_importable_module(self) -> None:
        assert allotest.Adder.__module__ == "allotest._allotest"
        assert allotest.BaseAdder.__module__ == "allotest._allotest"
        assert allotest.Counter.__module__ == "allotest._allotest"
        assert allotest.Adder.__name__ == "Adder"
        assert allotest.Adder.__qualname__ == "Adder"

    def test_class_instance_pickle_roundtrip(self) -> None:
        adder = allotest.Adder()
        restored = pickle.loads(pickle.dumps(adder))
        assert type(restored) is allotest.Adder
        assert restored.add(2, 3) == 5

    def test_baseclass_instance_pickle_roundtrip(self) -> None:
        inst = allotest.BaseAdder()
        restored = pickle.loads(pickle.dumps(inst))
        assert type(restored) is allotest.BaseAdder
        assert restored.add(2, 3) == 5

    def test_del_class_pickle_roundtrip(self) -> None:
        box = allotest.DelBox()
        if allotest.DelBox.__basicsize__ % 2 != 0:
            # Limited-API builds before Python 3.15 reserve one trailing
            # finalization byte per instance, exceeding the size CPython's
            # default object.__getstate__ accepts for pickling.
            with pytest.raises(TypeError, match="cannot pickle"):
                pickle.dumps(box)
            return
        restored = pickle.loads(pickle.dumps(box))
        assert type(restored) is allotest.DelBox


class TestInstanceDictAndState:
    """Test instance __dict__ storage, pickling, and copying stateful instances."""

    def test_stateless_instance_vars_and_dict(self) -> None:
        adder = allotest.Adder()
        assert vars(adder) == {}
        assert adder.__dict__ == {}
        assert adder.__dict__ is vars(adder)
        adder.note = "hello"  # ty: ignore[missing-attribute]
        assert adder.note == "hello"  # ty: ignore[missing-attribute]
        assert vars(adder) == {"note": "hello"}

    def test_stateful_instance_vars_and_dict(self) -> None:
        counter = allotest.Counter()
        assert vars(counter) == {}
        counter.increment()
        assert vars(counter) == {"_count": 1}
        assert counter.__dict__ == {"_count": 1}
        assert counter.__dict__ is vars(counter)

    def test_attribute_set_and_delete_updates_dict(self) -> None:
        counter = allotest.Counter()
        counter.label = "value"  # ty: ignore[missing-attribute]
        assert counter.__dict__["label"] == "value"
        counter.__dict__["counted"] = True
        assert counter.counted is True  # ty: ignore[missing-attribute]
        del counter.label  # ty: ignore[missing-attribute]
        assert "label" not in counter.__dict__
        with pytest.raises(AttributeError):
            delattr(counter, "label")

    def test_dict_replacement_updates_storage(self) -> None:
        counter = allotest.Counter()
        counter.increment()
        replacement = {"_count": 41}
        counter.__dict__ = replacement
        assert counter.__dict__ is replacement
        assert vars(counter) is replacement
        assert counter.get() == 41
        counter.increment()
        assert replacement == {"_count": 42}

    @pytest.mark.skipif(
        sys.version_info < (3, 12),
        reason="managed-dict getset descriptor is Python 3.12+",
    )
    def test_dict_descriptor_setdict_semantics(self) -> None:
        counter = allotest.Counter()
        with pytest.raises(TypeError, match="__dict__ must be set to a dictionary"):
            object.__setattr__(counter, "__dict__", [])
        with pytest.raises(TypeError, match="cannot delete __dict__"):
            object.__delattr__(counter, "__dict__")

    def test_stateful_instance_pickle_roundtrip(self) -> None:
        counter = allotest.Counter()
        counter.add(7)
        restored = pickle.loads(pickle.dumps(counter))
        assert type(restored) is allotest.Counter
        assert restored.get() == 7
        assert vars(restored) == {"_count": 7}
        restored.increment()
        assert restored.get() == 8
        assert counter.get() == 7

    def test_empty_stateful_instance_pickle_roundtrip(self) -> None:
        counter = allotest.Counter()
        restored = pickle.loads(pickle.dumps(counter))
        assert type(restored) is allotest.Counter
        assert vars(restored) == {}
        assert restored.get() == 0

    def test_stateful_instance_getstate(self) -> None:
        counter = allotest.Counter()
        counter.add(3)
        assert object.__getstate__(counter) == {"_count": 3}
        assert counter.__getstate__() == {"_count": 3}

    def test_stateful_instance_copy(self) -> None:
        counter = allotest.Counter()
        counter.add(5)
        shallow = copy.copy(counter)
        assert type(shallow) is allotest.Counter
        assert shallow is not counter
        assert shallow.get() == 5
        assert vars(shallow) == vars(counter)
        shallow.increment()
        assert shallow.get() == 6
        assert counter.get() == 5
        deep = copy.deepcopy(counter)
        assert type(deep) is allotest.Counter
        assert deep.get() == 5
        assert vars(deep) == vars(counter)


class TestSelfParameter:
    """Test that self parameter handling works correctly."""

    def test_self_is_correct_instance(self) -> None:
        # identity() returns self, so we can verify it's the same object
        adder = allotest.Adder()
        assert adder.identity() is adder

    def test_self_preserved_across_calls(self) -> None:
        counter = allotest.Counter()
        counter.increment()
        counter.increment()
        # If self wasn't properly maintained, state would be lost
        assert counter.get() == 2

    def test_self_with_method_returning_value(self) -> None:
        adder = allotest.Adder()
        # Method uses self (even if ignored) and returns computed value
        result = adder.add(100, 200)
        assert result == 300


class TestClassAndStaticMethods:
    """Test @classmethod and @staticmethod bindings."""

    def test_classmethod_on_class(self) -> None:
        assert allotest.MethodKinds.class_name() == "MethodKinds"

    def test_classmethod_on_instance(self) -> None:
        assert allotest.MethodKinds().class_name() == "MethodKinds"

    def test_staticmethod_on_class(self) -> None:
        assert allotest.MethodKinds.sum(1, 2) == 3

    def test_staticmethod_on_instance(self) -> None:
        assert allotest.MethodKinds().sum(2, 3) == 5


class TestCallableClasses:
    def test_call_positional(self) -> None:
        adder = allotest.CallableAdder()
        assert adder(10) == 10

    def test_call_keyword(self) -> None:
        adder = allotest.CallableAdder()
        assert adder(value=4, extra=6) == 10


class TestClassGC:
    """Test garbage collection of class instances."""

    def test_simple_gc(self) -> None:
        adder = allotest.Adder()
        del adder
        gc.collect()

    def test_gc_with_identity(self) -> None:
        adder = allotest.Adder()
        _ = adder.identity()
        del adder
        gc.collect()

    def test_gc_multiple_instances(self) -> None:
        instances = [allotest.Adder() for _ in range(100)]
        for inst in instances:
            _ = inst.identity()
        del instances
        gc.collect()

    def test_gc_counter(self) -> None:
        counter = allotest.Counter()
        counter.increment()
        counter.add(10)
        del counter
        gc.collect()

    def test_gc_mixed_classes(self) -> None:
        adders = [allotest.Adder() for _ in range(10)]
        counters = [allotest.Counter() for _ in range(10)]
        for a in adders:
            a.add(1, 2)
        for c in counters:
            c.increment()
        del adders
        del counters
        gc.collect()

    def test_weakref_adder(self) -> None:
        adder = allotest.Adder()
        try:
            ref = weakref.ref(adder)
            assert ref() is adder
            del adder
            gc.collect()
            assert ref() is None
        except TypeError:
            pytest.skip("Adder does not support weak references")

    def test_weakref_counter(self) -> None:
        counter = allotest.Counter()
        try:
            ref = weakref.ref(counter)
            assert ref() is counter
            del counter
            gc.collect()
            assert ref() is None
        except TypeError:
            pytest.skip("Counter does not support weak references")

    def test_instance_survives_gc(self) -> None:
        adder = allotest.Adder()
        gc.collect()
        assert adder.add(1, 2) == 3
        gc.collect()
        assert adder.identity() is adder


class TestClassEdgeCases:
    """Test edge cases in class behavior."""

    def test_many_method_calls(self) -> None:
        adder = allotest.Adder()
        for i in range(1000):
            assert adder.add(i, 1) == i + 1

    def test_counter_stress(self) -> None:
        counter = allotest.Counter()
        for _ in range(1000):
            counter.increment()
        assert counter.get() == 1000

    def test_rapid_creation_deletion(self) -> None:
        for _ in range(100):
            adder = allotest.Adder()
            adder.add(1, 2)
            del adder
        gc.collect()

    def test_instances_in_list(self) -> None:
        adders = [allotest.Adder() for _ in range(10)]
        results = [a.add(i, i) for i, a in enumerate(adders)]
        assert results == [i * 2 for i in range(10)]

    def test_instance_as_dict_value(self) -> None:
        adder = allotest.Adder()
        counter = allotest.Counter()
        d = {"adder": adder, "counter": counter}
        assert adder.add(1, 2) == 3
        assert counter.increment() == 1
        # Verify they're still accessible via dict
        assert d["adder"] is adder
        assert d["counter"] is counter
