"""Tests for Object operations, callables, and attributes."""

import datetime
import sys
import uuid

import pytest

import allotest


def _runtime_string(*parts: str) -> str:
    """Build a runtime string that is not compile-time interned."""
    return "".join(parts)


class TestObjCall:
    """Test calling Python objects from Zig."""

    def test_call0(self) -> None:
        def func() -> int:
            return 42

        assert allotest.obj_call0(func) == 42

    def test_call0_lambda(self) -> None:
        result = allotest.obj_call0(lambda: "hello")
        assert result == "hello"

    def test_call0_builtin(self) -> None:
        result = allotest.obj_call0(list)
        assert result == []

    def test_call1(self) -> None:
        def func(x: int) -> int:
            return x * 2

        assert allotest.obj_call1(func, 21) == 42

    def test_call1_lambda(self) -> None:
        result = allotest.obj_call1(lambda x: x.upper(), "hello")
        assert result == "HELLO"

    def test_call1_builtin(self) -> None:
        result = allotest.obj_call1(str, 123)
        assert result == "123"

    def test_call2(self) -> None:
        def func(a: int, b: int) -> int:
            return a + b

        assert allotest.obj_call2(func, 10, 32) == 42

    def test_call2_lambda(self) -> None:
        result = allotest.obj_call2(lambda a, b: a * b, 6, 7)
        assert result == 42

    def test_call2_builtin(self) -> None:
        result = allotest.obj_call2(pow, 2, 10)
        assert result == 1024

    def test_call_not_callable(self) -> None:
        with pytest.raises(TypeError):
            allotest.obj_call0(42)

    def test_call_wrong_arg_count(self) -> None:
        with pytest.raises(TypeError):
            allotest.obj_call1(lambda: 1, "unused")


class TestObjCallKw:
    """Test calling Python objects with keyword arguments."""

    def test_callkw_empty(self) -> None:
        assert allotest.obj_callkw0(lambda: 42) == 42

    def test_callkw_keyword_only(self) -> None:
        def capture(*, value: int) -> int:
            return value

        assert allotest.obj_callkw1(capture, 42) == 42

    def test_callkw_positional_and_keyword(self) -> None:
        def combine(positional: int, *, keyword: int) -> int:
            return positional + keyword

        assert allotest.obj_callkw_mixed(combine, 40, 2) == 42

    def test_callkw_omits_null_optional_fields(self) -> None:
        assert allotest.obj_callkw_optional(allotest.kwargs_collect, 5, None) == {
            "required": 5
        }
        assert allotest.obj_callkw_optional(allotest.kwargs_collect, 5, 6) == {
            "required": 5,
            "optional": 6,
        }

    def test_callkw_dict_kwargs(self) -> None:
        def capture(**kwargs: object) -> dict[str, object]:
            return kwargs

        kwargs = {"a": 1, "b": "two"}
        assert allotest.obj_callkw_dict(capture, kwargs) == kwargs
        assert kwargs == {"a": 1, "b": "two"}

    def test_callkw_object_kwargs(self) -> None:
        def capture(**kwargs: object) -> dict[str, object]:
            return kwargs

        assert allotest.obj_callkw_object_kwargs(capture, {"x": 10}) == {"x": 10}
        with pytest.raises(TypeError, match="expected dict"):
            allotest.obj_callkw_object_kwargs(capture, 42)

    def test_callkw_does_not_consume_owned_wrapper(self) -> None:
        def capture(positional: int, *, value: int) -> tuple[int, int]:
            return positional, value

        first, second, preserved = allotest.obj_callkw_owned(capture)
        assert first == (1000011, 1000011)
        assert second == (1000011, 1000011)
        assert preserved == 1000011

    def test_callkw_result_refcount(self) -> None:
        sentinel = object()
        before = sys.getrefcount(sentinel)
        result = allotest.obj_callkw1(lambda *, value: value, sentinel)
        assert result is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del result
        assert sys.getrefcount(sentinel) == before

    def test_callkw_errors(self) -> None:
        with pytest.raises(TypeError):
            allotest.obj_callkw0(42)
        with pytest.raises(TypeError):
            allotest.obj_callkw1(lambda: 1, 1)
        with pytest.raises(TypeError):
            allotest.obj_callkw_mixed(lambda positional: positional, 1, 2)

        def boom(*, value: int) -> None:
            del value
            raise ValueError("kw boom")

        with pytest.raises(ValueError, match="kw boom"):
            allotest.obj_callkw1(boom, 1)
        # Subsequent calls still work after propagated exceptions.
        assert allotest.obj_callkw1(lambda *, value: value, 7) == 7


