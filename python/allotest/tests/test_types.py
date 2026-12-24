"""Tests for List, Dict, Tuple, Bytes, and Buffer operations."""

import gc
import sys
import weakref

import pytest

import allotest


class TestBytes:
    """Test bytes operations."""

    def test_bytes_len(self) -> None:
        assert allotest.bytes_len(b"hello") == 5
        assert allotest.bytes_len(b"") == 0
        assert allotest.bytes_len(b"\x00\x01\x02") == 3

    def test_bytes_slice(self) -> None:
        data = b"hello world"
        assert allotest.bytes_slice(data, 0, 5) == b"hello"
        assert allotest.bytes_slice(data, 6, 11) == b"world"
        assert allotest.bytes_slice(data, 0, 0) == b""
        assert allotest.bytes_slice(data, 3, 3) == b""

    def test_bytes_slice_out_of_bounds(self) -> None:
        data = b"hello"
        with pytest.raises(IndexError, match="slice out of bounds"):
            allotest.bytes_slice(data, 0, 100)
        with pytest.raises(IndexError, match="slice out of bounds"):
            allotest.bytes_slice(data, 10, 20)

    def test_bytes_slice_invalid_range(self) -> None:
        data = b"hello"
        with pytest.raises(IndexError, match="slice out of bounds"):
            allotest.bytes_slice(data, 3, 1)  # start > end

    def test_bytes_create(self) -> None:
        assert allotest.bytes_create("hello") == b"hello"
        assert allotest.bytes_create("") == b""
        assert allotest.bytes_create("unicode: \u00e9") == b"unicode: \xc3\xa9"


class TestBuffer:
    """Test buffer protocol operations."""

    def test_buffer_len(self) -> None:
        assert allotest.buffer_len(b"hello") == 5
        assert allotest.buffer_len(bytearray(b"hello")) == 5
        assert allotest.buffer_len(memoryview(b"hello")) == 5
        assert allotest.buffer_len(memoryview(b"hello")[1:4]) == 3

    def test_buffer_sum(self) -> None:
        assert allotest.buffer_sum(b"\x01\x02\x03") == 6
        assert allotest.buffer_sum(bytearray(b"\x01\x02\x03")) == 6
        assert allotest.buffer_sum(memoryview(b"\x01\x02\x03")) == 6

    def test_buffer_type_error(self) -> None:
        with pytest.raises(TypeError):
            allotest.buffer_len("not-bytes")  # ty: ignore[invalid-argument-type]


class TestBytesView:
    """Test bytes view operations."""

    def test_bytes_view_len(self) -> None:
        assert allotest.bytes_view_len(b"hello") == 5
        assert allotest.bytes_view_len(bytearray(b"hello")) == 5
        assert allotest.bytes_view_len(memoryview(b"hello")) == 5
        assert allotest.bytes_view_len(memoryview(b"hello")[1:4]) == 3

    def test_bytes_view_sum(self) -> None:
        assert allotest.bytes_view_sum(b"\x01\x02\x03") == 6
        assert allotest.bytes_view_sum(bytearray(b"\x01\x02\x03")) == 6
        assert allotest.bytes_view_sum(memoryview(b"\x01\x02\x03")) == 6

    def test_bytes_view_is_buffer(self) -> None:
        assert allotest.bytes_view_is_buffer(b"hello") is False
        assert allotest.bytes_view_is_buffer(bytearray(b"hello")) is True
        assert allotest.bytes_view_is_buffer(memoryview(b"hello")) is True

    def test_bytes_view_type_error(self) -> None:
        with pytest.raises(TypeError):
            allotest.bytes_view_len("not-bytes")  # ty: ignore[invalid-argument-type]


