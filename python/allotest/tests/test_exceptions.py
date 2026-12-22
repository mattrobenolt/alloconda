"""Tests for custom exception types."""

import pickle

import pytest

import allotest


class TestCustomExceptionRegistration:
    def test_exception_registered_on_module(self) -> None:
        assert issubclass(allotest.MyError, Exception)
        assert issubclass(allotest.MyError, BaseException)
        assert allotest.MyError.__name__ == "MyError"
        assert allotest.MyError.__qualname__ == "MyError"
        assert allotest.MyError.__module__ == "allotest._allotest"
        assert allotest.MyError.__doc__ == "Custom test exception."

    def test_qualified_exception_registered_on_module(self) -> None:
        assert issubclass(allotest.QualifiedError, Exception)
        assert allotest.QualifiedError.__name__ == "QualifiedError"
        assert allotest.QualifiedError.__qualname__ == "QualifiedError"
        assert allotest.QualifiedError.__module__ == "allotest._allotest"
        assert allotest.QualifiedError.__doc__ == (
            "Custom test exception declared with a fully qualified name."
        )

    def test_type_object_returns_registered_type(self) -> None:
        assert allotest.my_error_type() is allotest.MyError

    def test_python_construction(self) -> None:
        err = allotest.MyError("hello", 42)
        assert isinstance(err, Exception)
        assert err.args == ("hello", 42)

    def test_pickle_roundtrip(self) -> None:
        err = allotest.MyError("x", 1)
        err.code = 7
        restored = pickle.loads(pickle.dumps(err))
        assert type(restored) is allotest.MyError
        assert restored.args == ("x", 1)
        assert restored.code == 7

    def test_qualified_exception_pickle_roundtrip(self) -> None:
        err = allotest.QualifiedError("qualified")
        restored = pickle.loads(pickle.dumps(err))
        assert type(restored) is allotest.QualifiedError
        assert restored.args == ("qualified",)


class TestCustomExceptionRaising:
    def test_raise_with_message(self) -> None:
        with pytest.raises(allotest.MyError, match="something went wrong") as exc_info:
            allotest.raise_my_error("something went wrong")
        assert isinstance(exc_info.value, Exception)
        assert exc_info.value.args == ("something went wrong",)

    def test_raise_object_with_attributes(self) -> None:
        with pytest.raises(allotest.MyError) as exc_info:
            allotest.raise_my_error_instance("bad input", 7)
        err = exc_info.value
        assert isinstance(err, Exception)
        assert err.args == ("bad input", 7)
        assert err.code == 7
        assert err.detail == "raised via raiseObject"
        assert "bad input" in str(err)

    def test_custom_exception_caught_as_base(self) -> None:
        caught = False
        try:
            allotest.raise_my_error("as base")
        except allotest.MyError as err:
            caught = isinstance(err, Exception)
        assert caught


class TestCustomExceptionDynamicMessages:
    def test_raise_dynamic_slice(self) -> None:
        with pytest.raises(allotest.MyError) as exc_info:
            allotest.raise_my_error_dynamic("custom dynamic")
        assert str(exc_info.value) == "custom dynamic"
        assert exc_info.value.args == ("custom dynamic",)

    def test_raise_fmt(self) -> None:
        with pytest.raises(allotest.MyError) as exc_info:
            allotest.raise_my_error_fmt("oops", 7)
        assert str(exc_info.value) == "bad input 'oops' (7)"
        assert exc_info.value.args == ("bad input 'oops' (7)",)

    def test_raise_fmt_long_message_not_truncated(self) -> None:
        message = "m" * 300
        expected = f"bad input '{message}' (1)"
        with pytest.raises(allotest.MyError) as exc_info:
            allotest.raise_my_error_fmt(message, 1)
        assert str(exc_info.value) == expected


class TestUnregisteredException:
    def test_raise_before_registration_is_safe(self) -> None:
        with pytest.raises(RuntimeError, match="not registered"):
            allotest.raise_unregistered_error()

    def test_new_before_registration_is_safe(self) -> None:
        with pytest.raises(RuntimeError, match="not registered"):
            allotest.new_unregistered_error()

    def test_type_object_before_registration_is_safe(self) -> None:
        with pytest.raises(RuntimeError, match="not registered"):
            allotest.unregistered_error_type()
