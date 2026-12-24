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


class TestPositionalOptions:
    def test_keyword_only_remains_default(self) -> None:
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'host' cannot be passed positionally",
        ):
            allotest.options_connect("db", "h")  # ty: ignore[missing-argument, too-many-positional-arguments]

    def test_all_keyword_call(self) -> None:
        assert allotest.options_pos_connect("db", host="localhost") == (
            "db",
            "localhost",
            5432,
            "server",
            True,
            None,
        )
        assert allotest.options_pos_connect(
            "db",
            host="remote",
            port=6432,
            server_name=None,
            trust=False,
            note="primary",
        ) == ("db", "remote", 6432, None, False, "primary")

    def test_all_positional_call(self) -> None:
        assert allotest.options_pos_connect(
            "db", "localhost", 5432, "server", True, None
        ) == ("db", "localhost", 5432, "server", True, None)
        assert allotest.options_pos_connect(
            "db", "remote", 6432, "srv", False, "note"
        ) == ("db", "remote", 6432, "srv", False, "note")

    def test_mixed_positional_and_keyword_call(self) -> None:
        assert allotest.options_pos_connect(
            "db", "h", 6432, server_name="srv"
        ) == ("db", "h", 6432, "srv", True, None)
        assert allotest.options_pos_connect(
            "db", host="h", port=6432, trust=False
        ) == ("db", "h", 6432, "server", False, None)

    def test_explicit_none_and_optional_field(self) -> None:
        assert allotest.options_pos_connect(
            "db", "h", server_name=None, note=None
        ) == ("db", "h", 5432, None, True, None)

    def test_missing_required_option_field(self) -> None:
        with pytest.raises(TypeError, match="missing required argument 'host'"):
            allotest.options_pos_connect("db")  # ty: ignore[missing-argument]
        with pytest.raises(TypeError, match="missing required argument 'target'"):
            allotest.options_pos_connect(host="h")  # ty: ignore[missing-argument]

    def test_duplicate_positional_and_keyword_field(self) -> None:
        with pytest.raises(TypeError, match="multiple values for argument 'host'"):
            allotest.options_pos_connect("db", "h", host="h2")  # ty: ignore[parameter-already-assigned]
        with pytest.raises(TypeError, match="multiple values for argument 'port'"):
            allotest.options_pos_connect("db", "h", 6432, port=7000)  # ty: ignore[parameter-already-assigned]
        with pytest.raises(TypeError, match="multiple values for argument 'note'"):
            allotest.options_pos_connect(
                "db",
                "h",
                6432,
                "srv",
                True,
                "n",
                note="m",  # ty: ignore[parameter-already-assigned]
            )

    def test_fixed_duplicate_unexpected_and_too_many(self) -> None:
        with pytest.raises(TypeError, match="multiple values for argument 'target'"):
            allotest.options_pos_connect(
                "db",
                target="other",  # ty: ignore[parameter-already-assigned]
                host="h",
            )
        with pytest.raises(TypeError, match="unexpected keyword argument 'bogus'"):
            allotest.options_pos_connect(
                "db",
                "h",
                bogus=1,  # ty: ignore[unknown-argument]
            )
        with pytest.raises(TypeError, match="expected 2 to 6 arguments, got 7"):
            allotest.options_pos_connect(
                "db",
                "h",
                1,
                "s",
                True,
                None,
                "extra",  # ty: ignore[too-many-positional-arguments]
            )
        with pytest.raises(TypeError):
            allotest.options_pos_connect(
                "db",
                "h",
                port="bad",  # ty: ignore[invalid-argument-type]
            )