class TestObjAttributes:
    """Test getting and setting attributes on objects."""

    def test_getattr(self) -> None:
        class Obj:
            value = 42

        assert allotest.obj_getattr(Obj(), "value") == 42

    def test_getattr_method(self) -> None:
        result = allotest.obj_getattr("hello", "upper")
        assert callable(result)

    def test_getattr_missing(self) -> None:
        class Obj:
            pass

        with pytest.raises(AttributeError):
            allotest.obj_getattr(Obj(), "nonexistent")

    def test_setattr(self) -> None:
        class Obj:
            pass

        obj = Obj()
        result = allotest.obj_setattr(obj, "value", 42)
        assert result is True
        assert obj.value == 42  # ty: ignore[missing-attribute]

    def test_setattr_overwrite(self) -> None:
        class Obj:
            value = 1

        obj = Obj()
        allotest.obj_setattr(obj, "value", 999)
        assert obj.value == 999

    def test_setattr_multiple(self) -> None:
        class Obj:
            pass

        obj = Obj()
        allotest.obj_setattr(obj, "a", 1)
        allotest.obj_setattr(obj, "b", "two")
        allotest.obj_setattr(obj, "c", [3])
        assert obj.a == 1  # ty: ignore[missing-attribute]
        assert obj.b == "two"  # ty: ignore[missing-attribute]
        assert obj.c == [3]  # ty: ignore[missing-attribute]

    def test_setattr_owned_wrapper_reuse(self) -> None:
        class Obj:
            pass

        obj = Obj()
        assert allotest.obj_setattr_owned(obj) == 1000008
        assert obj.owned_value == 1000008  # ty: ignore[missing-attribute]

    def test_setattr_owned_wrapper_error(self) -> None:
        with pytest.raises(AttributeError):
            allotest.obj_setattr_owned(object())

    def test_object_from_owned_wrapper_is_not_consumed(self) -> None:
        assert allotest.object_from_owned() == 2000018


class TestObjMethods:
    """Test calling methods on objects."""

    def test_callmethod0(self) -> None:
        result = allotest.obj_callmethod0("hello", "upper")
        assert result == "HELLO"

    def test_callmethod0_list(self) -> None:
        lst = [3, 1, 2]
        lst_copy = lst.copy()
        allotest.obj_callmethod0(lst, "sort")
        assert lst == [1, 2, 3]
        assert lst_copy == [3, 1, 2]  # copy unchanged

    def test_callmethod0_returns_none(self) -> None:
        lst = [1, 2, 3]
        result = allotest.obj_callmethod0(lst, "clear")
        assert result is None
        assert lst == []

    def test_callmethod1(self) -> None:
        result = allotest.obj_callmethod1("hello world", "split", " ")
        assert result == ["hello", "world"]

    def test_callmethod1_list_append(self) -> None:
        lst = [1, 2]
        allotest.obj_callmethod1(lst, "append", 3)
        assert lst == [1, 2, 3]

    def test_callmethod1_str_count(self) -> None:
        result = allotest.obj_callmethod1("hello", "count", "l")
        assert result == 2

    def test_callmethod_missing_method(self) -> None:
        with pytest.raises(AttributeError):
            allotest.obj_callmethod0("hello", "nonexistent")

    def test_callmethod_wrong_args(self) -> None:
        with pytest.raises(TypeError):
            allotest.obj_callmethod1("hello", "upper", "unused")


