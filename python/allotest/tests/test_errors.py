"""Tests for all exception types and error mapping."""

import pytest

import allotest


class TestErrorHelpers:
    """Test py.clearError, SavedError, and py.newException."""

    def test_clear_error_clears_pending_exception(self) -> None:
        assert allotest.clear_error_after_raise() is False

    def test_saved_error_restores_original_after_cleanup_error(self) -> None:
        with pytest.raises(ValueError, match="original error"):
            allotest.saved_error_restores_original()

    def test_saved_error_no_pending(self) -> None:
        assert allotest.saved_error_no_pending() is True
        assert allotest.saved_error_no_pending_explicit() is True

    def test_new_exception_stop_async_iteration(self) -> None:
        exc = allotest.new_stop_async_iteration()
        assert isinstance(exc, StopAsyncIteration)
        assert exc.args == ()

    def test_new_exception_value_error_with_args(self) -> None:
        exc = allotest.new_value_error("bad value", 7)
        assert isinstance(exc, ValueError)
        assert exc.args == ("bad value", 7)

    def test_raise_new_exception_value_error_with_args(self) -> None:
        with pytest.raises(ValueError) as exc_info:
            allotest.raise_new_value_error("bad value", 7)
        assert exc_info.value.args == ("bad value", 7)


class TestExceptionTypes:
    """Test that each exception type can be raised correctly."""

    def test_type_error(self) -> None:
        with pytest.raises(TypeError, match="test type error"):
            allotest.raise_type_error()

    def test_value_error(self) -> None:
        with pytest.raises(ValueError, match="test value error"):
            allotest.raise_value_error()

    def test_runtime_error(self) -> None:
        with pytest.raises(RuntimeError, match="test runtime error"):
            allotest.raise_runtime_error()

    def test_zero_division_error(self) -> None:
        with pytest.raises(ZeroDivisionError, match="test zero division"):
            allotest.raise_zero_division()

    def test_overflow_error(self) -> None:
        with pytest.raises(OverflowError, match="test overflow error"):
            allotest.raise_overflow_error()

    def test_attribute_error(self) -> None:
        with pytest.raises(AttributeError, match="test attribute error"):
            allotest.raise_attribute_error()

    def test_index_error(self) -> None:
        with pytest.raises(IndexError, match="test index error"):
            allotest.raise_index_error()

    def test_key_error(self) -> None:
        with pytest.raises(KeyError, match="test key error"):
            allotest.raise_key_error()

    def test_memory_error(self) -> None:
        with pytest.raises(MemoryError, match="test memory error"):
            allotest.raise_memory_error()

    def test_base_exception(self) -> None:
        with pytest.raises(BaseException, match="test base exception") as exc_info:
            allotest.raise_base_exception()
        assert type(exc_info.value) is BaseException

    def test_exception(self) -> None:
        with pytest.raises(Exception, match="test exception") as exc_info:
            allotest.raise_exception()
        assert type(exc_info.value) is Exception

    def test_keyboard_interrupt(self) -> None:
        with pytest.raises(KeyboardInterrupt, match="test keyboard interrupt"):
            allotest.raise_keyboard_interrupt()

    def test_stop_async_iteration(self) -> None:
        with pytest.raises(StopAsyncIteration, match="test stop async iteration"):
            allotest.raise_stop_async_iteration()

    def test_stop_iteration_value(self) -> None:
        with pytest.raises(StopIteration) as exc_info:
            allotest.raise_stop_iteration_value(9)
        assert exc_info.value.value == 9


class TestDivide:
    """Test division with error handling."""

    def test_divide_normal(self) -> None:
        assert allotest.divide(10.0, 2.0) == pytest.approx(5.0)
        assert allotest.divide(1.0, 4.0) == pytest.approx(0.25)
        assert allotest.divide(-10.0, 2.0) == pytest.approx(-5.0)

    def test_divide_by_zero(self) -> None:
        with pytest.raises(ZeroDivisionError, match="division by zero"):
            allotest.divide(1.0, 0.0)

    def test_divide_zero_by_nonzero(self) -> None:
        assert allotest.divide(0.0, 5.0) == 0.0

    def test_divide_small_numbers(self) -> None:
        result = allotest.divide(1e-10, 1e-5)
        assert result == pytest.approx(1e-5)

    def test_divide_large_numbers(self) -> None:
        result = allotest.divide(1e100, 1e50)
        assert result == pytest.approx(1e50)


