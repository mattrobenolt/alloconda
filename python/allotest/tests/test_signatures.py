"""Tests for variadic capture and positional-only/keyword-only signatures."""

import gc

import pytest

import allotest


class TestVarargsCapture:
    def test_only_varargs_collects_positional_arguments(self) -> None:
        assert allotest.varargs_collect() == ()
        assert allotest.varargs_collect(1) == (1,)
        assert allotest.varargs_collect(1, "two", 3.5, None) == (1, "two", 3.5, None)

    def test_varargs_preserves_object_identity(self) -> None:
        marker = object()
        result = allotest.varargs_collect(marker, marker)
        assert result[0] is marker
        assert result[1] is marker

    def test_only_varargs_rejects_keyword_arguments(self) -> None:
        with pytest.raises(TypeError, match="unexpected keyword argument 'a'"):
            allotest.varargs_collect(a=1)  # ty: ignore[unknown-argument]

    def test_captured_containers_remain_valid_after_gc(self) -> None:
        marker = object()
        collected_args = allotest.varargs_collect(marker, 1)
        collected_kwargs = allotest.kwargs_collect(value=marker)
        gc.collect()
        assert collected_args[0] is marker
        assert collected_kwargs["value"] is marker

    def test_optional_varargs_is_none_when_empty(self) -> None:
        assert allotest.varargs_optional() is None
        assert allotest.varargs_optional(1, 2) == (1, 2)


class TestKwargsCapture:
    def test_only_kwargs_collects_keyword_arguments(self) -> None:
        assert allotest.kwargs_collect() == {}
        assert allotest.kwargs_collect(a=1, b="two") == {"a": 1, "b": "two"}

    def test_kwargs_preserves_object_identity(self) -> None:
        marker = object()
        result = allotest.kwargs_collect(value=marker)
        assert result["value"] is marker

    def test_only_kwargs_rejects_positional_arguments(self) -> None:
        with pytest.raises(TypeError, match="expected 0 arguments, got 1"):
            allotest.kwargs_collect(1)  # ty: ignore[too-many-positional-arguments]

    def test_optional_kwargs_is_none_when_empty(self) -> None:
        assert allotest.kwargs_optional() is None
        assert allotest.kwargs_optional(a=1) == {"a": 1}


class TestMixedVariadics:
    def test_named_with_args_and_kwargs(self) -> None:
        assert allotest.mixed_args_kwargs(1) == (1, (), {})
        assert allotest.mixed_args_kwargs(1, 2, 3) == (1, (2, 3), {})
        assert allotest.mixed_args_kwargs(1, 2, x=3) == (1, (2,), {"x": 3})
        assert allotest.mixed_args_kwargs(a=1, b=2) == (1, (), {"b": 2})

    def test_named_with_args_rejects_unexpected_keywords(self) -> None:
        assert allotest.mixed_args_no_kwargs(1, 2, 3) == (1, (2, 3))
        with pytest.raises(TypeError, match="unexpected keyword argument 'x'"):
            allotest.mixed_args_no_kwargs(1, 2, x=3)  # ty: ignore[unknown-argument]
        with pytest.raises(TypeError, match="multiple values for argument 'a'"):
            allotest.mixed_args_no_kwargs(1, a=2)  # ty: ignore[parameter-already-assigned]

    def test_missing_named_argument(self) -> None:
        with pytest.raises(TypeError, match="missing required argument 'a'"):
            allotest.mixed_args_kwargs()  # ty: ignore[missing-argument]

    def test_varargs_with_keyword_only_default(self) -> None:
        assert allotest.varargs_with_defaults(1) == (1, (), 10)
        assert allotest.varargs_with_defaults(1, 2, 3) == (1, (2, 3), 10)
        assert allotest.varargs_with_defaults(1, 2, 3, b=4) == (1, (2, 3), 4)
        assert allotest.varargs_with_defaults(1, b=5) == (1, (), 5)
        assert allotest.varargs_with_defaults(a=1, b=5) == (1, (), 5)

    def test_varargs_with_default_rejects_unknown_keyword(self) -> None:
        with pytest.raises(TypeError, match="unexpected keyword argument 'x'"):
            allotest.varargs_with_defaults(1, x=2)  # ty: ignore[unknown-argument]


