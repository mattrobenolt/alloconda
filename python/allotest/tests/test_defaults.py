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


class TestExtendedDefaults:
    """Test bytes, enum, and tuple literal defaults."""

    def test_enum_defaults_and_overrides(self) -> None:
        assert allotest.defaults_enum() == ("fast", "slow")
        assert allotest.defaults_enum("slow") == ("slow", "slow")
        assert allotest.defaults_enum("fast", "fast") == ("fast", "fast")
        assert allotest.defaults_enum(optional_mode="fast") == ("fast", "fast")

    def test_enum_default_omitted_vs_explicit_none(self) -> None:
        assert allotest.defaults_enum() == ("fast", "slow")
        assert allotest.defaults_enum(optional_mode=None) == ("fast", None)
        assert allotest.defaults_enum("slow", None) == ("slow", None)

    def test_enum_invalid_value_rejected(self) -> None:
        with pytest.raises(TypeError, match="invalid value"):
            allotest.defaults_enum("bogus")

    def test_bytes_defaults_and_overrides(self) -> None:
        assert allotest.defaults_bytes() == (b"fallback\x00\xff", b"opt")
        assert allotest.defaults_bytes(b"x") == (b"x", b"opt")
        assert allotest.defaults_bytes(b"x", b"y") == (b"x", b"y")

    def test_bytes_default_omitted_vs_explicit_none(self) -> None:
        assert allotest.defaults_bytes() == (b"fallback\x00\xff", b"opt")
        assert allotest.defaults_bytes(optional_data=None) == (
            b"fallback\x00\xff",
            None,
        )
        assert allotest.defaults_bytes(b"x", None) == (b"x", None)

    def test_bytes_rejects_str_input(self) -> None:
        with pytest.raises(TypeError):
            allotest.defaults_bytes("not bytes")  # ty: ignore[invalid-argument-type]

    def test_explicit_bytes_literal_default_with_bytes_mode(self) -> None:
        assert allotest.binary_explicit_default() == b"explicit\x00\xff"
        assert allotest.binary_explicit_default(b"custom") == b"custom"

    def test_tuple_defaults_and_overrides(self) -> None:
        assert allotest.defaults_tuple() == (1, "x")
        assert allotest.defaults_tuple((9, "y")) == (9, "y")

    def test_tuple_rejects_non_tuple_input(self) -> None:
        with pytest.raises(TypeError, match="expected tuple"):
            allotest.defaults_tuple([1, "x"])  # ty: ignore[invalid-argument-type]

    def test_nested_tuple_default_with_optional_element(self) -> None:
        assert allotest.defaults_nested_tuple() == ((2, "n"), None)
        assert allotest.defaults_nested_tuple(((3, "m"), 7)) == ((3, "m"), 7)
        assert allotest.defaults_nested_tuple(((3, "m"), None)) == ((3, "m"), None)

    def test_optional_tuple_default_omitted_vs_explicit_none(self) -> None:
        assert allotest.defaults_optional_tuple() == (1, "x")
        assert allotest.defaults_optional_tuple(None) is None
        assert allotest.defaults_optional_tuple((5, "z")) == (5, "z")

    def test_options_struct_extended_defaults(self) -> None:
        assert allotest.options_extended() == {
            "mode": "fast",
            "pair": (1, "x"),
            "data": "default",
        }
        assert allotest.options_extended(
            mode="slow", pair=(4, "p"), data="d"
        ) == {
            "mode": "slow",
            "pair": (4, "p"),
            "data": "d",
        }
        assert allotest.options_extended(mode="slow")["mode"] == "slow"

    def test_options_struct_extended_errors(self) -> None:
        with pytest.raises(TypeError, match="invalid value"):
            allotest.options_extended(mode="bogus")
        with pytest.raises(TypeError, match="expected tuple"):
            allotest.options_extended(pair=[1, "x"])  # ty: ignore[invalid-argument-type]
