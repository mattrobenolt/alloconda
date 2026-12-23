"""Tests for struct-based options parameters."""

import pytest

import allotest


class TestOptionsFunction:
    def test_required_defaulted_and_optional_fields(self) -> None:
        assert allotest.options_connect("db", host="localhost") == (
            "db",
            "localhost",
            5432,
            30.0,
            False,
            None,
            None,
            "guest",
        )

    def test_all_fields_overridden(self) -> None:
        assert allotest.options_connect(
            "db",
            host="remote",
            port=6432,
            timeout=1.5,
            secure=True,
            user="alice",
            note="primary",
            label="prod",
        ) == (
            "db",
            "remote",
            6432,
            1.5,
            True,
            "alice",
            "primary",
            "prod",
        )

    def test_explicit_none_overrides_optional_default(self) -> None:
        result = allotest.options_connect("db", host="h", user=None, label=None)
        assert result[5] is None
        assert result[6] is None
        assert result[7] is None

    def test_missing_required_keyword(self) -> None:
        with pytest.raises(TypeError, match="missing required keyword argument 'host'"):
            allotest.options_connect("db")  # ty: ignore[missing-argument]

    def test_unexpected_keyword(self) -> None:
        with pytest.raises(TypeError, match="unexpected keyword argument 'bogus'"):
            allotest.options_connect("db", host="h", bogus=1)  # ty: ignore[unknown-argument]

    def test_options_are_keyword_only(self) -> None:
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'host' cannot be passed positionally",
        ):
            allotest.options_connect("db", "h")  # ty: ignore[missing-argument, too-many-positional-arguments]

    def test_duplicate_fixed_argument(self) -> None:
        with pytest.raises(TypeError, match="multiple values for argument 'target'"):
            allotest.options_connect("db", target="other", host="h")  # ty: ignore[parameter-already-assigned]

    def test_field_type_conversion_error(self) -> None:
        with pytest.raises(TypeError):
            allotest.options_connect("db", host="h", port="bad")  # ty: ignore[invalid-argument-type]


class TestOptionsWithSignatures:
    def test_fixed_markers_and_defaults(self) -> None:
        assert allotest.options_mixed(1) == (1, 7, False, "auto", None)
        assert allotest.options_mixed(1, 2) == (1, 2, False, "auto", None)
        assert allotest.options_mixed(1, 2, flag=True, mode="fast", level=3) == (
            1,
            2,
            True,
            "fast",
            3,
        )

    def test_fixed_positional_only_rejects_keyword(self) -> None:
        with pytest.raises(
            TypeError,
            match="positional-only argument 'a' cannot be passed as a keyword argument",
        ):
            allotest.options_mixed(a=1)  # ty: ignore[positional-only-parameter-as-kwarg]

    def test_options_field_rejects_positional(self) -> None:
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'flag' cannot be passed positionally",
        ):
            allotest.options_mixed(1, 2, True)  # ty: ignore[too-many-positional-arguments]

    def test_fixed_duplicate_still_detected(self) -> None:
        with pytest.raises(TypeError, match="multiple values for argument 'b'"):
            allotest.options_mixed(1, 2, b=3, flag=True)  # ty: ignore[parameter-already-assigned]

    def test_unnamed_positional_only_fixed_parameters(self) -> None:
        assert allotest.options_positional_only(5) == (5, False, "auto", None)
        assert allotest.options_positional_only(5, mode="slow", level=-1) == (
            5,
            False,
            "slow",
            -1,
        )
        with pytest.raises(TypeError, match="unexpected keyword argument 'value'"):
            allotest.options_positional_only(value=5)  # ty: ignore[missing-argument, unknown-argument]
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'flag' cannot be passed positionally",
        ):
            allotest.options_positional_only(1, 2)  # ty: ignore[too-many-positional-arguments]

    def test_empty_options_struct(self) -> None:
        assert allotest.options_empty() == 123
        with pytest.raises(TypeError, match="unexpected keyword argument 'x'"):
            allotest.options_empty(x=1)  # ty: ignore[unknown-argument]
        with pytest.raises(TypeError, match="expected 0 arguments, got 1"):
            allotest.options_empty(1)  # ty: ignore[too-many-positional-arguments]

    def test_kwargs_capture_does_not_steal_options(self) -> None:
        assert allotest.options_kwargs("p") == ("p", 1, None, {})
        assert allotest.options_kwargs("p", count=5, label="x") == (
            "p",
            5,
            "x",
            {},
        )
        assert allotest.options_kwargs("p", count=5, extra=9) == (
            "p",
            5,
            None,
            {"extra": 9},
        )

    def test_varargs_capture_with_options(self) -> None:
        assert allotest.options_varargs(1) == (1, (), False, "auto", None)
        assert allotest.options_varargs(1, 2, 3, flag=True) == (
            1,
            (2, 3),
            True,
            "auto",
            None,
        )
        # Extra positional values always belong to *args, never to options.
        assert allotest.options_varargs(1, 2) == (1, (2,), False, "auto", None)


