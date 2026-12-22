"""Tests for buffer protocol slot exports (`bf_getbuffer`/`bf_releasebuffer`)."""

import gc
import sys
from typing import Any

import pytest

import allotest

PYBUF_SIMPLE = 0
PYBUF_WRITABLE = 0x0001
PYBUF_FORMAT = 0x0004
PYBUF_ND = 0x0008
PYBUF_STRIDES = 0x0010 | PYBUF_ND
PYBUF_RECORDS_RO = PYBUF_STRIDES | PYBUF_FORMAT
PYBUF_FULL_RO = 0x0100 | PYBUF_STRIDES | PYBUF_FORMAT

BUFFER_CLASSES = (allotest.BufferBytes, allotest.NoDictBuffer)


@pytest.mark.parametrize("cls", BUFFER_CLASSES)
class TestByteBuffer:
    """Byte buffer exports shared by dict-enabled and no-dict classes."""

    def test_memoryview_read_write_and_flags(self, cls: type[Any]) -> None:
        obj = cls(b"hello")
        mv = memoryview(obj)
        assert mv.readonly is False
        assert mv.format == "B"
        assert mv.ndim == 1
        assert mv.shape == (5,)
        assert mv.strides == (1,)
        assert mv.itemsize == 1
        assert bytes(mv) == b"hello"
        assert obj.get_exports() == 1
        assert obj.get_releases() == 0

        mv[1] = ord("E")
        assert obj.get_byte(1) == ord("E")
        assert bytes(mv) == b"hEllo"
        mv[0] = ord("H")
        assert obj.as_bytes() == b"HEllo"
        assert bytes(mv) == b"HEllo"

        mv.release()
        assert obj.get_exports() == 1
        assert obj.get_releases() == 1

    def test_bytes_and_bytearray_from_memoryview(self, cls: type[Any]) -> None:
        obj = cls(b"payload")
        mv = memoryview(obj)
        assert bytes(mv) == b"payload"
        assert bytearray(mv) == bytearray(b"payload")
        assert bytes(obj) == b"payload"
        mv.release()

    def test_multiple_exports_and_del_release(self, cls: type[Any]) -> None:
        obj = cls(b"data")
        mv1 = memoryview(obj)
        mv2 = memoryview(obj)
        assert obj.get_exports() == 2
        assert obj.get_releases() == 0
        mv1.release()
        assert obj.get_releases() == 1
        del mv2
        gc.collect()
        assert obj.get_releases() == 2

    def test_export_holds_object_reference(self, cls: type[Any]) -> None:
        allotest.reset_buffer_counts()
        obj = cls(b"xyz")
        mv = memoryview(obj)
        del obj
        gc.collect()
        assert allotest.get_buffer_deinit_count() == 0
        mv.release()
        gc.collect()
        assert allotest.get_buffer_deinit_count() == 1

    def test_readonly_enforcement(self, cls: type[Any]) -> None:
        obj = cls(b"fixed")
        obj.set_readonly(True)
        mv = memoryview(obj)
        assert mv.readonly is True
        assert bytes(mv) == b"fixed"
        with pytest.raises(TypeError):
            mv[0] = ord("F")
        exports_before = obj.get_exports()
        with pytest.raises(BufferError):
            allotest.buffer_with_flags(obj, PYBUF_WRITABLE)
        with pytest.raises(BufferError):
            allotest.buffer_describe(obj, PYBUF_WRITABLE | PYBUF_FORMAT)
        assert obj.get_exports() == exports_before
        readonly_view = mv.toreadonly()
        assert readonly_view.readonly is True
        readonly_view.release()
        mv.release()

    def test_flag_specific_descriptions(self, cls: type[Any]) -> None:
        obj = cls(b"hello")
        assert allotest.buffer_describe(obj, PYBUF_SIMPLE) == (
            5,
            1,
            False,
            1,
            None,
            None,
            None,
        )
        assert allotest.buffer_describe(obj, PYBUF_WRITABLE) == (
            5,
            1,
            False,
            1,
            None,
            None,
            None,
        )
        assert allotest.buffer_describe(obj, PYBUF_FORMAT) == (
            5,
            1,
            False,
            1,
            "B",
            None,
            None,
        )
        assert allotest.buffer_describe(obj, PYBUF_ND) == (
            5,
            1,
            False,
            1,
            None,
            (5,),
            None,
        )
        assert allotest.buffer_describe(obj, PYBUF_STRIDES) == (
            5,
            1,
            False,
            1,
            None,
            (5,),
            (1,),
        )
        assert allotest.buffer_describe(obj, PYBUF_RECORDS_RO) == (
            5,
            1,
            False,
            1,
            "B",
            (5,),
            (1,),
        )
        assert allotest.buffer_describe(obj, PYBUF_FULL_RO) == (
            5,
            1,
            False,
            1,
            "B",
            (5,),
            (1,),
        )
        assert allotest.buffer_with_flags(obj, PYBUF_SIMPLE) == 5
        assert allotest.buffer_with_flags(obj, PYBUF_RECORDS_RO) == 5

    def test_getbuffer_error(self, cls: type[Any]) -> None:
        obj = cls(b"abc")
        obj.set_fail_get(True)
        with pytest.raises(ValueError, match="buffer export disabled"):
            memoryview(obj)
        with pytest.raises(ValueError, match="buffer export disabled"):
            allotest.buffer_with_flags(obj, PYBUF_SIMPLE)
        assert obj.get_exports() == 0
        assert obj.get_releases() == 0

    def test_release_error_is_unraisable(self, cls: type[Any]) -> None:
        obj = cls(b"abc")
        obj.set_fail_release(True)
        mv = memoryview(obj)
        records: list[Any] = []
        original_hook = sys.unraisablehook
        sys.unraisablehook = records.append
        try:
            mv.release()
        finally:
            sys.unraisablehook = original_hook
        assert len(records) == 1
        assert isinstance(records[0].exc_value, ValueError)
        assert str(records[0].exc_value) == "buffer release failed"
        assert records[0].object is obj
        assert obj.get_releases() == 1

    def test_cycle_with_memoryview_is_collected(self, cls: type[Any]) -> None:
        allotest.reset_buffer_counts()
        obj = cls(b"cycle")
        mv = memoryview(obj)
        obj.set_ref([mv])
        del obj, mv
        gc.collect()
        assert allotest.get_buffer_deinit_count() >= 1

    def test_empty_buffer(self, cls: type[Any]) -> None:
        obj = cls(b"")
        mv = memoryview(obj)
        assert mv.shape == (0,)
        assert bytes(mv) == b""
        assert allotest.buffer_with_flags(obj, PYBUF_SIMPLE) == 0
        mv.release()

    def test_too_large_init_rejected(self, cls: type[Any]) -> None:
        with pytest.raises(ValueError, match="exceeds fixed capacity"):
            cls(b"x" * 17)
        with pytest.raises(ValueError, match="byte value out of range"):
            cls(b"abc").set_byte(0, 256)
        with pytest.raises(ValueError, match="byte value out of range"):
            cls(b"abc").set_byte(0, -1)
        with pytest.raises(IndexError):
            cls(b"abc").get_byte(10)


