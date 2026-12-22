"""Tests for default argument values on bound methods."""

import pytest

import allotest


class TestDefaultsModuleFunctions:
    def test_all_defaults_omitted(self) -> None:
        assert allotest.defaults_add(1) == 6

    def test_partial_and_full_positional(self) -> None:
        assert allotest.defaults_add(1, 10) == 14
        assert allotest.defaults_add(1, 10, 100) == 111

    def test_keyword_defaults(self) -> None:
        assert allotest.defaults_add(a=1) == 6
        assert allotest.defaults_add(1, c=100) == 103
        assert allotest.defaults_add(a=1, b=10, c=100) == 111

    def test_keyword_override_with_explicit_default_value(self) -> None:
        assert allotest.defaults_add(a=1, b=2, c=3) == 6

    def test_missing_required_argument(self) -> None:
        with pytest.raises(TypeError, match="missing required argument 'a'"):
            allotest.defaults_add()  # ty: ignore[missing-argument]

    def test_too_many_arguments(self) -> None:
        with pytest.raises(TypeError, match="expected 1 to 3 arguments, got 4"):
            allotest.defaults_add(1, 2, 3, 4)  # ty: ignore[too-many-positional-arguments]

    def test_positional_only_defaults(self) -> None:
        assert allotest.defaults_positional(1) == 6
        assert allotest.defaults_positional(1, 10) == 14
        assert allotest.defaults_positional(1, 10, 100) == 111

    def test_positional_only_arg_count_errors(self) -> None:
        with pytest.raises(TypeError, match="expected 1 to 3 arguments, got 0"):
            allotest.defaults_positional()  # ty: ignore[missing-argument]
        with pytest.raises(TypeError, match="expected 1 to 3 arguments, got 4"):
            allotest.defaults_positional(1, 2, 3, 4)  # ty: ignore[too-many-positional-arguments]

    def test_supported_default_types_omitted(self) -> None:
        assert allotest.defaults_types() == (True, -3, 1.5, "default")

    def test_supported_default_types_overridden(self) -> None:
        assert allotest.defaults_types(False, 5, 2.5, "custom") == (
            False,
            5,
            2.5,
            "custom",
        )
        assert allotest.defaults_types(name="kw") == (True, -3, 1.5, "kw")

    def test_unsigned_default(self) -> None:
        assert allotest.defaults_unsigned() == 42
        assert allotest.defaults_unsigned(value=9) == 9

    def test_all_parameters_defaulted(self) -> None:
        assert allotest.defaults_all() == 11
        assert allotest.defaults_all(5) == 5
        assert allotest.defaults_all(value=6) == 6
        with pytest.raises(TypeError, match="expected 0 to 1 arguments, got 2"):
            allotest.defaults_all(1, 2)  # ty: ignore[too-many-positional-arguments]

    def test_none_default_is_optional(self) -> None:
        assert allotest.defaults_none() is None
        assert allotest.defaults_none(4) == 4
        assert allotest.defaults_none(value=None) is None

    def test_explicit_none_rejected_for_non_optional(self) -> None:
        with pytest.raises(TypeError):
            allotest.defaults_add(1, None, 3)  # ty: ignore[invalid-argument-type]


class TestDefaultsOnClassMethods:
    def test_init_defaults(self) -> None:
        box = allotest.DefaultsBox()
        assert box.get() == 7
        assert box.label() == "box"

    def test_init_partial_and_keyword_defaults(self) -> None:
        box = allotest.DefaultsBox(3)
        assert box.get() == 3
        assert box.label() == "box"

        kw_box = allotest.DefaultsBox(value=4, label="kw")
        assert kw_box.get() == 4
        assert kw_box.label() == "kw"

    def test_omitted_vs_explicit_none_object_default(self) -> None:
        box = allotest.DefaultsBox()
        assert box.resolve() == ""
        assert box.resolve(None) is None
        assert box.resolve(src=None) is None
        assert box.resolve("value") == "value"
        assert box.resolve(src="keyword") == "keyword"

    def test_classmethod_defaults(self) -> None:
        assert allotest.DefaultsBox.scaled(5) == 10
        assert allotest.DefaultsBox.scaled(5, 3) == 15
        assert allotest.DefaultsBox.scaled(value=5, factor=4) == 20
        assert allotest.DefaultsBox().scaled(5) == 10

    def test_staticmethod_defaults(self) -> None:
        assert allotest.DefaultsBox.sum(1) == 11
        assert allotest.DefaultsBox.sum(1, 2) == 3
        assert allotest.DefaultsBox.sum(a=1, b=5) == 6
        assert allotest.DefaultsBox().sum(2) == 12

    def test_new_defaults(self) -> None:
        assert allotest.DefaultsNewBox(1).get() == 10
        assert allotest.DefaultsNewBox(1, 2).get() == 3
        assert allotest.DefaultsNewBox(value=4, extra=5).get() == 9

    def test_call_defaults(self) -> None:
        callable_box = allotest.DefaultsCallable()
        assert callable_box(10) == 15
        assert callable_box(10, 2) == 12
        assert callable_box(value=10) == 15
        assert callable_box(value=10, extra=3) == 13
