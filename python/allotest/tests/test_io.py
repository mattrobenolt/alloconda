"""Tests for IO adapters."""

import io
import sys
import threading
from pathlib import Path
from typing import BinaryIO, cast

import pytest

import allotest


def _as_binary_io(obj: object) -> BinaryIO:
    return cast(BinaryIO, obj)


class RecordingReader:
    """Binary reader that records requested buffer sizes and byte position."""

    def __init__(self, data: bytes, max_chunk: int | None = None) -> None:
        self.data = data
        self.position = 0
        self.requests: list[int] = []
        self._max_chunk = max_chunk

    def readinto(self, buffer: memoryview) -> int:
        self.requests.append(len(buffer))
        remaining = len(self.data) - self.position
        if remaining <= 0:
            return 0
        n = min(len(buffer), remaining)
        if self._max_chunk is not None:
            n = min(n, self._max_chunk)
        buffer[:n] = self.data[self.position : self.position + n]
        self.position += n
        return n


class RecordingWriter:
    """Binary writer that records requested buffer sizes and supports partial writes."""

    def __init__(self, max_chunk: int | None = None) -> None:
        self.data = bytearray()
        self.requests: list[int] = []
        self._max_chunk = max_chunk

    def write(self, buffer: memoryview) -> int:
        self.requests.append(len(buffer))
        n = len(buffer)
        if self._max_chunk is not None:
            n = min(n, self._max_chunk)
        if n == 0:
            return 0
        self.data.extend(bytes(buffer[:n]))
        return n


class FailingReader:
    """Reader whose readinto raises a configured exception."""

    def __init__(self, exception: Exception) -> None:
        self._exception = exception

    def readinto(self, _buffer: memoryview) -> int:
        raise self._exception


class FailingWriter:
    """Writer whose write raises a configured exception."""

    def __init__(self, exception: Exception) -> None:
        self._exception = exception

    def write(self, _buffer: memoryview) -> object:
        raise self._exception


class FixedResultReader:
    def __init__(self, result: object) -> None:
        self._result = result

    def readinto(self, _buffer: memoryview) -> object:
        return self._result


class FixedResultWriter:
    def __init__(self, result: object) -> None:
        self._result = result

    def write(self, _buffer: memoryview) -> object:
        return self._result


class TestIo:
    """Test binary IO adapters."""

    def test_io_read(self) -> None:
        stream = io.BytesIO(b"hello")
        assert allotest.io_read(stream, 4) == b"hell"
        assert allotest.io_read(stream, 4) == b"o"
        assert allotest.io_read(stream, 4) == b""

    def test_io_read_all(self) -> None:
        data = b"abc" * 1025
        stream = io.BytesIO(data)
        assert allotest.io_read(stream, -1) == data
        assert allotest.io_read(stream, -1) == b""

    def test_io_read_over_buffer(self) -> None:
        data = b"x" * 2048
        stream = io.BytesIO(data)
        assert allotest.io_read(stream, 1023) == data[:1023]
        assert allotest.io_read(stream, 1025) == data[1023:]
        assert allotest.io_read(stream, 1) == b""

    def test_write_all(self) -> None:
        stream = io.BytesIO()
        assert allotest.write_all(stream, b"hi") == 2
        assert stream.getvalue() == b"hi"

    def test_write_all_memoryview(self) -> None:
        stream = io.BytesIO()
        view = memoryview(b"data")
        assert allotest.write_all(stream, view) == 4
        assert stream.getvalue() == b"data"

    def test_io_read_type_error(self) -> None:
        with pytest.raises(AttributeError):
            allotest.io_read("not-io", 4)  # ty: ignore[invalid-argument-type]

    def test_io_write_type_error(self) -> None:
        with pytest.raises(AttributeError):
            allotest.write_all("not-io", b"hi")  # ty: ignore[invalid-argument-type]


