"""Tests for Set, FrozenSet, and ByteArray wrappers."""

import sys

import pytest

import allotest


class MySet(set[int]):
    pass


class MyFrozenSet(frozenset[int]):
    pass


class MyByteArray(bytearray):
    pass


class TestTypeChecks:
    """Test Object.isSet, isFrozenSet, and isByteArray."""

    def test_is_set(self) -> None:
        assert allotest.is_set(set()) is True
        assert allotest.is_set({1, 2}) is True
        assert allotest.is_set(MySet()) is True
        assert allotest.is_set(frozenset()) is False
        assert allotest.is_set([]) is False
        assert allotest.is_set("set") is False

    def test_is_frozenset(self) -> None:
        assert allotest.is_frozenset(frozenset()) is True
        assert allotest.is_frozenset(frozenset({1, 2})) is True
        assert allotest.is_frozenset(MyFrozenSet()) is True
        assert allotest.is_frozenset(set()) is False
        assert allotest.is_frozenset(()) is False
        assert allotest.is_frozenset("frozenset") is False

    def test_is_bytearray(self) -> None:
        assert allotest.is_bytearray(bytearray()) is True
        assert allotest.is_bytearray(bytearray(b"abc")) is True
        assert allotest.is_bytearray(MyByteArray(b"abc")) is True
        assert allotest.is_bytearray(b"abc") is False
        assert allotest.is_bytearray(memoryview(b"abc")) is False
        assert allotest.is_bytearray("bytearray") is False


class TestSet:
    """Test py.Set wrapper operations."""

    def test_len(self) -> None:
        assert allotest.set_len(set()) == 0
        assert allotest.set_len({1, 2, 3}) == 3
        assert allotest.set_len({1}) == 1

    def test_contains(self) -> None:
        values = {1, "two", (3, 4)}
        assert allotest.set_contains(values, 1) is True
        assert allotest.set_contains(values, "two") is True
        assert allotest.set_contains(values, (3, 4)) is True
        assert allotest.set_contains(values, 99) is False
        assert allotest.set_contains(set(), 1) is False

    def test_create(self) -> None:
        result = allotest.set_create(1, 2, 3)
        assert result == {1, 2, 3}
        assert isinstance(result, set)
        assert allotest.set_create(5, 5, 6) == {5, 6}

    def test_add_discard_clear(self) -> None:
        values = {1}
        result = allotest.set_add(values, 2)
        assert result is values
        assert values == {1, 2}

        result = allotest.set_discard(values, 1)
        assert result is values
        assert values == {2}

        result = allotest.set_discard(values, 99)
        assert result is values
        assert values == {2}

        result = allotest.set_clear(values)
        assert result is values
        assert values == set()

    def test_owned_add_reuse(self) -> None:
        assert allotest.set_owned_add() == {1000010}

    def test_iter_collect(self) -> None:
        assert sorted(allotest.set_iter_collect({3, 1, 2})) == [1, 2, 3]
        assert allotest.set_iter_collect(set()) == []

    def test_to_slice_sum(self) -> None:
        assert allotest.set_to_slice_sum({1, 2, 3}) == 6
        assert allotest.set_to_slice_sum(set()) == 0

    def test_to_object_ref_increfs(self) -> None:
        values = {1, 2, 3}
        before = sys.getrefcount(values)
        result = allotest.set_to_object_ref(values)
        assert result is values
        assert sys.getrefcount(values) == before + 1
        del result
        assert sys.getrefcount(values) == before

    def test_into_borrowed_increfs(self) -> None:
        values = {1, 2, 3}
        before = sys.getrefcount(values)
        result = allotest.set_into_borrowed(values)
        assert result is values
        assert sys.getrefcount(values) == before + 1
        del result
        assert sys.getrefcount(values) == before

    def test_wrong_type(self) -> None:
        with pytest.raises(TypeError, match="expected set"):
            allotest.set_len(frozenset())  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError, match="expected set"):
            allotest.set_len([1, 2])  # ty: ignore[invalid-argument-type]

    def test_unhashable_key_errors(self) -> None:
        values = {1}
        with pytest.raises(TypeError):
            allotest.set_contains(values, [])
        with pytest.raises(TypeError):
            allotest.set_add(values, [])
        with pytest.raises(TypeError):
            allotest.set_discard(values, [])
        assert values == {1}