class TestStrOrBytes:
    """Test py.StrOrBytes wrapper for str and bytes-like inputs."""

    def test_str(self) -> None:
        assert allotest.str_or_bytes_len("hello") == 5
        assert allotest.str_or_bytes_copy("hello") == b"hello"
        assert allotest.str_or_bytes_copy("unicode: \u00e9") == "unicode: \u00e9".encode()
        assert allotest.str_or_bytes_len("") == 0
        assert allotest.str_or_bytes_sum("abc") == ord("a") + ord("b") + ord("c")

    def test_bytes(self) -> None:
        assert allotest.str_or_bytes_len(b"hello") == 5
        assert allotest.str_or_bytes_copy(b"hello") == b"hello"
        assert allotest.str_or_bytes_sum(b"\x01\x02\x03") == 6

    def test_bytearray(self) -> None:
        assert allotest.str_or_bytes_len(bytearray(b"hello")) == 5
        assert allotest.str_or_bytes_copy(bytearray(b"hello")) == b"hello"
        assert allotest.str_or_bytes_sum(bytearray(b"\x01\x02\x03")) == 6

    def test_memoryview(self) -> None:
        assert allotest.str_or_bytes_len(memoryview(b"hello")) == 5
        assert allotest.str_or_bytes_copy(memoryview(b"hello")[1:4]) == b"ell"
        assert allotest.str_or_bytes_sum(memoryview(b"\x01\x02\x03")) == 6

    def test_type_error(self) -> None:
        with pytest.raises(TypeError, match="expected str, bytes, bytearray, or memoryview"):
            allotest.str_or_bytes_len(123)  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError, match="expected str, bytes, bytearray, or memoryview"):
            allotest.str_or_bytes_copy(["not", "bytes"])  # ty: ignore[invalid-argument-type]

    def test_deinit_releases_buffer_view(self) -> None:
        data = bytearray(b"abc")
        assert allotest.str_or_bytes_copy(data) == b"abc"
        data.append(ord("d"))
        assert data == bytearray(b"abcd")
        data2 = bytearray(b"xyz")
        assert allotest.str_or_bytes_len(data2) == 3
        data2.extend(b"!")
        assert data2 == bytearray(b"xyz!")


class TestIntConversion:
    """Test integer conversion helpers."""

    def test_int64_or_uint64_signed(self) -> None:
        kind, value = allotest.int64_or_uint64(42)
        assert kind is True
        assert value == 42
        kind, value = allotest.int64_or_uint64(-1)
        assert kind is True
        assert value == -1

    def test_int64_or_uint64_unsigned(self) -> None:
        value = 2**63
        kind, out = allotest.int64_or_uint64(value)
        assert kind is False
        assert out == value

    def test_int64_or_uint64_overflow(self) -> None:
        with pytest.raises(OverflowError):
            allotest.int64_or_uint64(2**64)
        with pytest.raises(OverflowError):
            allotest.int64_or_uint64(-(2**63) - 1)

    def test_int64_or_uint64_type_error(self) -> None:
        with pytest.raises(TypeError):
            allotest.int64_or_uint64("not-int")  # ty: ignore[invalid-argument-type]

    def test_mask_u32(self) -> None:
        assert allotest.mask_u32(0xFFFFFFFF) == 0xFFFFFFFF
        assert allotest.mask_u32(0x1_0000_0000) == 0
        assert allotest.mask_u32(-1) == 0xFFFFFFFF

    def test_mask_u64(self) -> None:
        assert allotest.mask_u64(0xFFFFFFFFFFFFFFFF) == 0xFFFFFFFFFFFFFFFF
        assert allotest.mask_u64(0x1_0000_0000_0000_0000) == 0
        assert allotest.mask_u64(-1) == 0xFFFFFFFFFFFFFFFF

    # TODO: BigInt/Int disabled for now; revisit once allocator boundary is explicit.
    # def test_bigint_to_string(self) -> None:
    #     value = 2**200
    #     assert allotest.bigint_to_string(value) == str(value)
    #     negative = -(2**200) + 123
    #     assert allotest.bigint_to_string(negative) == str(negative)
    #
    # def test_bigint_roundtrip(self) -> None:
    #     value = 2**200
    #     assert allotest.bigint_roundtrip(value) == value
    #     negative = -(2**200) + 123
    #     assert allotest.bigint_roundtrip(negative) == negative
    #
    # def test_int_roundtrip(self) -> None:
    #     assert allotest.int_roundtrip(123) == 123
    #     assert allotest.int_roundtrip(-456) == -456
    #     value = 2**200
    #     assert allotest.int_roundtrip(value) == value
    #     negative = -(2**200) + 123
    #     assert allotest.int_roundtrip(negative) == negative