class TestObjCallMethodKw:
    """Test calling Python methods with keyword arguments."""

    def test_callmethodkw_no_kwargs(self) -> None:
        class Target:
            def capture(self, *, value: int | None = None) -> int | None:
                return value

        assert allotest.obj_callmethodkw0(Target(), "capture") is None

    def test_callmethodkw_keyword(self) -> None:
        class Target:
            def capture(
                self, *, value: int | None = None, extra: int | None = None
            ) -> tuple[int | None, int | None]:
                return value, extra

        assert allotest.obj_callmethodkw1(Target(), "capture", 42) == (42, None)

    def test_callmethodkw_mixed(self) -> None:
        class Target:
            def combine(self, positional: int, *, keyword: int) -> int:
                return positional + keyword

        assert allotest.obj_callmethodkw_mixed(Target(), "combine", 40, 2) == 42

    def test_callmethodkw_errors(self) -> None:
        with pytest.raises(AttributeError):
            allotest.obj_callmethodkw1("hello", "missing", 1)
        with pytest.raises(TypeError):
            allotest.obj_callmethodkw1("hello", "upper", 1)


class TestInternedName:
    """Test py.InternedName lifecycle and interning."""

    def test_interned_name_echo_is_interned(self) -> None:
        raw = _runtime_string("_allotest", "_interned", "_echo")
        expected = sys.intern(raw)
        before = sys.getrefcount(expected)
        result = allotest.interned_name_echo(raw)
        assert result == raw
        assert result is expected
        assert sys.getrefcount(expected) == before + 1
        del result
        assert sys.getrefcount(expected) == before

    def test_interned_name_into_object_transfers(self) -> None:
        raw = _runtime_string("_allotest", "_interned", "_into", "_object")
        expected = sys.intern(raw)
        before = sys.getrefcount(expected)
        result = allotest.interned_name_into_object(raw)
        assert result == raw
        assert result is expected
        assert sys.getrefcount(expected) == before + 1
        del result
        assert sys.getrefcount(expected) == before

    def test_interned_name_churn_does_not_leak(self) -> None:
        raw = _runtime_string("_allotest", "_interned", "_churn")
        expected = sys.intern(raw)
        before = sys.getrefcount(expected)
        allotest.interned_name_churn(raw, 1000)
        assert sys.getrefcount(expected) == before

    def test_interned_name_optional_churn_does_not_leak(self) -> None:
        raw = _runtime_string("_allotest", "_interned", "_optional", "_churn")
        expected = sys.intern(raw)
        before = sys.getrefcount(expected)
        allotest.interned_name_optional_churn(raw, 1000)
        assert sys.getrefcount(expected) == before