class TestBufferMatrix:
    """Multi-dimensional strided buffer with format and itemsize metadata."""

    def test_memoryview_metadata_and_writes(self) -> None:
        matrix = allotest.BufferMatrix()
        mv = memoryview(matrix)  # ty: ignore[invalid-argument-type]
        assert mv.ndim == 2
        assert mv.shape == (2, 3)
        assert mv.strides == (12, 4)
        assert mv.format == "i"
        assert mv.itemsize == 4
        assert mv.readonly is False
        assert matrix.get_exports() == 1
        assert matrix.get_releases() == 0
        assert matrix.sum() == 21
        assert mv[0, 0] == 1
        assert mv[1, 2] == 6
        mv[0, 1] = 100
        assert matrix.sum() == 119
        assert mv[0, 1] == 100
        releases_before = matrix.get_releases()
        assert bytes(mv) == bytes(matrix)  # ty: ignore[invalid-argument-type]
        assert len(bytes(mv)) == 24
        releases_after_bytes = matrix.get_releases()
        mv.release()
        assert matrix.get_releases() == releases_after_bytes + 1
        assert releases_after_bytes >= releases_before

    def test_flag_specific_descriptions(self) -> None:
        matrix = allotest.BufferMatrix()
        assert allotest.buffer_describe(matrix, PYBUF_SIMPLE) == (
            24,
            4,
            False,
            2,
            None,
            None,
            None,
        )
        assert allotest.buffer_describe(matrix, PYBUF_ND) == (
            24,
            4,
            False,
            2,
            None,
            (2, 3),
            None,
        )
        assert allotest.buffer_describe(matrix, PYBUF_STRIDES) == (
            24,
            4,
            False,
            2,
            None,
            (2, 3),
            (12, 4),
        )
        assert allotest.buffer_describe(matrix, PYBUF_RECORDS_RO) == (
            24,
            4,
            False,
            2,
            "i",
            (2, 3),
            (12, 4),
        )
        assert allotest.buffer_with_flags(matrix, PYBUF_RECORDS_RO) == 24

    def test_bytes_conversion(self) -> None:
        matrix = allotest.BufferMatrix()
        data = bytes(matrix)  # ty: ignore[invalid-argument-type]
        assert len(data) == 24
        assert bytes(memoryview(matrix)) == data  # ty: ignore[invalid-argument-type]

    def test_subclass_inherits_buffer_slots(self) -> None:
        class Derived(allotest.BufferMatrix):
            pass

        matrix = Derived()
        mv = memoryview(matrix)  # ty: ignore[invalid-argument-type]
        assert mv.shape == (2, 3)
        assert matrix.sum() == 21
        mv.release()
        assert matrix.get_releases() == 1


class TestBufferErrors:
    """Generic buffer error handling."""

    def test_non_buffer_raises_type_error(self) -> None:
        with pytest.raises(TypeError):
            allotest.buffer_with_flags("not a buffer", PYBUF_SIMPLE)

    def test_invalid_flags_raise_value_error(self) -> None:
        obj = allotest.BufferBytes(b"abc")
        with pytest.raises(ValueError, match="invalid buffer flags"):
            allotest.buffer_with_flags(obj, -1)
        with pytest.raises(ValueError, match="invalid buffer flags"):
            allotest.buffer_describe(obj, -1)

    def test_release_via_gc_releases_buffer(self) -> None:
        obj = allotest.BufferBytes(b"gc")
        mv = memoryview(obj)  # ty: ignore[invalid-argument-type]
        assert obj.get_exports() == 1
        del mv
        gc.collect()
        assert obj.get_releases() == 1


def test_buffer_deinit_count_increments_without_views() -> None:
    allotest.reset_buffer_counts()
    obj = allotest.BufferBytes(b"plain")
    assert obj.get_exports() == 0
    del obj
    gc.collect()
    assert allotest.get_buffer_deinit_count() == 1
