"""Tests for property descriptors on Zig-backed classes."""

import gc

import pytest

import allotest


class TestPropertyAccess:
    """Test get, set, and delete access on properties."""

    def test_default_value(self) -> None:
        box = allotest.PropertyBox()
        assert box.value == 0
        assert box.readonly == 0
        assert box.stored == 0

    def test_set_and_get(self) -> None:
        box = allotest.PropertyBox()
        box.value = 42
        assert box.value == 42
        assert box.readonly == 84

    def test_delete(self) -> None:
        box = allotest.PropertyBox()
        box.value = 9
        del box.value
        assert box.value == -1
        assert box.readonly == -2

    def test_delete_then_set(self) -> None:
        box = allotest.PropertyBox()
        del box.value
        box.value = 5
        assert box.value == 5

    def test_multiple_instances_independent(self) -> None:
        first = allotest.PropertyBox()
        second = allotest.PropertyBox()
        first.value = 10
        second.value = 20
        assert first.value == 10
        assert second.value == 20


class TestPropertyAccessModes:
    """Test read-only and write-only properties."""

    def test_readonly_get(self) -> None:
        box = allotest.PropertyBox()
        box.value = 6
        assert box.readonly == 12

    def test_readonly_set_raises(self) -> None:
        box = allotest.PropertyBox()
        with pytest.raises(AttributeError):
            box.readonly = 1

    def test_readonly_delete_raises(self) -> None:
        box = allotest.PropertyBox()
        with pytest.raises(AttributeError):
            del box.readonly

    def test_writeonly_set(self) -> None:
        box = allotest.PropertyBox()
        box.writeonly = 99
        assert box.stored == 99

    def test_writeonly_get_raises(self) -> None:
        box = allotest.PropertyBox()
        with pytest.raises(AttributeError):
            _ = box.writeonly

    def test_writeonly_delete_raises(self) -> None:
        box = allotest.PropertyBox()
        with pytest.raises(AttributeError):
            del box.writeonly

    def test_deleteonly_delete(self) -> None:
        box = allotest.PropertyBox()
        box.writeonly = 5
        del box.deleteonly
        assert box.stored == 42

    def test_deleteonly_get_raises(self) -> None:
        box = allotest.PropertyBox()
        with pytest.raises(AttributeError):
            _ = box.deleteonly

    def test_deleteonly_set_raises(self) -> None:
        box = allotest.PropertyBox()
        with pytest.raises(AttributeError):
            box.deleteonly = 1


class TestPropertyErrors:
    """Test error propagation from property getters and setters."""

    def test_setter_type_error(self) -> None:
        box = allotest.PropertyBox()
        with pytest.raises(TypeError):
            object.__setattr__(box, "value", "not an int")

    def test_getter_error(self) -> None:
        box = allotest.PropertyBox()
        with pytest.raises(ValueError, match="property failure"):
            _ = box.fail


class TestAnnotatedPropertyReturns:
    """Test explicit stub return annotations on property getters."""

    def test_getter_and_setter_round_trip(self) -> None:
        box = allotest.StubPrecisionBox()
        assert box.value is None
        box.value = "annotated"
        assert box.value == "annotated"
        box.value = None
        assert box.value is None

    def test_return_annotation_has_no_runtime_effect(self) -> None:
        box = allotest.StubPrecisionBox()
        assert repr(box) == "StubPrecisionBox()"
        assert str(box) == "StubPrecisionBox"
        assert box.count() == 0
        assert box.token() is box


class TestPropertyMetadata:
    """Test property docstrings and descriptor behavior."""

    def test_property_docstrings(self) -> None:
        assert allotest.PropertyBox.value.__doc__ == "Read, write, and delete the current value."
        assert allotest.PropertyBox.readonly.__doc__ == "Read-only value derived from the stored value."
        assert allotest.PropertyBox.writeonly.__doc__ == "Write-only value stored separately."
        assert (
            allotest.PropertyBox.deleteonly.__doc__
            == "Delete-only property; reading or writing raises AttributeError."
        )


class TestPropertyWithInstanceAttributes:
    """Test properties coexisting with regular instance attributes."""

    def test_properties_and_instance_attributes_coexist(self) -> None:
        box = allotest.PropertyBox()
        box.value = 10
        box.note = "hello"  # ty: ignore[missing-attribute]
        assert box.value == 10
        assert box.note == "hello"  # ty: ignore[missing-attribute]
        assert vars(box) == {"note": "hello"}
        assert box.__dict__ == {"note": "hello"}
        box.__dict__["extra"] = 1
        assert box.extra == 1  # ty: ignore[missing-attribute]
        assert box.value == 10
        del box.extra  # ty: ignore[missing-attribute]
        assert "extra" not in vars(box)
        assert box.value == 10

    def test_property_descriptor_takes_precedence_over_dict(self) -> None:
        box = allotest.PropertyBox()
        box.value = 10
        box.__dict__["value"] = 99
        assert box.value == 10
        assert vars(box)["value"] == 99

    def test_instance_dict_replacement_with_properties(self) -> None:
        box = allotest.PropertyBox()
        box.value = 6
        replacement = {"note": "kept"}
        box.__dict__ = replacement
        assert vars(box) is replacement
        assert box.note == "kept"  # ty: ignore[missing-attribute]
        assert box.value == 6


class TestPropertySubclassing:
    """Test Python subclasses inheriting Zig-backed properties."""

    def test_subclass_inherits_properties(self) -> None:
        class Derived(allotest.PropertyBox):
            pass

        box = Derived()
        assert isinstance(box, allotest.PropertyBox)
        box.value = 7
        assert box.value == 7
        assert box.readonly == 14
        del box.value
        assert box.value == -1

    def test_subclass_gc(self) -> None:
        class Derived(allotest.PropertyBox):
            pass

        box = Derived()
        box.value = 3
        del box
        gc.collect()