class TestOverflowCheckedInt:
    """Test Object.asI64Overflow and Long.asI64Overflow."""

    def test_in_range(self) -> None:
        for func in (allotest.obj_as_i64_overflow, allotest.long_as_i64_overflow):
            assert func(0) == (0, 0, False)
            assert func(42) == (42, 0, False)
            assert func(-1) == (-1, 0, False)
            assert func(2**63 - 1) == (2**63 - 1, 0, False)
            assert func(-(2**63)) == (-(2**63), 0, False)
            assert func(True) == (1, 0, False)
            assert func(False) == (0, 0, False)

    def test_positive_overflow(self) -> None:
        for func in (allotest.obj_as_i64_overflow, allotest.long_as_i64_overflow):
            value, overflow, error_set = func(2**63)
            assert value == -1
            assert overflow > 0
            assert error_set is False
            value, overflow, error_set = func(2**100)
            assert value == -1
            assert overflow > 0
            assert error_set is False

    def test_negative_overflow(self) -> None:
        for func in (allotest.obj_as_i64_overflow, allotest.long_as_i64_overflow):
            value, overflow, error_set = func(-(2**63) - 1)
            assert value == -1
            assert overflow < 0
            assert error_set is False
            value, overflow, error_set = func(-(2**100))
            assert value == -1
            assert overflow < 0
            assert error_set is False

    def test_non_int_type_error(self) -> None:
        for func in (allotest.obj_as_i64_overflow, allotest.long_as_i64_overflow):
            for bad in ("42", 3.14, None, object()):
                with pytest.raises(TypeError, match="expected int"):
                    func(bad)
            # A caught TypeError does not leave an exception set.
            assert func(7) == (7, 0, False)


class TestList:
    """Test list operations."""

    def test_list_len(self) -> None:
        assert allotest.list_len([1, 2, 3]) == 3
        assert allotest.list_len([]) == 0
        assert allotest.list_len(["a", "b"]) == 2

    def test_list_get(self) -> None:
        lst = [10, 20, 30]
        assert allotest.list_get(lst, 0) == 10
        assert allotest.list_get(lst, 1) == 20
        assert allotest.list_get(lst, 2) == 30

    def test_list_get_mixed_types(self) -> None:
        lst = ["hello", 42, None]
        assert allotest.list_get(lst, 0) == "hello"
        assert allotest.list_get(lst, 1) == 42
        assert allotest.list_get(lst, 2) is None

    def test_list_get_borrowed_item_refcount(self) -> None:
        sentinel = object()
        lst = [sentinel]
        before = sys.getrefcount(sentinel)
        result = allotest.list_get(lst, 0)
        assert result is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del result
        assert sys.getrefcount(sentinel) == before

    def test_list_sum(self) -> None:
        assert allotest.list_sum([1, 2, 3]) == 6
        assert allotest.list_sum([]) == 0
        assert allotest.list_sum([-1, 0, 1]) == 0
        assert allotest.list_sum([100]) == 100

    def test_list_create(self) -> None:
        result = allotest.list_create(1, 2, 3)
        assert result == [1, 2, 3]
        assert isinstance(result, list)

    def test_list_append(self) -> None:
        lst = [1, 2]
        result = allotest.list_append(lst, 3)
        assert result == [1, 2, 3]
        # Should modify in place and return same list
        assert result is lst

    def test_list_append_to_empty(self) -> None:
        lst: list[int] = []
        result = allotest.list_append(lst, 42)
        assert result == [42]
        assert result is lst

    def test_list_set(self) -> None:
        lst = [1, 2, 3]
        result = allotest.list_set(lst, 1, 99)
        assert result == [1, 99, 3]
        assert result is lst

    def test_list_set_first_last(self) -> None:
        lst = [10, 20, 30]
        allotest.list_set(lst, 0, 100)
        assert lst[0] == 100
        allotest.list_set(lst, 2, 300)
        assert lst[2] == 300


class TestHelperOwnership:
    """Passing owned wrappers to helpers must not consume them."""

    def test_list_owned_append_reuse(self) -> None:
        assert allotest.list_owned_append() == [1000003, 1000003]

    def test_list_owned_set_reuse(self) -> None:
        assert allotest.list_owned_set() == [1000004, 1000004]

    def test_list_owned_set_error_preserves_wrapper_and_list(self) -> None:
        assert allotest.list_owned_set_error() == 1000005

    def test_dict_owned_set_item_reuse(self) -> None:
        assert allotest.dict_owned_set_item() == {"owned_dict_key": 1000006}

    def test_tuple_owned_set_reuse(self) -> None:
        assert allotest.tuple_owned_set() == (1000007, 1000007)