class TestTypedReaders:
    """Test typed buffered and unbuffered reader parameters."""

    def test_buffered_read_auto_cleanup(self) -> None:
        stream = io.BytesIO(b"hello")
        assert allotest.io_buffered_read(_as_binary_io(stream), 4) == b"hell"
        # The 8 KiB buffer read ahead, so the Python stream is already at EOF.
        assert stream.tell() == 5
        assert allotest.io_buffered_read(_as_binary_io(stream), 4) == b""

    def test_unbuffered_read_exact_position(self) -> None:
        stream = io.BytesIO(b"hello")
        assert allotest.io_unbuffered_read(_as_binary_io(stream), 4) == b"hell"
        assert stream.tell() == 4
        assert allotest.io_unbuffered_read(_as_binary_io(stream), 4) == b"o"
        assert stream.tell() == 5
        assert allotest.io_unbuffered_read(_as_binary_io(stream), 4) == b""

    def test_buffered_read_all_larger_than_buffer(self) -> None:
        data = b"abc" * 5000
        stream = io.BytesIO(data)
        assert allotest.io_buffered_read(stream, -1) == data
        assert allotest.io_buffered_read(stream, -1) == b""

    def test_unbuffered_read_all_larger_than_buffer(self) -> None:
        data = b"xyz" * 5000
        stream = io.BytesIO(data)
        assert allotest.io_unbuffered_read(stream, -1) == data
        assert allotest.io_unbuffered_read(stream, -1) == b""

    def test_buffered_read_uses_internal_buffer(self) -> None:
        stream = RecordingReader(b"abcdef")
        assert allotest.io_buffered_read(_as_binary_io(stream), 3) == b"abc"
        assert stream.requests == [8192]
        assert stream.position == 6

    def test_unbuffered_read_requests_exact_size(self) -> None:
        stream = RecordingReader(b"abcdef")
        assert allotest.io_unbuffered_read(_as_binary_io(stream), 3) == b"abc"
        assert stream.requests == [3]
        assert stream.position == 3
        assert allotest.io_unbuffered_read(_as_binary_io(stream), 3) == b"def"
        assert stream.requests == [3, 3]
        assert stream.position == 6
        assert allotest.io_unbuffered_read(_as_binary_io(stream), 3) == b""

    def test_custom_buffer_read(self) -> None:
        stream = RecordingReader(b"abcdef")
        assert allotest.io_custom_buffer_read(_as_binary_io(stream), 2) == b"ab"
        assert stream.requests == [4]
        assert stream.position == 4

        stream = RecordingReader(b"abcdef")
        assert allotest.io_custom_buffer_read(_as_binary_io(stream), -1) == b"abcdef"
        assert stream.requests

    def test_optional_buffered_reader(self) -> None:
        assert allotest.io_optional_buffered_read(4, None) == b"none"
        assert allotest.io_optional_buffered_read(4) == b"none"

        stream = io.BytesIO(b"hello")
        before = sys.getrefcount(stream)
        assert allotest.io_optional_buffered_read(4, stream) == b"hell"
        assert sys.getrefcount(stream) == before

        stream = io.BytesIO(b"world")
        assert allotest.io_optional_buffered_read(reader=stream, max_len=5) == b"world"

    def test_buffered_read_named_kwargs(self) -> None:
        stream = io.BytesIO(b"hello")
        assert allotest.io_buffered_read_named(reader=stream, max_len=4) == b"hell"

        stream = io.BytesIO(b"world")
        assert allotest.io_buffered_read_named(max_len=5, reader=stream) == b"world"

        stream = io.BytesIO(b"abc")
        assert allotest.io_buffered_read_named(stream, 3) == b"abc"

    def test_buffered_read_options_auto_cleanup(self) -> None:
        stream = io.BytesIO(b"hello")
        before = sys.getrefcount(stream)
        assert allotest.io_buffered_read_options(
            stream, 4, prefix="pre", suffix="post"
        ) == (b"hell", "pre", "post")
        assert sys.getrefcount(stream) == before

    def test_buffered_read_varargs_auto_cleanup(self) -> None:
        stream = io.BytesIO(b"hello")
        before = sys.getrefcount(stream)
        assert allotest.io_buffered_read_varargs(stream, 4, "ignored", 42) == (b"hell",)
        assert sys.getrefcount(stream) == before

    def test_frompy_reader_manual_cleanup(self) -> None:
        stream = io.BytesIO(b"hello")
        before = sys.getrefcount(stream)
        assert allotest.io_frompy_reader(stream, -1) == b"hello"
        assert sys.getrefcount(stream) == before

    def test_interface_read(self) -> None:
        stream = io.BytesIO(b"hello")
        assert allotest.io_interface_read(_as_binary_io(stream), 4) == b"hell"

    def test_interface_read_error_propagates_oserror(self) -> None:
        stream = FailingReader(OSError("read failed"))
        with pytest.raises(OSError, match="read failed"):
            allotest.io_interface_read(_as_binary_io(stream), 4)

    def test_buffered_read_explicit_deinit(self) -> None:
        stream = io.BytesIO(b"hello")
        before = sys.getrefcount(stream)
        for _ in range(10):
            stream.seek(0)
            assert allotest.io_buffered_read_deinit(stream, 4) == b"hell"
        assert sys.getrefcount(stream) == before

    def test_buffered_read_handler_error(self) -> None:
        stream = io.BytesIO(b"hello")
        before = sys.getrefcount(stream)
        with pytest.raises(ValueError, match="read boom"):
            allotest.io_buffered_read_error(stream)
        assert stream.tell() == 5
        assert sys.getrefcount(stream) == before

    def test_read_propagates_python_oserror(self) -> None:
        stream = FailingReader(OSError("read failure"))
        with pytest.raises(OSError, match="read failure"):
            allotest.io_buffered_read(_as_binary_io(stream), 4)

    def test_unbuffered_read_propagates_python_oserror(self) -> None:
        stream = FailingReader(OSError("read failure"))
        with pytest.raises(OSError, match="read failure"):
            allotest.io_unbuffered_read(_as_binary_io(stream), 4)

    @pytest.mark.parametrize("result", [-1, 100_000])
    def test_read_invalid_count(self, result: int) -> None:
        stream = FixedResultReader(result)
        with pytest.raises(RuntimeError, match="read failed"):
            allotest.io_buffered_read(_as_binary_io(stream), 4)

    def test_read_non_integer_count(self) -> None:
        stream = FixedResultReader(None)
        with pytest.raises(TypeError):
            allotest.io_buffered_read(_as_binary_io(stream), 4)

    def test_read_missing_method(self) -> None:
        with pytest.raises(AttributeError):
            allotest.io_buffered_read("not-io", 4)  # ty: ignore[invalid-argument-type]

        with pytest.raises(AttributeError):
            allotest.io_unbuffered_read("not-io", 4)  # ty: ignore[invalid-argument-type]

    def test_gil_roundtrip_with_adapter(self) -> None:
        stream = io.BytesIO(b"hello")
        before = sys.getrefcount(stream)
        assert allotest.io_buffered_read_gil_roundtrip(stream, -1) == b"hello"
        assert sys.getrefcount(stream) == before
        assert allotest.add(2, 3) == 5