class TestPositionalOnly:
    def test_trailing_positional_only_marker(self) -> None:
        assert allotest.posonly_trailing() == 5
        assert allotest.posonly_trailing(7) == 7

    def test_positional_only_rejects_keyword(self) -> None:
        with pytest.raises(
            TypeError,
            match="positional-only argument 'a' cannot be passed as a keyword argument",
        ):
            allotest.posonly_trailing(a=7)  # ty: ignore[positional-only-parameter-as-kwarg]

    def test_positional_only_count_errors(self) -> None:
        with pytest.raises(TypeError, match="expected 0 to 1 arguments, got 2"):
            allotest.posonly_trailing(1, 2)  # ty: ignore[too-many-positional-arguments]


class TestKeywordOnly:
    def test_bare_star_requires_keyword_for_trailing_parameter(self) -> None:
        assert allotest.posonly_kwonly_required(1, c=2) == (1, 2)
        with pytest.raises(TypeError, match="positional-only argument 'a'"):
            allotest.posonly_kwonly_required(c=2, a=1)  # ty: ignore[positional-only-parameter-as-kwarg]

    def test_keyword_only_cannot_be_passed_positionally(self) -> None:
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'c' cannot be passed positionally",
        ):
            allotest.posonly_kwonly_required(1, 2)  # ty: ignore[missing-argument, too-many-positional-arguments]

    def test_missing_required_keyword_only_argument(self) -> None:
        with pytest.raises(
            TypeError,
            match="missing required keyword-only argument 'c'",
        ):
            allotest.posonly_kwonly_required(1)  # ty: ignore[missing-argument]

    def test_unexpected_keyword_rejected_without_kwargs_capture(self) -> None:
        with pytest.raises(TypeError, match="unexpected keyword argument 'd'"):
            allotest.posonly_kwonly_required(1, c=2, d=3)  # ty: ignore[unknown-argument]


class TestFullSignature:
    def test_defaults_and_keyword_only(self) -> None:
        assert allotest.full_signature(1) == (1, 1, 2, {})
        assert allotest.full_signature(1, 5) == (1, 5, 2, {})
        assert allotest.full_signature(1, b=5) == (1, 5, 2, {})
        assert allotest.full_signature(1, c=7) == (1, 1, 7, {})
        assert allotest.full_signature(1, 5, c=7) == (1, 5, 7, {})

    def test_kwargs_capture_accepts_named_and_positional_only_names(self) -> None:
        assert allotest.full_signature(1, x=9) == (1, 1, 2, {"x": 9})
        # With **kwargs, a keyword matching a positional-only name is captured.
        assert allotest.full_signature(1, a=9) == (1, 1, 2, {"a": 9})

    def test_positional_only_keyword_only_with_capture_missing_required(self) -> None:
        with pytest.raises(TypeError, match="missing required argument 'a'"):
            allotest.full_signature(a=1)  # ty: ignore[missing-argument]

    def test_duplicate_and_keyword_only_errors(self) -> None:
        with pytest.raises(TypeError, match="multiple values for argument 'b'"):
            allotest.full_signature(1, 2, b=3)  # ty: ignore[parameter-already-assigned]
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'c' cannot be passed positionally",
        ):
            allotest.full_signature(1, 2, 3)  # ty: ignore[too-many-positional-arguments]

    def test_no_kwargs_capture_rejects_positional_only_and_extra_keywords(self) -> None:
        assert allotest.posonly_kwonly_no_kwargs(1) == (1, 1, 2)
        assert allotest.posonly_kwonly_no_kwargs(1, 5) == (1, 5, 2)
        assert allotest.posonly_kwonly_no_kwargs(1, b=5, c=7) == (1, 5, 7)
        with pytest.raises(TypeError, match="positional-only argument 'a'"):
            allotest.posonly_kwonly_no_kwargs(a=1)  # ty: ignore[positional-only-parameter-as-kwarg]
        with pytest.raises(TypeError, match="positional-only argument 'a'"):
            allotest.posonly_kwonly_no_kwargs(1, a=2)  # ty: ignore[positional-only-parameter-as-kwarg]
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'c' cannot be passed positionally",
        ):
            allotest.posonly_kwonly_no_kwargs(1, 2, 3)  # ty: ignore[too-many-positional-arguments]
        with pytest.raises(TypeError, match="unexpected keyword argument 'd'"):
            allotest.posonly_kwonly_no_kwargs(1, d=2)  # ty: ignore[unknown-argument]