class TestConsumingSetters:
    """Test List.setOwned and Tuple.setOwned consuming ownership transfer."""

    def test_list_set_owned_borrowed_transfers_reference(self) -> None:
        sentinel = object()
        lst: list[object] = [None]
        before = sys.getrefcount(sentinel)
        result = allotest.list_set_owned_borrowed(lst, 0, sentinel)
        assert result is lst
        assert result[0] is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        result.clear()
        assert sys.getrefcount(sentinel) == before

    def test_list_set_owned_owned_transfers_without_extra_incref(self) -> None:
        sentinel = object()
        lst: list[object] = [None]
        before = sys.getrefcount(sentinel)
        result = allotest.list_set_owned_owned(lst, 0, sentinel)
        assert result is lst
        assert result[0] is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        result.clear()
        assert sys.getrefcount(sentinel) == before

    def test_list_set_owned_borrowed_error_does_not_leak(self) -> None:
        sentinel = object()
        lst: list[object] = [1]
        before = sys.getrefcount(sentinel)
        with pytest.raises(IndexError):
            allotest.list_set_owned_borrowed(lst, 5, sentinel)
        assert lst == [1]
        assert sys.getrefcount(sentinel) == before

    def test_list_set_owned_owned_error_does_not_leak(self) -> None:
        sentinel = object()
        lst: list[object] = [1]
        before = sys.getrefcount(sentinel)
        with pytest.raises(IndexError):
            allotest.list_set_owned_owned(lst, 5, sentinel)
        assert lst == [1]
        assert sys.getrefcount(sentinel) == before

    def test_list_set_owned_error_releases_last_reference(self) -> None:
        class Target:
            pass

        target = Target()
        ref = weakref.ref(target)
        lst: list[object] = [1]
        before = sys.getrefcount(target)
        for _ in range(3):
            with pytest.raises(IndexError):
                allotest.list_set_owned_owned(lst, 5, target)
        assert sys.getrefcount(target) == before
        del target
        gc.collect()
        assert ref() is None

    def test_list_set_owned_borrowed_bytes(self) -> None:
        data = bytes(bytearray(b"alloconda-consume-bytes"))
        lst: list[object] = [None]
        before = sys.getrefcount(data)
        result = allotest.list_set_owned_borrowed_bytes(lst, 0, data)
        assert result is lst
        assert result[0] is data
        assert sys.getrefcount(data) == before + 1
        result.clear()
        assert sys.getrefcount(data) == before

    def test_list_set_owned_owned_bytes(self) -> None:
        data = bytes(bytearray(b"alloconda-owned-bytes"))
        lst: list[object] = [None]
        before = sys.getrefcount(data)
        result = allotest.list_set_owned_owned_bytes(lst, 0, data)
        assert result is lst
        assert result[0] is data
        assert sys.getrefcount(data) == before + 1
        result.clear()
        assert sys.getrefcount(data) == before

    def test_list_set_owned_int(self) -> None:
        lst = [0]
        result = allotest.list_set_owned_int(lst, 0, 7)
        assert result is lst
        assert result == [7]

    def test_tuple_set_owned_borrowed_transfers_reference(self) -> None:
        sentinel = object()
        before = sys.getrefcount(sentinel)
        result = allotest.tuple_set_owned_borrowed(sentinel, 0)
        assert len(result) == 1
        assert result[0] is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del result
        assert sys.getrefcount(sentinel) == before

    def test_tuple_set_owned_borrowed_error_does_not_leak(self) -> None:
        sentinel = object()
        before = sys.getrefcount(sentinel)
        with pytest.raises(IndexError):
            allotest.tuple_set_owned_borrowed(sentinel, 1)
        assert sys.getrefcount(sentinel) == before

    def test_tuple_set_owned_owned_transfers_without_extra_incref(self) -> None:
        sentinel = object()
        before = sys.getrefcount(sentinel)
        result = allotest.tuple_set_owned_owned(sentinel)
        assert len(result) == 1
        assert result[0] is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del result
        assert sys.getrefcount(sentinel) == before

    def test_tuple_set_owned_owned_error_does_not_leak(self) -> None:
        sentinel = object()
        before = sys.getrefcount(sentinel)
        with pytest.raises(IndexError):
            allotest.tuple_set_owned_owned_error(sentinel)
        assert sys.getrefcount(sentinel) == before