class TestPositionalOptionsWithFixedAndCaptures:
    def test_fixed_markers_and_defaults(self) -> None:
        assert allotest.options_pos_mixed(1) == (1, 7, False, "auto", None)
        assert allotest.options_pos_mixed(1, 2, True, "fast", 3) == (
            1,
            2,
            True,
            "fast",
            3,
        )
        assert allotest.options_pos_mixed(1, flag=True, mode="slow") == (
            1,
            7,
            True,
            "slow",
            None,
        )
        assert allotest.options_pos_mixed(1, b=2, flag=True) == (
            1,
            2,
            True,
            "auto",
            None,
        )

    def test_fixed_and_option_duplicates(self) -> None:
        with pytest.raises(TypeError, match="multiple values for argument 'b'"):
            allotest.options_pos_mixed(
                1,
                2,
                b=3,  # ty: ignore[parameter-already-assigned]
            )
        with pytest.raises(TypeError, match="multiple values for argument 'flag'"):
            allotest.options_pos_mixed(
                1,
                2,
                True,
                flag=False,  # ty: ignore[parameter-already-assigned]
            )
        with pytest.raises(
            TypeError,
            match="positional-only argument 'a' cannot be passed as a keyword argument",
        ):
            allotest.options_pos_mixed(a=1)  # ty: ignore[positional-only-parameter-as-kwarg]

    def test_varargs_kwonly_and_kwargs_capture(self) -> None:
        assert allotest.options_pos_captures(1) == (1, "tag", 1, (), 10, {})
        assert allotest.options_pos_captures(1, "x", 2) == (
            1,
            "x",
            2,
            (),
            10,
            {},
        )
        assert allotest.options_pos_captures(1, "x", 2, 3, 4, b=5, extra=6) == (
            1,
            "x",
            2,
            (3, 4),
            5,
            {"extra": 6},
        )
        assert allotest.options_pos_captures(1, count=5) == (
            1,
            "tag",
            5,
            (),
            10,
            {},
        )
        with pytest.raises(TypeError, match="multiple values for argument 'tag'"):
            allotest.options_pos_captures(
                1,
                "x",
                tag="y",  # ty: ignore[parameter-already-assigned]
            )
        with pytest.raises(TypeError, match="missing required argument 'a'"):
            allotest.options_pos_captures()  # ty: ignore[missing-argument]

    def test_keyword_only_fixed_interaction(self) -> None:
        assert allotest.options_pos_kwonly(1) == (1, "tag", 1, 10)
        assert allotest.options_pos_kwonly(1, "x") == (1, "x", 1, 10)
        assert allotest.options_pos_kwonly(1, "x", 2, b=5) == (1, "x", 2, 5)
        assert allotest.options_pos_kwonly(1, b=5) == (1, "tag", 1, 5)
        with pytest.raises(TypeError, match="multiple values for argument 'tag'"):
            allotest.options_pos_kwonly(
                1,
                "x",
                tag="y",  # ty: ignore[parameter-already-assigned]
            )
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'b' cannot be passed positionally",
        ):
            allotest.options_pos_kwonly(
                1,
                "x",
                2,
                3,  # ty: ignore[too-many-positional-arguments]
            )

    def test_unnamed_fixed_positional_only(self) -> None:
        assert allotest.options_pos_unnamed(5) == (5, False, "x")
        assert allotest.options_pos_unnamed(5, True, "y") == (5, True, "y")
        assert allotest.options_pos_unnamed(5, label="y") == (5, False, "y")
        with pytest.raises(TypeError, match="unexpected keyword argument 'value'"):
            allotest.options_pos_unnamed(value=5)  # ty: ignore[missing-argument, unknown-argument]
        with pytest.raises(TypeError, match="multiple values for argument 'flag'"):
            allotest.options_pos_unnamed(
                5,
                True,
                flag=False,  # ty: ignore[parameter-already-assigned]
            )
        with pytest.raises(TypeError, match="expected 1 to 3 arguments, got 4"):
            allotest.options_pos_unnamed(
                1,
                True,
                "y",
                9,  # ty: ignore[too-many-positional-arguments]
            )


class TestPositionalOptionsClasses:
    def test_init_method_call_and_class_static(self) -> None:
        box = allotest.OptionsPosBox(5, "custom")
        assert box.scale() == 10
        assert box.scale(3) == 15
        assert box.scale(3, 1) == 16
        assert box.scale(factor=4, offset=2) == 22
        assert box() == 20
        assert box(3, 1) == 31
        assert box(factor=3) == 30
        assert allotest.OptionsPosBox.class_connect("p", 4, "x") == (
            "OptionsPosBox",
            "p",
            4,
            "x",
        )
        assert allotest.OptionsPosBox.class_connect("p", value=4) == (
            "OptionsPosBox",
            "p",
            4,
            "box",
        )
        assert allotest.OptionsPosBox.static_add(10, 2, 1) == 13
        assert allotest.OptionsPosBox.static_add(10, factor=3) == 13
        assert box.static_add(10, 2, 1) == 13

    def test_class_errors_and_duplicates(self) -> None:
        with pytest.raises(TypeError, match="missing required argument 'value'"):
            allotest.OptionsPosBox()  # ty: ignore[missing-argument]
        with pytest.raises(TypeError, match="multiple values for argument 'value'"):
            allotest.OptionsPosBox(
                5,
                value=6,  # ty: ignore[parameter-already-assigned]
            )
        box = allotest.OptionsPosBox(5)
        with pytest.raises(TypeError, match="multiple values for argument 'factor'"):
            box.scale(3, factor=4)  # ty: ignore[parameter-already-assigned]
        with pytest.raises(TypeError, match="multiple values for argument 'factor'"):
            box(3, factor=4)  # ty: ignore[parameter-already-assigned]

    def test_new_slot(self) -> None:
        assert allotest.OptionsPosNewBox(7, 3).summary() == (7, 3)
        assert allotest.OptionsPosNewBox(value=7).summary() == (7, 9)
        with pytest.raises(TypeError, match="multiple values for argument 'value'"):
            allotest.OptionsPosNewBox(
                7,
                value=8,  # ty: ignore[parameter-already-assigned]
            )