class TestObjCallMethodObj:
    """Test Object.callMethodObj* fast method-call helpers."""

    def test_callmethodobj0(self) -> None:
        assert allotest.obj_callmethodobj0("hello", "upper") == "HELLO"

    def test_callmethodobj0_list_sort(self) -> None:
        lst = [3, 1, 2]
        allotest.obj_callmethodobj0(lst, "sort")
        assert lst == [1, 2, 3]

    def test_callmethodobj1(self) -> None:
        assert allotest.obj_callmethodobj1("hello world", "split", " ") == [
            "hello",
            "world",
        ]

    def test_callmethodobj1_list_append(self) -> None:
        lst = [1, 2]
        allotest.obj_callmethodobj1(lst, "append", 3)
        assert lst == [1, 2, 3]

    def test_callmethodobj2(self) -> None:
        assert allotest.obj_callmethodobj2("{} {}", "format", 1, 2) == "1 2"

    def test_callmethodobj2_custom(self) -> None:
        class Target:
            def combine(self, a: int, b: int) -> int:
                return a + b

        assert allotest.obj_callmethodobj2(Target(), "combine", 40, 2) == 42

    def test_callmethodobj_noargs(self) -> None:
        assert allotest.obj_callmethodobj_noargs("hello", "upper") == "HELLO"

    def test_callmethodobj_onearg(self) -> None:
        assert allotest.obj_callmethodobj_onearg("hello world", "split", " ") == [
            "hello",
            "world",
        ]

    def test_callmethodobj_onearg_int(self) -> None:
        lst = [1, 2]
        assert allotest.obj_callmethodobj_onearg_int(lst, "append", 42) is None
        assert lst == [1, 2, 42]

    def test_callmethodobj_named_borrowed_name_refcount(self) -> None:
        # Pre-intern the name so the lookup does not add a new intern-table
        # reference to it; the helper itself must borrow without refcount churn.
        name = sys.intern(_runtime_string("up", "per"))
        before = sys.getrefcount(name)
        result = allotest.obj_callmethodobj_named("hello", name)
        assert result == "HELLO"
        assert sys.getrefcount(name) == before

    def test_callmethodobj_named_owned_name_reuse(self) -> None:
        name = sys.intern(_runtime_string("up", "per"))
        before = sys.getrefcount(name)
        result = allotest.obj_callmethodobj_named_owned("hello", name)
        assert result == "HELLO"
        assert sys.getrefcount(name) == before

    def test_callmethodobj_onearg_does_not_consume_arg(self) -> None:
        sentinel = object()

        class Target:
            def echo(self, value: object) -> object:
                return value

        before = sys.getrefcount(sentinel)
        result = allotest.obj_callmethodobj_onearg(Target(), "echo", sentinel)
        assert result is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del result
        assert sys.getrefcount(sentinel) == before

    def test_callmethodobj_result_refcount(self) -> None:
        sentinel = object()

        class Target:
            def get(self) -> object:
                return sentinel

        before = sys.getrefcount(sentinel)
        result = allotest.obj_callmethodobj_noargs(Target(), "get")
        assert result is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del result
        assert sys.getrefcount(sentinel) == before

    def test_callmethodobj_errors(self) -> None:
        with pytest.raises(AttributeError):
            allotest.obj_callmethodobj0("hello", "nonexistent")
        with pytest.raises(AttributeError):
            allotest.obj_callmethodobj1("hello", "nonexistent", 1)
        with pytest.raises(AttributeError):
            allotest.obj_callmethodobj2("hello", "nonexistent", 1, 2)
        with pytest.raises(AttributeError):
            allotest.obj_callmethodobj_noargs("hello", "nonexistent")
        with pytest.raises(AttributeError):
            allotest.obj_callmethodobj_onearg("hello", "nonexistent", 1)
        with pytest.raises(AttributeError):
            allotest.obj_callmethodobj_named("hello", "nonexistent")
        with pytest.raises(TypeError):
            allotest.obj_callmethodobj1("hello", "upper", "unused")
        with pytest.raises(TypeError):
            allotest.obj_callmethodobj_named("hello", 42)

        class Target:
            def boom(self) -> None:
                raise ValueError("callMethodObj boom")

        with pytest.raises(ValueError, match="callMethodObj boom"):
            allotest.obj_callmethodobj_noargs(Target(), "boom")
        assert allotest.obj_callmethodobj0("hello", "upper") == "HELLO"

    def test_callmethodobj_error_does_not_leak_interned_name(self) -> None:
        raw = _runtime_string("_allotest", "_missing", "_name")
        expected = sys.intern(raw)
        # CPython's AttributeError retains the attribute name (and may add an
        # intern-table reference on first use), so measure steady-state growth
        # across repeated failures to catch a missing InternedName.deinit().
        with pytest.raises(AttributeError):
            allotest.obj_callmethodobj_noargs("hello", raw)
        baseline = sys.getrefcount(expected)
        for _ in range(5):
            with pytest.raises(AttributeError):
                allotest.obj_callmethodobj_noargs("hello", raw)
        assert sys.getrefcount(expected) == baseline

    def test_benchmark_helpers(self) -> None:
        class Target:
            def __init__(self) -> None:
                self.total = 0

            def done(self) -> None:
                pass

            def set_result(self, value: int) -> None:
                self.total += value

        target = Target()
        allotest.bench_call_method(target, "done", 5, False)
        allotest.bench_call_method(target, "done", 5, True)
        allotest.bench_call_method_one_arg(target, "set_result", 2, 5, False)
        allotest.bench_call_method_one_arg(target, "set_result", 2, 5, True)
        assert target.total == 20