class TestDict:
    """Test dict operations."""

    def test_dict_len(self) -> None:
        assert allotest.dict_len({"a": 1, "b": 2}) == 2
        assert allotest.dict_len({}) == 0
        assert allotest.dict_len({"x": 1}) == 1

    def test_dict_get(self) -> None:
        d = {"a": 1, "b": 2}
        assert allotest.dict_get(d, "a") == 1
        assert allotest.dict_get(d, "b") == 2

    def test_dict_get_missing(self) -> None:
        d = {"a": 1}
        assert allotest.dict_get(d, "missing") is None

    def test_dict_get_empty(self) -> None:
        d: dict[str, int] = {}
        assert allotest.dict_get(d, "anything") is None

    def test_dict_create(self) -> None:
        result = allotest.dict_create("key", 42)
        assert result == {"key": 42}
        assert isinstance(result, dict)

    def test_dict_create_various_keys(self) -> None:
        assert allotest.dict_create("", 0) == {"": 0}
        assert allotest.dict_create("long_key_name", 999) == {"long_key_name": 999}

    def test_dict_set(self) -> None:
        d = {"a": 1}
        result = allotest.dict_set(d, "b", 2)
        assert result == {"a": 1, "b": 2}
        assert result is d

    def test_dict_set_overwrite(self) -> None:
        d = {"a": 1}
        allotest.dict_set(d, "a", 99)
        assert d["a"] == 99

    def test_dict_keys(self) -> None:
        d = {"a": 1, "b": 2, "c": 3}
        keys = allotest.dict_keys(d)
        assert isinstance(keys, list)
        assert set(keys) == {"a", "b", "c"}

    def test_dict_keys_empty(self) -> None:
        d: dict[str, int] = {}
        keys = allotest.dict_keys(d)
        assert keys == []

    def test_dict_keys_single(self) -> None:
        d = {"only": 1}
        keys = allotest.dict_keys(d)
        assert keys == ["only"]


class TestTuple:
    """Test tuple operations."""

    def test_tuple_len(self) -> None:
        assert allotest.tuple_len((1, 2, 3)) == 3
        assert allotest.tuple_len(()) == 0
        assert allotest.tuple_len((42,)) == 1

    def test_tuple_get(self) -> None:
        t = (10, 20, 30)
        assert allotest.tuple_get(t, 0) == 10
        assert allotest.tuple_get(t, 1) == 20
        assert allotest.tuple_get(t, 2) == 30

    def test_tuple_get_mixed_types(self) -> None:
        t = ("hello", 42, None)
        assert allotest.tuple_get(t, 0) == "hello"
        assert allotest.tuple_get(t, 1) == 42
        assert allotest.tuple_get(t, 2) is None

    def test_tuple_get_borrowed_item_refcount(self) -> None:
        sentinel = object()
        t = (sentinel,)
        before = sys.getrefcount(sentinel)
        result = allotest.tuple_get(t, 0)
        assert result is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del result
        assert sys.getrefcount(sentinel) == before

    def test_tuple_create(self) -> None:
        result = allotest.tuple_create(1, 2)
        assert result == (1, 2)
        assert isinstance(result, tuple)

    def test_tuple_create_values(self) -> None:
        assert allotest.tuple_create(0, 0) == (0, 0)
        assert allotest.tuple_create(-1, 100) == (-1, 100)

    def test_tuple_create_manual(self) -> None:
        result = allotest.tuple_create_manual(5, -1)
        assert result == (5, -1)
        assert isinstance(result, tuple)


class TestOwnershipSafety:
    """Test borrowed incref helpers and consuming intoObject transfers."""

    def test_borrowed_item_incref_preserves_item_and_refcount(self) -> None:
        sentinel = object()
        lst = [sentinel]
        before = sys.getrefcount(sentinel)
        result = allotest.borrowed_item_incref(lst, 0)
        assert result is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del result
        assert sys.getrefcount(sentinel) == before
        assert lst == [sentinel]

    def test_none_incref_returns_none(self) -> None:
        assert allotest.none_incref() is None

    def test_tuple_into_object_owned_transfers_without_leak(self) -> None:
        class Target:
            pass

        target = Target()
        ref = weakref.ref(target)
        result = allotest.tuple_into_owned(target)
        assert result == (target,)
        assert result[0] is target
        del target
        assert ref() is not None
        del result
        gc.collect()
        assert ref() is None

    def test_tuple_into_object_from_borrowed_increfs(self) -> None:
        value = (1, 2, 3)
        before = sys.getrefcount(value)
        result = allotest.tuple_into_borrowed(value)
        assert result is value
        assert sys.getrefcount(value) == before + 1
        del result
        assert sys.getrefcount(value) == before

    def test_object_into_object_from_borrowed_increfs(self) -> None:
        value = object()
        before = sys.getrefcount(value)
        result = allotest.object_into_borrowed(value)
        assert result is value
        assert sys.getrefcount(value) == before + 1
        del result
        assert sys.getrefcount(value) == before

    def test_bytes_into_object_owned(self) -> None:
        assert allotest.bytes_into_owned("hello") == b"hello"
        assert allotest.bytes_into_owned("") == b""

    def test_bytes_into_object_from_borrowed_increfs(self) -> None:
        value = b"payload"
        before = sys.getrefcount(value)
        result = allotest.bytes_into_borrowed(value)
        assert result is value
        assert sys.getrefcount(value) == before + 1
        del result
        assert sys.getrefcount(value) == before

    def test_list_and_dict_into_object(self) -> None:
        assert allotest.list_into_owned() == [1, 2, 3]
        assert allotest.dict_into_owned() == {"a": 1}