class TestTypedWriters:
    """Test typed buffered and unbuffered writer parameters."""

    def test_buffered_write_auto_flush(self) -> None:
        stream = io.BytesIO()
        assert allotest.io_buffered_write(_as_binary_io(stream), b"hi") == 2
        assert stream.getvalue() == b"hi"

    def test_buffered_write_options_auto_flush(self) -> None:
        stream = io.BytesIO()
        before = sys.getrefcount(stream)
        assert allotest.io_buffered_write_options(stream, b"hi", suffix="!") == 3
        assert stream.getvalue() == b"hi!"
        assert sys.getrefcount(stream) == before

    def test_buffered_write_explicit_flush(self) -> None:
        stream = io.BytesIO()
        assert allotest.io_buffered_write_flush(stream, b"data") == 4
        assert stream.getvalue() == b"data"

    def test_buffered_write_explicit_deinit(self) -> None:
        stream = io.BytesIO()
        before = sys.getrefcount(stream)
        for _ in range(10):
            stream.seek(0)
            stream.truncate()
            assert allotest.io_buffered_write_deinit(stream, b"data") == 4
            assert stream.getvalue() == b"data"
        assert sys.getrefcount(stream) == before

    def test_buffered_write_larger_than_buffer(self) -> None:
        data = b"abc" * 5000
        stream = io.BytesIO()
        assert allotest.io_buffered_write(_as_binary_io(stream), data) == len(data)
        assert stream.getvalue() == data

    def test_unbuffered_write(self) -> None:
        stream = io.BytesIO()
        assert allotest.io_unbuffered_write(_as_binary_io(stream), b"hi") == 2
        assert stream.getvalue() == b"hi"

    def test_buffered_writer_buffers_small_writes(self) -> None:
        stream = RecordingWriter()
        assert allotest.io_buffered_write(_as_binary_io(stream), b"hi") == 2
        assert stream.data == b"hi"
        assert stream.requests == [2]

    def test_unbuffered_writer_writes_directly(self) -> None:
        stream = RecordingWriter()
        assert allotest.io_unbuffered_write(_as_binary_io(stream), b"hi") == 2
        assert stream.data == b"hi"
        assert stream.requests == [2]

    @pytest.mark.parametrize("buffered", [True, False])
    def test_writer_handles_partial_writes(self, buffered: bool) -> None:
        stream = RecordingWriter(max_chunk=3)
        data = b"abcdefghij"
        if buffered:
            assert allotest.io_buffered_write(_as_binary_io(stream), data) == len(data)
        else:
            assert allotest.io_unbuffered_write(_as_binary_io(stream), data) == len(data)
        assert bytes(stream.data) == data
        assert stream.requests

    def test_interface_write(self) -> None:
        stream = io.BytesIO()
        assert allotest.io_interface_write(stream, b"data") == 4
        assert stream.getvalue() == b"data"

    def test_buffered_write_handler_error_discards_buffer(self) -> None:
        stream = io.BytesIO()
        before = sys.getrefcount(stream)
        with pytest.raises(ValueError, match="write boom"):
            allotest.io_buffered_write_error(stream)
        assert stream.getvalue() == b""
        assert sys.getrefcount(stream) == before

    def test_buffered_write_flush_propagates_python_oserror(self) -> None:
        stream = FailingWriter(OSError("write failure"))
        with pytest.raises(OSError, match="write failure"):
            allotest.io_buffered_write(_as_binary_io(stream), b"hi")

    def test_unbuffered_write_propagates_python_oserror(self) -> None:
        stream = FailingWriter(OSError("write failure"))
        with pytest.raises(OSError, match="write failure"):
            allotest.io_unbuffered_write(_as_binary_io(stream), b"hi")

    def test_writer_zero_progress(self) -> None:
        stream = FixedResultWriter(0)
        with pytest.raises(RuntimeError, match="write failed"):
            allotest.io_unbuffered_write(_as_binary_io(stream), b"hi")

        stream = FixedResultWriter(0)
        with pytest.raises(RuntimeError, match="flush failed"):
            allotest.io_buffered_write(_as_binary_io(stream), b"hi")

    @pytest.mark.parametrize("result", [-1, 100_000])
    def test_writer_invalid_count(self, result: int) -> None:
        stream = FixedResultWriter(result)
        with pytest.raises(RuntimeError, match="write failed"):
            allotest.io_unbuffered_write(_as_binary_io(stream), b"hi")

        stream = FixedResultWriter(result)
        with pytest.raises(RuntimeError, match="flush failed"):
            allotest.io_buffered_write(_as_binary_io(stream), b"hi")

    def test_writer_non_integer_count(self) -> None:
        stream = FixedResultWriter(None)
        with pytest.raises(TypeError):
            allotest.io_buffered_write(_as_binary_io(stream), b"hi")

    def test_write_missing_method(self) -> None:
        with pytest.raises(AttributeError):
            allotest.io_buffered_write("not-io", b"hi")  # ty: ignore[invalid-argument-type]

        with pytest.raises(AttributeError):
            allotest.io_unbuffered_write("not-io", b"hi")  # ty: ignore[invalid-argument-type]