class TestOptionsConversions:
    def test_nested_struct_defaults(self) -> None:
        assert allotest.options_nested(point={"x": 1, "y": 2}) == (
            {"x": 1, "y": 2, "label": "origin"},
            [1, 2],
            None,
        )

    def test_nested_struct_overrides(self) -> None:
        assert allotest.options_nested(
            point={"x": 1, "y": 2, "label": "here"},
            values=[5, 6],
            note="hi",
        ) == (
            {"x": 1, "y": 2, "label": "here"},
            [5, 6],
            "hi",
        )

    def test_nested_errors(self) -> None:
        with pytest.raises(TypeError, match="missing required keyword argument 'point'"):
            allotest.options_nested()  # ty: ignore[missing-argument]
        with pytest.raises(TypeError, match="missing dict key 'y'"):
            allotest.options_nested(point={"x": 1})
        with pytest.raises(TypeError, match="expected sequence of length 2, got 1"):
            allotest.options_nested(point={"x": 1, "y": 2}, values=[1])
        with pytest.raises(TypeError, match="unexpected keyword argument 'bogus'"):
            allotest.options_nested(point={"x": 1, "y": 2}, bogus=1)  # ty: ignore[unknown-argument]


class TestOptionsClasses:
    def test_init_and_instance_method(self) -> None:
        box = allotest.OptionsBox(value=3)
        assert box.describe() == (3, "box", None)
        assert box.compute() == 3
        assert box.compute(factor=4, offset=1) == 13

        custom = allotest.OptionsBox(value=5, label="custom", scale=2)
        assert custom.describe() == (5, "custom", 2)

    def test_init_errors(self) -> None:
        with pytest.raises(TypeError, match="missing required keyword argument 'value'"):
            allotest.OptionsBox()  # ty: ignore[missing-argument]
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'value' cannot be passed positionally",
        ):
            allotest.OptionsBox(1)  # ty: ignore[missing-argument, too-many-positional-arguments]

    def test_classmethod_and_staticmethod(self) -> None:
        assert allotest.OptionsBox.class_connect("p", value=4) == (
            "OptionsBox",
            "p",
            4,
            "box",
            None,
        )
        box = allotest.OptionsBox(value=0)
        assert box.class_connect("q", value=6, label="x", scale=3) == (
            "OptionsBox",
            "q",
            6,
            "x",
            3,
        )
        assert allotest.OptionsBox.static_add(10) == 11
        assert allotest.OptionsBox.static_add(10, delta=2, double=True) == 14
        assert box.static_add(10, delta=3) == 13
        with pytest.raises(TypeError, match="missing required keyword argument 'value'"):
            allotest.OptionsBox.class_connect("p")  # ty: ignore[missing-argument]
        with pytest.raises(TypeError, match="unexpected keyword argument 'bogus'"):
            allotest.OptionsBox.static_add(10, bogus=1)  # ty: ignore[unknown-argument]

    def test_new_slot(self) -> None:
        default = allotest.OptionsNewBox(value=7)
        assert default.summary() == (7, 9)
        custom = allotest.OptionsNewBox(value=7, extra=3)
        assert custom.summary() == (7, 3)
        with pytest.raises(TypeError, match="missing required keyword argument 'value'"):
            allotest.OptionsNewBox()  # ty: ignore[missing-argument]
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'value' cannot be passed positionally",
        ):
            allotest.OptionsNewBox(7)  # ty: ignore[missing-argument, too-many-positional-arguments]

    def test_call_slot(self) -> None:
        callable_obj = allotest.OptionsCallable()
        assert callable_obj(value=3) == 3
        assert callable_obj(value=3, multiplier=4) == 12
        with pytest.raises(TypeError, match="missing required keyword argument 'value'"):
            callable_obj()  # ty: ignore[missing-argument]
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'value' cannot be passed positionally",
        ):
            callable_obj(3)  # ty: ignore[missing-argument, too-many-positional-arguments]