class TestIsCallable:
    """Test callable detection."""

    def test_function_is_callable(self) -> None:
        def func() -> None:
            pass

        assert allotest.obj_is_callable(func) is True

    def test_lambda_is_callable(self) -> None:
        assert allotest.obj_is_callable(lambda: None) is True

    def test_class_is_callable(self) -> None:
        class Cls:
            pass

        assert allotest.obj_is_callable(Cls) is True

    def test_builtin_is_callable(self) -> None:
        assert allotest.obj_is_callable(len) is True
        assert allotest.obj_is_callable(print) is True
        assert allotest.obj_is_callable(str) is True

    def test_method_is_callable(self) -> None:
        assert allotest.obj_is_callable("hello".upper) is True

    def test_int_not_callable(self) -> None:
        assert allotest.obj_is_callable(42) is False

    def test_string_not_callable(self) -> None:
        assert allotest.obj_is_callable("hello") is False

    def test_list_not_callable(self) -> None:
        assert allotest.obj_is_callable([1, 2, 3]) is False

    def test_none_not_callable(self) -> None:
        assert allotest.obj_is_callable(None) is False

    def test_callable_instance(self) -> None:
        class Callable:
            def __call__(self) -> int:
                return 42

        assert allotest.obj_is_callable(Callable()) is True


class TestIsNone:
    """Test None detection."""

    def test_none_is_none(self) -> None:
        assert allotest.obj_is_none(None) is True

    def test_int_is_not_none(self) -> None:
        assert allotest.obj_is_none(0) is False
        assert allotest.obj_is_none(42) is False

    def test_string_is_not_none(self) -> None:
        assert allotest.obj_is_none("") is False
        assert allotest.obj_is_none("None") is False

    def test_false_is_not_none(self) -> None:
        assert allotest.obj_is_none(False) is False

    def test_empty_collections_not_none(self) -> None:
        assert allotest.obj_is_none([]) is False
        assert allotest.obj_is_none({}) is False
        assert allotest.obj_is_none(()) is False


class TestTypeChecks:
    """Test type checking functions."""

    def test_is_unicode(self) -> None:
        assert allotest.is_unicode("hello") is True
        assert allotest.is_unicode("") is True
        assert allotest.is_unicode("\u00e9") is True
        assert allotest.is_unicode(b"hello") is False
        assert allotest.is_unicode(42) is False

    def test_is_bytes(self) -> None:
        assert allotest.is_bytes(b"hello") is True
        assert allotest.is_bytes(b"") is True
        assert allotest.is_bytes("hello") is False
        assert allotest.is_bytes(42) is False

    def test_is_bool(self) -> None:
        assert allotest.is_bool(True) is True
        assert allotest.is_bool(False) is True
        # Note: In Python, bool is a subclass of int, so behavior may vary
        assert allotest.is_bool(1) is False
        assert allotest.is_bool(0) is False
        assert allotest.is_bool("True") is False

    def test_is_int(self) -> None:
        assert allotest.is_int(42) is True
        assert allotest.is_int(0) is True
        assert allotest.is_int(-999) is True
        assert allotest.is_int(3.14) is False
        assert allotest.is_int("42") is False
        # Note: bool is a subclass of int in Python
        assert allotest.is_int(True) is True

    def test_is_float(self) -> None:
        assert allotest.is_float(3.14) is True
        assert allotest.is_float(0.0) is True
        assert allotest.is_float(-1.5) is True
        assert allotest.is_float(42) is False
        assert allotest.is_float("3.14") is False

    def test_is_list(self) -> None:
        assert allotest.is_list([]) is True
        assert allotest.is_list([1, 2, 3]) is True
        assert allotest.is_list(()) is False
        assert allotest.is_list("hello") is False

    def test_is_tuple(self) -> None:
        assert allotest.is_tuple(()) is True
        assert allotest.is_tuple((1, 2, 3)) is True
        assert allotest.is_tuple([]) is False
        assert allotest.is_tuple("hello") is False

    def test_is_dict(self) -> None:
        assert allotest.is_dict({}) is True
        assert allotest.is_dict({"a": 1}) is True
        assert allotest.is_dict([]) is False
        assert allotest.is_dict("hello") is False