class TestErrorMapping:
    """Test error mapping from Zig errors to Python exceptions."""

    def test_mapped_not_found(self) -> None:
        with pytest.raises(KeyError, match="item not found"):
            allotest.raise_mapped("not_found")

    def test_mapped_invalid(self) -> None:
        with pytest.raises(ValueError, match="invalid input"):
            allotest.raise_mapped("invalid")

    def test_mapped_unknown_kind(self) -> None:
        with pytest.raises(ValueError, match="unknown error kind"):
            allotest.raise_mapped("something_else")


class TestExceptionInheritance:
    """Test that exceptions have correct inheritance."""

    def test_type_error_is_exception(self) -> None:
        with pytest.raises(TypeError) as exc_info:
            allotest.raise_type_error()
        assert isinstance(exc_info.value, Exception)

    def test_value_error_is_exception(self) -> None:
        with pytest.raises(ValueError) as exc_info:
            allotest.raise_value_error()
        assert isinstance(exc_info.value, Exception)

    def test_zero_division_is_arithmetic_error(self) -> None:
        with pytest.raises(ArithmeticError):
            allotest.raise_zero_division()

    def test_overflow_is_arithmetic_error(self) -> None:
        with pytest.raises(ArithmeticError):
            allotest.raise_overflow_error()

    def test_index_error_is_lookup_error(self) -> None:
        with pytest.raises(LookupError):
            allotest.raise_index_error()

    def test_key_error_is_lookup_error(self) -> None:
        with pytest.raises(LookupError):
            allotest.raise_key_error()


class TestExceptionContext:
    """Test exceptions in various contexts."""

    def test_exception_in_list_comprehension(self) -> None:
        with pytest.raises(ZeroDivisionError):
            [allotest.divide(x, 0.0) for x in [1.0, 2.0, 3.0]]

    def test_exception_does_not_corrupt_state(self) -> None:
        # Ensure exceptions don't leave things in a bad state
        try:
            allotest.raise_value_error()
        except ValueError:
            pass

        # Should still work normally after exception
        assert allotest.add(1, 2) == 3

    def test_multiple_exceptions_in_sequence(self) -> None:
        # Raise and catch multiple different exceptions
        for _ in range(3):
            with pytest.raises(TypeError):
                allotest.raise_type_error()
            with pytest.raises(ValueError):
                allotest.raise_value_error()
            with pytest.raises(RuntimeError):
                allotest.raise_runtime_error()

    def test_exception_preserves_message(self) -> None:
        try:
            allotest.raise_value_error()
        except ValueError as e:
            assert "test value error" in str(e)


class TestDynamicRaise:
    """Test dynamic slice and formatted message raises."""

    def test_raise_dynamic_slice(self) -> None:
        with pytest.raises(ValueError) as exc_info:
            allotest.raise_dynamic_slice("dynamic message")
        assert str(exc_info.value) == "dynamic message"
        assert exc_info.value.args == ("dynamic message",)

    def test_raise_dynamic_slice_empty(self) -> None:
        with pytest.raises(ValueError) as exc_info:
            allotest.raise_dynamic_slice("")
        assert str(exc_info.value) == ""

    def test_raise_dynamic_slice_long(self) -> None:
        message = "long-" + "x" * 400
        with pytest.raises(ValueError) as exc_info:
            allotest.raise_dynamic_slice(message)
        assert str(exc_info.value) == message

    def test_set_error_dynamic_slice(self) -> None:
        with pytest.raises(RuntimeError) as exc_info:
            allotest.raise_set_error_dynamic("set error message")
        assert str(exc_info.value) == "set error message"

    def test_raise_fmt(self) -> None:
        with pytest.raises(ValueError) as exc_info:
            allotest.raise_fmt(7, "widget")
        assert str(exc_info.value) == "value 7 for 'widget'"

    def test_raise_fmt_long_message_not_truncated(self) -> None:
        name = "n" * 300
        expected = f"value 42 for '{name}'"
        with pytest.raises(ValueError) as exc_info:
            allotest.raise_fmt(42, name)
        assert str(exc_info.value) == expected
