"""Tests for direct *Payload receivers on payload-class handlers."""

import gc
import pickle

import pytest

import allotest


class PicklablePayload(allotest.DirectPayload):
    """Payload subclass demonstrating the __getstate__/__setstate__ workaround."""

    def __getstate__(self) -> dict[str, int]:
        return {"value": self.get()}

    def __setstate__(self, state: dict[str, int]) -> None:
        self.set(state["value"])


class TestDirectPayloadReceivers:
    """Test methods, properties, slots, and init using *State receivers."""

    def test_init_and_defaults(self) -> None:
        box = allotest.DirectPayload(10)
        assert box.get() == 10
        box = allotest.DirectPayload(3, 4)
        assert box.get() == 7
        box = allotest.DirectPayload(value=5, extra=6)
        assert box.get() == 11

    def test_method_arguments_kwargs_and_defaults(self) -> None:
        box = allotest.DirectPayload(1)
        assert box.add(5) == 16
        assert box.add(delta=2, bias=3) == 21
        assert box.add(1, 2) == 24
        assert box.set(value=42) is None
        assert box.get() == 42

    def test_properties(self) -> None:
        box = allotest.DirectPayload(2)
        assert box.value == 2
        box.value = 9
        assert box.value == 9
        assert box.get() == 9
        del box.value
        assert box.value == -1

    def test_hidden_py_self(self) -> None:
        box = allotest.DirectPayload(5)
        assert box.return_self() is box
        assert box.inspect_self() == 5
        assert box.seen_value == 5  # ty: ignore[missing-attribute]
        assert box.self_add(3) is box
        assert box.get() == 8
        assert box.last_added == 3  # ty: ignore[missing-attribute]
        assert box.self_add(delta=2) is box
        assert box.get() == 10
        assert box.last_added == 2  # ty: ignore[missing-attribute]

    def test_visible_object_argument_without_py_self(self) -> None:
        box = allotest.DirectPayload(5)
        marker = object()
        assert box.echo_other(marker) is marker
        with pytest.raises(TypeError):
            box.echo_other()  # ty: ignore[missing-argument]

    def test_call_and_dunder_slots(self) -> None:
        box = allotest.DirectPayload(2)
        assert box(5) == 6
        assert box.get() == 7
        assert box(value=4, extra=3) == 7
        assert -box == -11
        assert len(box) == 11
        assert box == allotest.DirectPayload(11)
        assert box != allotest.DirectPayload(3)

    def test_subclass_payload_receivers(self) -> None:
        class Derived(allotest.DirectPayload):
            pass

        box = Derived(7)
        assert box.get() == 7
        box.value = 8
        assert box.value == 8
        assert box.return_self() is box

    def test_payload_deinit_and_finalizer(self) -> None:
        gc.collect()
        before = allotest.get_direct_del_count()
        box = allotest.DirectPayload(1)
        del box
        gc.collect()
        assert allotest.get_direct_del_count() >= before + 1

    def test_subclass_finalizer_runs_once(self) -> None:
        allotest.reset_direct_del_count()

        class Derived(allotest.DirectPayload):
            pass

        box = Derived(7)
        del box
        gc.collect()
        assert allotest.get_direct_del_count() == 1

    def test_subclass_finalizer_override_replaces_base(self) -> None:
        calls: list[str] = []

        class Derived(allotest.DirectPayload):
            def __del__(self) -> None:
                calls.append("derived")

        allotest.reset_direct_del_count()
        box = Derived(7)
        del box
        gc.collect()
        assert calls == ["derived"]
        assert allotest.get_direct_del_count() == 0

    def test_subclass_finalizer_super_calls_base_once(self) -> None:
        calls: list[str] = []

        class Derived(allotest.DirectPayload):
            def __del__(self) -> None:
                calls.append("derived")
                super().__del__()  # ty: ignore[missing-attribute]

        allotest.reset_direct_del_count()
        box = Derived(7)
        del box
        gc.collect()
        assert calls == ["derived"]
        assert allotest.get_direct_del_count() == 1

    def test_payload_classes_reject_default_pickle(self) -> None:
        # CPython's default object.__getstate__ rejects tp_basicsize values
        # larger than the __dict__/__slots__ layout it accounts for.
        with pytest.raises(TypeError, match="cannot pickle"):
            pickle.dumps(allotest.PayloadBox(1))
        with pytest.raises(TypeError, match="cannot pickle"):
            pickle.dumps(allotest.DirectPayload(1))
        gc.collect()

    def test_payload_class_pickle_with_getstate_roundtrip(self) -> None:
        box = PicklablePayload(11)
        restored = pickle.loads(pickle.dumps(box))
        assert type(restored) is PicklablePayload
        assert restored.get() == 11

    def test_checked_payload_pointer_on_wrong_class(self) -> None:
        with pytest.raises(TypeError, match="inline payload"):
            allotest.NoPayloadReceiver().read()