class TestSequenceIteratorMapping:
    """Test py.Sequence, py.Iterator, and Object.mappingItems."""

    def test_sequence_sum_list(self) -> None:
        assert allotest.sequence_sum([1, 2, 3]) == 6

    def test_sequence_sum_tuple(self) -> None:
        assert allotest.sequence_sum((4, 5)) == 9

    def test_sequence_sum_generator(self) -> None:
        assert allotest.sequence_sum(x for x in (7, 8, 9)) == 24

    def test_sequence_sum_range(self) -> None:
        assert allotest.sequence_sum(range(5)) == 10

    def test_sequence_sum_empty(self) -> None:
        assert allotest.sequence_sum([]) == 0

    def test_sequence_sum_non_iterable(self) -> None:
        with pytest.raises(TypeError, match="expected a sequence"):
            allotest.sequence_sum(42)

    def test_fast_sequence_len(self) -> None:
        assert allotest.fast_sequence_len([1, 2, 3]) == 3
        assert allotest.fast_sequence_len((1, 2)) == 2
        assert allotest.fast_sequence_len(x for x in range(4)) == 4

    def test_sequence_get(self) -> None:
        item = object()
        assert allotest.sequence_get([item], 0) is item
        assert allotest.sequence_get((10, 20, 30), 1) == 20
        assert allotest.sequence_get((x for x in (5, 6)), 1) == 6

    def test_sequence_get_owned_refcount(self) -> None:
        sentinel = object()
        before = sys.getrefcount(sentinel)
        result = allotest.sequence_get([sentinel], 0)
        assert result is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del result
        assert sys.getrefcount(sentinel) == before

    def test_sequence_get_out_of_range(self) -> None:
        with pytest.raises(IndexError):
            allotest.sequence_get([1, 2], 5)

    def test_iterator_collect_list(self) -> None:
        assert allotest.iterator_collect([1, 2, 3]) == [1, 2, 3]

    def test_iterator_collect_tuple(self) -> None:
        assert allotest.iterator_collect((4, 5)) == [4, 5]

    def test_iterator_collect_generator(self) -> None:
        assert allotest.iterator_collect(x * 2 for x in range(3)) == [0, 2, 4]

    def test_iterator_collect_exhaustion(self) -> None:
        assert allotest.iterator_collect(iter([])) == []
        assert allotest.iterator_collect(iter([1])) == [1]

    def test_object_iter_collect(self) -> None:
        assert allotest.object_iter_collect("ab") == ["a", "b"]

    def test_iterator_collect_non_iterable(self) -> None:
        with pytest.raises(TypeError):
            allotest.iterator_collect(42)

    def test_iterator_propagates_generator_exception(self) -> None:
        def gen():
            yield 1
            raise ValueError("boom")

        with pytest.raises(ValueError, match="boom"):
            allotest.iterator_collect(gen())

    def test_iterator_propagates_next_exception(self) -> None:
        class BadIterator:
            def __iter__(self):
                return self

            def __next__(self):
                raise RuntimeError("bad next")

        with pytest.raises(RuntimeError, match="bad next"):
            allotest.iterator_collect(BadIterator())

    def test_mapping_items_dict(self) -> None:
        assert allotest.mapping_items({"a": 1, "b": 2}) == [("a", 1), ("b", 2)]

    def test_mapping_items_empty(self) -> None:
        assert allotest.mapping_items({}) == []

    def test_mapping_items_custom_mapping(self) -> None:
        class CustomMapping:
            def items(self):
                return [("x", 10), ("y", 20)]

        assert allotest.mapping_items(CustomMapping()) == [("x", 10), ("y", 20)]

    def test_mapping_items_non_mapping(self) -> None:
        with pytest.raises(AttributeError):
            allotest.mapping_items(42)