class TestTypedIoIntegration:
    """Integration tests for typed IO adapters."""

    def test_copy_buffered(self) -> None:
        data = b"payload-" * 2000
        source = io.BytesIO(data)
        destination = io.BytesIO()
        source_before = sys.getrefcount(source)
        destination_before = sys.getrefcount(destination)
        assert allotest.io_copy_buffered(source, destination) == len(data)
        assert destination.getvalue() == data
        assert sys.getrefcount(source) == source_before
        assert sys.getrefcount(destination) == destination_before

    def test_read_real_file(self, tmp_path: Path) -> None:
        path = tmp_path / "input.bin"
        data = b"file-contents-" * 1000
        path.write_bytes(data)

        with path.open("rb") as stream:
            assert allotest.io_buffered_read(stream, -1) == data
        with path.open("rb") as stream:
            assert allotest.io_unbuffered_read(stream, 5) == data[:5]

    def test_write_real_file(self, tmp_path: Path) -> None:
        path = tmp_path / "output.bin"
        data = b"written-" * 1000

        with path.open("wb") as stream:
            assert allotest.io_buffered_write(_as_binary_io(stream), data) == len(data)
        assert path.read_bytes() == data

        with path.open("wb") as stream:
            assert allotest.io_unbuffered_write(_as_binary_io(stream), data) == len(data)
        assert path.read_bytes() == data

    def test_copy_real_files(self, tmp_path: Path) -> None:
        data = b"copy-" * 4000
        source_path = tmp_path / "source.bin"
        destination_path = tmp_path / "destination.bin"
        source_path.write_bytes(data)

        with source_path.open("rb") as source, destination_path.open("wb") as destination:
            assert allotest.io_copy_buffered(source, destination) == len(data)
        assert destination_path.read_bytes() == data

    def test_refcounts_survive_success_and_errors(self) -> None:
        reader = io.BytesIO(b"hello")
        reader_before = sys.getrefcount(reader)
        for _ in range(20):
            reader.seek(0)
            assert allotest.io_buffered_read(reader, 4) == b"hell"
        assert sys.getrefcount(reader) == reader_before

        with pytest.raises(TypeError):
            allotest.io_buffered_read(reader, "bad")  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError):
            allotest.io_buffered_read_named(reader=reader, max_len="bad")  # ty: ignore[invalid-argument-type]
        with pytest.raises(ValueError, match="read boom"):
            allotest.io_buffered_read_error(reader)
        assert sys.getrefcount(reader) == reader_before

        writer = io.BytesIO()
        writer_before = sys.getrefcount(writer)
        for _ in range(20):
            writer.seek(0)
            writer.truncate()
            assert allotest.io_buffered_write(writer, b"data") == 4
        with pytest.raises(ValueError, match="write boom"):
            allotest.io_buffered_write_error(writer)
        with pytest.raises(TypeError):
            allotest.io_buffered_write(writer, "bad")  # ty: ignore[invalid-argument-type]
        assert sys.getrefcount(writer) == writer_before

        unbuffered = io.BytesIO()
        unbuffered_before = sys.getrefcount(unbuffered)
        for _ in range(20):
            unbuffered.seek(0)
            unbuffered.truncate()
            assert allotest.io_unbuffered_write(unbuffered, b"data") == 4
        assert sys.getrefcount(unbuffered) == unbuffered_before

    def test_concurrent_typed_io(self) -> None:
        errors: list[BaseException] = []

        def worker(index: int) -> None:
            try:
                for iteration in range(30):
                    payload = f"thread-{index}-{iteration}".encode()
                    assert allotest.io_buffered_read(io.BytesIO(payload), -1) == payload

                    out = io.BytesIO()
                    assert allotest.io_buffered_write(out, payload) == len(payload)
                    assert out.getvalue() == payload

                    unbuffered = io.BytesIO()
                    assert allotest.io_unbuffered_write(unbuffered, payload) == len(payload)
                    assert unbuffered.getvalue() == payload
            except BaseException as exc:  # noqa: BLE001
                errors.append(exc)

        threads = [threading.Thread(target=worker, args=(i,)) for i in range(8)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        assert errors == []

    def test_copy_failure_releases_both_adapters(self) -> None:
        source = FailingReader(OSError("copy read failed"))
        destination = io.BytesIO()
        before = sys.getrefcount(destination)
        with pytest.raises(OSError, match="copy read failed"):
            allotest.io_copy_buffered(_as_binary_io(source), destination)
        assert destination.getvalue() == b""
        assert sys.getrefcount(destination) == before

    def test_explicit_deinit_repeated_calls(self) -> None:
        stream = io.BytesIO(b"hello")
        before = sys.getrefcount(stream)
        for _ in range(100):
            stream.seek(0)
            assert allotest.io_buffered_read_deinit(stream, 4) == b"hell"
        assert sys.getrefcount(stream) == before

        output = io.BytesIO()
        before = sys.getrefcount(output)
        for _ in range(100):
            output.seek(0)
            output.truncate()
            assert allotest.io_buffered_write_deinit(output, b"data") == 4
            assert output.getvalue() == b"data"
        assert sys.getrefcount(output) == before