class TestFrozenSet:
    """Test py.FrozenSet wrapper operations."""

    def test_len(self) -> None:
        assert allotest.frozenset_len(frozenset()) == 0
        assert allotest.frozenset_len(frozenset({1, 2, 3})) == 3

    def test_contains(self) -> None:
        values = frozenset({1, "two"})
        assert allotest.frozenset_contains(values, 1) is True
        assert allotest.frozenset_contains(values, "two") is True
        assert allotest.frozenset_contains(values, 3) is False

    def test_create(self) -> None:
        result = allotest.frozenset_create(1, 2, 3)
        assert result == frozenset({1, 2, 3})
        assert isinstance(result, frozenset)
        assert allotest.frozenset_create(4, 4, 5) == frozenset({4, 5})

    def test_mixed_literal(self) -> None:
        assert allotest.frozenset_mixed() == frozenset({4, "five", True})

    def test_iter_collect(self) -> None:
        assert sorted(allotest.frozenset_iter_collect(frozenset({3, 1, 2}))) == [1, 2, 3]
        assert allotest.frozenset_iter_collect(frozenset()) == []

    def test_to_slice_sum(self) -> None:
        assert allotest.frozenset_to_slice_sum(frozenset({1, 2, 3})) == 6
        assert allotest.frozenset_to_slice_sum(frozenset()) == 0

    def test_into_owned(self) -> None:
        result = allotest.frozenset_into_owned()
        assert result == frozenset({1, 2, 3})
        assert isinstance(result, frozenset)

    def test_to_object_ref_increfs(self) -> None:
        values = frozenset({1, 2, 3})
        before = sys.getrefcount(values)
        result = allotest.frozenset_to_object_ref(values)
        assert result is values
        assert sys.getrefcount(values) == before + 1
        del result
        assert sys.getrefcount(values) == before

    def test_wrong_type(self) -> None:
        with pytest.raises(TypeError, match="expected frozenset"):
            allotest.frozenset_len({1, 2})  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError, match="expected frozenset"):
            allotest.frozenset_len((1, 2))  # ty: ignore[invalid-argument-type]

    def test_unhashable_key_errors(self) -> None:
        values = frozenset({1})
        with pytest.raises(TypeError):
            allotest.frozenset_contains(values, [])


class TestByteArray:
    """Test py.ByteArray wrapper operations."""

    def test_create(self) -> None:
        result = allotest.bytearray_create("hello")
        assert result == bytearray(b"hello")
        assert isinstance(result, bytearray)
        assert allotest.bytearray_create("") == bytearray()
        assert allotest.bytearray_create("h\u00e9") == bytearray("h\u00e9".encode())

    def test_len_and_sum(self) -> None:
        assert allotest.bytearray_len(bytearray()) == 0
        assert allotest.bytearray_len(bytearray(b"abc")) == 3
        assert allotest.bytearray_sum(bytearray(b"\x01\x02\x03")) == 6
        assert allotest.bytearray_sum(bytearray()) == 0

    def test_mutate(self) -> None:
        data = bytearray(b"abc")
        result = allotest.bytearray_mutate(data, 1, 90)
        assert result is data
        assert data == bytearray(b"aZc")

    def test_mutate_errors(self) -> None:
        data = bytearray(b"abc")
        with pytest.raises(IndexError, match="negative index"):
            allotest.bytearray_mutate(data, -1, 65)
        with pytest.raises(IndexError, match="index out of range"):
            allotest.bytearray_mutate(data, 3, 65)
        with pytest.raises(OverflowError):
            allotest.bytearray_mutate(data, 0, 256)
        assert data == bytearray(b"abc")

    def test_resize_append_clear(self) -> None:
        data = bytearray(b"ab")
        result = allotest.bytearray_resize(data, 4)
        assert result is data
        assert len(data) == 4
        assert data[:2] == b"ab"
        result = allotest.bytearray_append(data, "cd")
        assert result is data
        assert len(data) == 6
        assert data[:2] == b"ab"
        assert data[4:] == b"cd"
        result = allotest.bytearray_clear(data)
        assert result is data
        assert data == bytearray()

    def test_resize_negative(self) -> None:
        data = bytearray(b"ab")
        with pytest.raises(ValueError, match="size must be non-negative"):
            allotest.bytearray_resize(data, -1)
        assert data == bytearray(b"ab")

    def test_append_to_empty(self) -> None:
        data = bytearray()
        allotest.bytearray_append(data, "abc")
        assert data == bytearray(b"abc")

    def test_self_append(self) -> None:
        assert allotest.bytearray_self_append() == bytearray(b"abcabc")

    def test_from_object(self) -> None:
        from_bytes = allotest.bytearray_from_object(b"xy")
        assert from_bytes == bytearray(b"xy")
        assert isinstance(from_bytes, bytearray)

        source = bytearray(b"zz")
        from_bytearray = allotest.bytearray_from_object(source)
        assert from_bytearray is source
        assert isinstance(from_bytearray, bytearray)

        from_view = allotest.bytearray_from_object(memoryview(b"ab"))
        assert from_view == bytearray(b"ab")
        assert isinstance(from_view, bytearray)

    def test_from_object_rejects_str(self) -> None:
        with pytest.raises(TypeError):
            allotest.bytearray_from_object("hello")

    def test_iter_collect(self) -> None:
        assert allotest.bytearray_iter_collect(bytearray(b"ab")) == [97, 98]
        assert allotest.bytearray_iter_collect(bytearray()) == []

    def test_into_owned(self) -> None:
        result = allotest.bytearray_into_owned("abc")
        assert result == bytearray(b"abc")
        assert isinstance(result, bytearray)

    def test_to_object_ref_increfs(self) -> None:
        data = bytearray(b"abc")
        before = sys.getrefcount(data)
        result = allotest.bytearray_to_object_ref(data)
        assert result is data
        assert sys.getrefcount(data) == before + 1
        del result
        assert sys.getrefcount(data) == before