class TestIsInstance:
    """Test Object.isInstance against runtime Python types."""

    def test_true_and_false(self) -> None:
        assert allotest.obj_is_instance(1, int) is True
        assert allotest.obj_is_instance(1, str) is False
        assert allotest.obj_is_instance("hello", str) is True
        assert allotest.obj_is_instance(None, type(None)) is True

    def test_subclasses(self) -> None:
        class MyInt(int):
            pass

        class MyList(list):
            pass

        assert allotest.obj_is_instance(True, int) is True
        assert allotest.obj_is_instance(1, bool) is False
        assert allotest.obj_is_instance(MyInt(1), int) is True
        assert allotest.obj_is_instance(MyInt(1), MyInt) is True
        values = MyList([1, 2])
        assert allotest.obj_is_instance(values, list) is True
        assert allotest.obj_is_instance(values, MyList) is True
        assert allotest.obj_is_instance([1, 2], MyList) is False

    def test_runtime_stdlib_types(self) -> None:
        moment = datetime.datetime(2024, 1, 2)
        assert allotest.obj_is_instance(moment, datetime.datetime) is True
        assert allotest.obj_is_instance(moment, datetime.date) is True
        assert (
            allotest.obj_is_instance(datetime.date(2024, 1, 2), datetime.datetime)
            is False
        )
        value = uuid.UUID(bytes=bytes(range(16)))
        assert allotest.obj_is_instance(value, uuid.UUID) is True
        assert allotest.obj_is_instance(value, str) is False

    def test_zig_classes(self) -> None:
        assert (
            allotest.obj_is_instance(allotest.PayloadBox(1), allotest.PayloadBox)
            is True
        )
        assert allotest.obj_is_instance(allotest.Adder(), allotest.PayloadBox) is False

        class PyAdder(allotest.BaseAdder):
            pass

        assert allotest.obj_is_instance(PyAdder(), allotest.BaseAdder) is True
        assert allotest.obj_is_instance(PyAdder(), allotest.Adder) is False

    def test_tuple_of_types(self) -> None:
        assert allotest.obj_is_instance(1, (int, str)) is True
        assert allotest.obj_is_instance(1.5, (int, str)) is False

    def test_non_type_raises_type_error(self) -> None:
        with pytest.raises(TypeError):
            allotest.obj_is_instance(1, 42)
        with pytest.raises(TypeError):
            allotest.obj_is_instance("x", "int")
        assert allotest.obj_is_instance(1, int) is True

    def test_custom_instancecheck_error_propagates(self) -> None:
        class Meta(type):
            def __instancecheck__(cls, instance: object) -> bool:
                del cls, instance
                raise ValueError("instancecheck boom")

        class Weird(metaclass=Meta):
            pass

        with pytest.raises(ValueError, match="instancecheck boom"):
            allotest.obj_is_instance(1, Weird)
        assert allotest.obj_is_instance(1, int) is True


class TestObjectReprAndEquals:
    """Test Object.repr, Object.equals, and py.notImplemented."""

    def test_repr_matches_python_repr(self) -> None:
        for value in ["hi", 42, [1, 2], None, True]:
            assert allotest.obj_repr(value) == repr(value)

    def test_repr_uses_custom_dunder_repr(self) -> None:
        obj = allotest.DunderBasics()
        obj.value = 3
        assert allotest.obj_repr(obj) == "DunderBasics(3)"

    def test_equals_uses_rich_compare_bool(self) -> None:
        assert allotest.obj_equals(1, 1) is True
        assert allotest.obj_equals(1, 2) is False
        assert allotest.obj_equals(1, "1") is False
        assert allotest.obj_equals([1, 2], [1, 2]) is True
        assert allotest.obj_equals(None, None) is True

    def test_equals_with_custom_rich_compare(self) -> None:
        a = allotest.NullableCompare(5)
        b = allotest.NullableCompare(5)
        c = allotest.NullableCompare(6)
        assert allotest.obj_equals(a, b) is True
        assert allotest.obj_equals(a, c) is False
        assert allotest.obj_equals(a, "x") is False

    def test_not_implemented_helper(self) -> None:
        assert allotest.get_not_implemented() is NotImplemented