class TestMaybeSentinel:
    def test_options_keyword_states(self) -> None:
        assert allotest.options_maybe() == (
            "unset",
            "fallback",
            -1,
            "none",
            "unset",
        )
        assert allotest.options_maybe(
            name=None,
            nickname=None,
            port=None,
            note=None,
            payload=None,
        ) == ("none", "none", -2, "none", "none")
        marker = object()
        assert allotest.options_maybe(
            name="n",
            nickname="nick",
            port=8080,
            note="note",
            payload=marker,
        ) == ("n", "nick", 8080, "note", "value-object")
        assert allotest.options_maybe(name="n", payload=None) == (
            "n",
            "fallback",
            -1,
            "none",
            "none",
        )
        assert allotest.options_maybe(name="n") == (
            "n",
            "fallback",
            -1,
            "none",
            "unset",
        )
        with pytest.raises(
            TypeError,
            match="keyword-only argument 'name' cannot be passed positionally",
        ):
            allotest.options_maybe("n")  # ty: ignore[too-many-positional-arguments]

    def test_options_positional_states_and_duplicates(self) -> None:
        assert allotest.options_maybe_pos("alice") == (
            "alice",
            "fallback",
            -1,
            "none",
            "unset",
        )
        assert allotest.options_maybe_pos(
            None, "nick", 8080, None, None
        ) == ("none", "nick", 8080, "none", "none")
        assert allotest.options_maybe_pos("n") == (
            "n",
            "fallback",
            -1,
            "none",
            "unset",
        )
        assert allotest.options_maybe_pos("n", payload=None) == (
            "n",
            "fallback",
            -1,
            "none",
            "none",
        )
        with pytest.raises(TypeError, match="multiple values for argument 'name'"):
            allotest.options_maybe_pos(
                "a",
                name="b",  # ty: ignore[parameter-already-assigned]
            )

    def test_fixed_maybe_parameters(self) -> None:
        assert allotest.maybe_fixed_string() == "unset"
        assert allotest.maybe_fixed_string(None) == "none"
        assert allotest.maybe_fixed_string("abc") == "abc"
        assert allotest.maybe_fixed_string(value="abc") == "abc"
        assert allotest.maybe_fixed_noargs() == "unset"
        assert allotest.maybe_fixed_noargs(None) == "none"
        assert allotest.maybe_fixed_noargs("abc") == "abc"
        with pytest.raises(TypeError, match="takes no keyword arguments"):
            allotest.maybe_fixed_noargs(
                value="abc",  # ty: ignore[unknown-argument]
            )

    def test_defaulted_maybe_parameters(self) -> None:
        assert allotest.maybe_default_string() == "fallback"
        assert allotest.maybe_default_string(None) == "none"
        assert allotest.maybe_default_string("x") == "x"
        assert allotest.maybe_default_none() == "none"
        assert allotest.maybe_default_none(None) == "none"
        assert allotest.maybe_default_none("x") == "x"
        assert allotest.maybe_default_int() == 5
        assert allotest.maybe_default_int(None) == -2
        assert allotest.maybe_default_int(7) == 7

    def test_maybe_object_and_manual_helpers(self) -> None:
        assert allotest.maybe_object_echo() is None
        assert allotest.maybe_object_echo(None) is None
        marker = object()
        assert allotest.maybe_object_echo(marker) is marker
        assert allotest.maybe_manual_null() == "unset"
        assert allotest.maybe_helper_from_py(None) == "none"
        assert allotest.maybe_helper_from_py(marker) == "value-object"

    def test_maybe_binary_bytes_mode(self) -> None:
        assert allotest.maybe_binary_echo() is None
        assert allotest.maybe_binary_echo(None) is None
        assert allotest.maybe_binary_echo(b"abc") == b"abc"
        with pytest.raises(TypeError):
            allotest.maybe_binary_echo(
                "abc",  # ty: ignore[invalid-argument-type]
            )

    def test_maybe_alloc_helpers(self) -> None:
        assert allotest.maybe_alloc_state() == -1
        assert allotest.maybe_alloc_state(None) == -2
        assert allotest.maybe_alloc_state(b"\x01\x02") == 3