class TestVariadicBox:
    def test_init_captures_args_keyword_only_default_and_kwargs(self) -> None:
        box = allotest.VariadicBox(10, 2, 3, x=4)
        assert box.value == 10
        assert box.args == (2, 3)
        assert box.label == "box"
        assert box.kwargs == {"x": 4}

        custom = allotest.VariadicBox(value=5, label="custom", z=9)
        assert custom.value == 5
        assert custom.args == ()
        assert custom.label == "custom"
        assert custom.kwargs == {"z": 9}

    def test_init_missing_required_value(self) -> None:
        with pytest.raises(TypeError, match="missing required argument 'value'"):
            allotest.VariadicBox()  # ty: ignore[missing-argument]

    def test_bound_method_signature(self) -> None:
        box = allotest.VariadicBox(0)
        assert box.method(1) == (1, 1, 2, {})
        assert box.method(1, 3, c=4, x=5) == (1, 3, 4, {"x": 5})
        assert box.method(1, b=5) == (1, 5, 2, {})

    def test_bound_method_errors(self) -> None:
        box = allotest.VariadicBox(0)
        with pytest.raises(TypeError, match="missing required argument 'a'"):
            box.method()  # ty: ignore[missing-argument]
        # With **kwargs, the positional-only name is captured, then a is missing.
        with pytest.raises(TypeError, match="missing required argument 'a'"):
            box.method(a=1)  # ty: ignore[missing-argument]
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'c' cannot be passed positionally",
        ):
            box.method(1, 2, 3)  # ty: ignore[too-many-positional-arguments]

    def test_classmethod_and_staticmethod(self) -> None:
        box = allotest.VariadicBox(0)
        assert allotest.VariadicBox.class_collect(1, 2, x=3) == (
            "VariadicBox",
            (1, 2),
            {"x": 3},
        )
        assert box.class_collect() == ("VariadicBox", (), {})
        assert allotest.VariadicBox.static_collect(1) == (1, 1, 2, {})
        assert box.static_collect(1, 3, c=4, x=5) == (1, 3, 4, {"x": 5})
        with pytest.raises(TypeError, match="missing required argument 'a'"):
            allotest.VariadicBox.static_collect(a=1)  # ty: ignore[missing-argument]

    def test_callable_signature_interactions(self) -> None:
        box = allotest.VariadicBox(0)
        assert box(10) == (10, 1, (), 2, {})
        assert box(10, 5, 6, 7, c=8, x=9) == (10, 5, (6, 7), 8, {"x": 9})
        assert box(10, b=5, c=6) == (10, 5, (), 6, {})
        assert box(10, c=4) == (10, 1, (), 4, {})

    def test_callable_errors(self) -> None:
        box = allotest.VariadicBox(0)
        with pytest.raises(TypeError, match="missing required argument 'a'"):
            box()  # ty: ignore[missing-argument]
        with pytest.raises(TypeError, match="missing required argument 'a'"):
            box(a=10)  # ty: ignore[missing-argument]


class TestVariadicNewBox:
    def test_new_captures_args_and_kwargs(self) -> None:
        empty = allotest.VariadicNewBox()
        assert empty.summary() == ((), {})

        box = allotest.VariadicNewBox(1, 2, x=3)
        assert box.summary() == ((1, 2), {"x": 3})

        kwargs_only = allotest.VariadicNewBox(name="value")
        assert kwargs_only.summary() == ((), {"name": "value"})
