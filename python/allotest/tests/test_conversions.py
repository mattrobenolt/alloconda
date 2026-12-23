"""Tests for tuple, array, slice, and struct conversions."""

import sys

import pytest

import allotest


class TestTupleConversions:
    """Test Zig tuple structs <-> Python tuples."""

    def test_literal(self) -> None:
        assert allotest.tuple_literal() == ("hello", 42, True)

    def test_transform(self) -> None:
        result = allotest.tuple_transform((21, "x"))
        assert result == (42, "x")
        assert isinstance(result, tuple)

    def test_nested_sum(self) -> None:
        assert allotest.tuple_nested_sum(((1, "a"), (2, "b"))) == 3

    def test_objects_roundtrip(self) -> None:
        first = object()
        second = object()
        values = (first, second)
        before = sys.getrefcount(first)
        result = allotest.tuple_objects(values)
        assert result == (first, second)
        assert result[0] is first
        assert result[1] is second
        assert sys.getrefcount(first) == before + 1
        del result
        assert sys.getrefcount(first) == before

    def test_wrong_length(self) -> None:
        with pytest.raises(TypeError, match="expected tuple of length 2, got 1"):
            allotest.tuple_transform((21,))  # ty: ignore[invalid-argument-type]

    def test_wrong_container(self) -> None:
        with pytest.raises(TypeError, match="expected tuple"):
            allotest.tuple_transform([21, "x"])  # ty: ignore[invalid-argument-type]

    def test_wrong_element_type(self) -> None:
        with pytest.raises(TypeError):
            allotest.tuple_transform(("bad", "x"))  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError):
            allotest.tuple_transform((21, b"x"))  # ty: ignore[invalid-argument-type]


class TestArrayConversions:
    """Test fixed arrays <-> Python sequences."""

    def test_sum(self) -> None:
        assert allotest.array_sum([1, 2, 3, 4]) == 10
        assert allotest.array_sum((1, 2, 3, 4)) == 10
        assert allotest.array_sum(range(4)) == 6
        assert allotest.array_sum(x for x in (1, 2, 3, 4)) == 10

    def test_reverse(self) -> None:
        result = allotest.array_reverse([1, 2, 3, 4])
        assert result == [4, 3, 2, 1]
        assert isinstance(result, list)
        assert allotest.array_reverse((1, 2, 3, 4)) == [4, 3, 2, 1]

    def test_matrix_sum(self) -> None:
        assert allotest.array_matrix_sum([[1, 2], [3, 4]]) == 10
        assert allotest.array_matrix_sum(((1, 2), (3, 4))) == 10

    def test_make(self) -> None:
        result = allotest.array_make()
        assert result == [7, 8, 9]
        assert isinstance(result, list)

    def test_strings(self) -> None:
        assert allotest.array_strings(["a", "b"]) == ["b", "a"]
        assert allotest.array_strings(("a", "b")) == ["b", "a"]

    def test_objects_roundtrip(self) -> None:
        first = object()
        second = object()
        values = [first, second]
        before = sys.getrefcount(first)
        result = allotest.array_objects(values)
        assert result == (first, second)
        assert result[0] is first
        assert result[1] is second
        assert sys.getrefcount(first) == before + 1
        del result
        assert sys.getrefcount(first) == before

    def test_wrong_length(self) -> None:
        with pytest.raises(TypeError, match="expected sequence of length 4, got 3"):
            allotest.array_sum([1, 2, 3])
        with pytest.raises(TypeError, match="expected sequence of length 4, got 3"):
            allotest.array_reverse([1, 2, 3])

    def test_wrong_container(self) -> None:
        with pytest.raises(TypeError, match="expected a sequence"):
            allotest.array_sum(123)  # ty: ignore[invalid-argument-type]

    def test_wrong_element_type(self) -> None:
        with pytest.raises(TypeError):
            allotest.array_sum(["1", "2", "3", "4"])  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError):
            allotest.array_matrix_sum([[1, 2], [3]])


class TestSliceConversions:
    """Test slices <-> Python lists and fromPyAlloc copies."""

    def test_return_const(self) -> None:
        result = allotest.slice_return_const()
        assert result == [1, 2, 3, 4]
        assert isinstance(result, list)

    def test_return_mutable(self) -> None:
        result = allotest.slice_return_mutable()
        assert result == [1, 2, 3, 4]
        result.append(99)
        assert allotest.slice_return_mutable() == [1, 2, 3, 4]

    def test_from_py_sum(self) -> None:
        assert allotest.slice_from_py_sum([1, 2, 3]) == 6
        assert allotest.slice_from_py_sum((1, 2, 3)) == 6
        assert allotest.slice_from_py_sum(range(4)) == 6
        assert allotest.slice_from_py_sum(x for x in (1, 2, 3, 4)) == 10
        assert allotest.slice_from_py_sum([]) == 0

    def test_from_py_double(self) -> None:
        source = [1, 2, 3]
        result = allotest.slice_from_py_double(source)
        assert result == [2, 4, 6]
        assert isinstance(result, list)
        assert source == [1, 2, 3]
        assert allotest.slice_from_py_double(()) == []
        assert allotest.slice_from_py_double((4, 5)) == [8, 10]

    def test_from_py_errors(self) -> None:
        with pytest.raises(TypeError, match="expected a sequence"):
            allotest.slice_from_py_sum(42)  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError, match="expected a sequence"):
            allotest.slice_from_py_double(42)  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError):
            allotest.slice_from_py_sum(["a", "b"])  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError):
            allotest.slice_from_py_double([1, "bad"])  # ty: ignore[invalid-argument-type]

    def test_byte_slice_copy_upper(self) -> None:
        assert allotest.byte_slice_copy_upper(b"abc") == b"ABC"
        assert allotest.byte_slice_copy_upper("h\u00e9") == b"H\xc3\xa9"
        source = bytearray(b"abc")
        assert allotest.byte_slice_copy_upper(source) == b"ABC"
        assert source == bytearray(b"abc")
        assert allotest.byte_slice_copy_upper(memoryview(b"xy")) == b"XY"
        assert allotest.byte_slice_copy_upper(b"") == b""
        assert allotest.byte_slice_copy_upper("") == b""

    def test_byte_slice_copy_upper_type_error(self) -> None:
        with pytest.raises(TypeError, match="expected str, bytes, bytearray, or memoryview"):
            allotest.byte_slice_copy_upper(123)  # ty: ignore[invalid-argument-type]

    def test_sentinel_byte_copy_len(self) -> None:
        assert allotest.sentinel_byte_copy_len("abc") == 3
        assert allotest.sentinel_byte_copy_len(b"abc") == 3
        assert allotest.sentinel_byte_copy_len(bytearray(b"xy")) == 2
        assert allotest.sentinel_byte_copy_len(memoryview(b"a")) == 1
        assert allotest.sentinel_byte_copy_len(b"") == 0
        assert allotest.sentinel_byte_copy_len("") == 0

    def test_sentinel_byte_copy_len_type_error(self) -> None:
        with pytest.raises(TypeError, match="expected str, bytes, bytearray, or memoryview"):
            allotest.sentinel_byte_copy_len(123)  # ty: ignore[invalid-argument-type]


class TestStructConversions:
    """Test named structs <-> Python dicts."""

    def test_point_echo_defaults(self) -> None:
        source = {"x": 1, "y": 2}
        result = allotest.point_echo(source)
        assert result == {"x": 1, "y": 2, "label": "origin"}
        assert isinstance(result, dict)
        assert result is not source

    def test_point_echo_explicit_and_extra(self) -> None:
        result = allotest.point_echo({"x": 1, "y": 2, "label": "point", "extra": 99})
        assert result == {"x": 1, "y": 2, "label": "point"}

    def test_point_sum(self) -> None:
        assert allotest.point_sum({"x": 1, "y": 2}) == 9
        assert allotest.point_sum({"x": 1, "y": 2, "label": "ab"}) == 5

    def test_point_object(self) -> None:
        result = allotest.point_object()
        assert result == {"x": 7, "y": 8, "label": "origin"}

    def test_dict_to_point_sum(self) -> None:
        assert allotest.dict_to_point_sum({"x": 7, "y": 8}) == 15
        assert allotest.dict_to_point_sum({"x": 7, "y": 8, "label": "ignored"}) == 15

    def test_point_errors(self) -> None:
        with pytest.raises(TypeError, match="expected dict"):
            allotest.point_echo([1, 2])  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError, match="missing dict key 'y'"):
            allotest.point_echo({"x": 1})
        with pytest.raises(TypeError):
            allotest.point_echo({"x": "bad", "y": 2})
        with pytest.raises(TypeError):
            allotest.point_echo({"x": 1, "y": 2, "label": b"bytes"})
        with pytest.raises(TypeError, match="expected dict"):
            allotest.dict_to_point_sum([])  # ty: ignore[invalid-argument-type]

    def test_config_echo_defaults_and_nested(self) -> None:
        result = allotest.config_echo(
            {
                "name": "cfg",
                "count": 3,
                "values": [1, 2],
                "pair": (4, "tag"),
            }
        )
        assert result == {
            "name": "cfg",
            "count": 3,
            "values": [1, 2],
            "pair": (4, "tag"),
            "enabled": True,
            "note": None,
        }

    def test_config_echo_overrides(self) -> None:
        result = allotest.config_echo(
            {
                "name": "cfg",
                "count": 3,
                "values": (1, 2),
                "pair": (4, "tag"),
                "enabled": False,
                "note": "hello",
            }
        )
        assert result == {
            "name": "cfg",
            "count": 3,
            "values": [1, 2],
            "pair": (4, "tag"),
            "enabled": False,
            "note": "hello",
        }

    def test_config_errors(self) -> None:
        base = {
            "name": "cfg",
            "count": 3,
            "values": [1, 2],
            "pair": (4, "tag"),
        }
        with pytest.raises(TypeError, match="missing dict key 'name'"):
            allotest.config_echo({k: v for k, v in base.items() if k != "name"})
        with pytest.raises(TypeError, match="expected sequence of length 2, got 1"):
            allotest.config_echo({**base, "values": [1]})
        with pytest.raises(TypeError, match="expected tuple"):
            allotest.config_echo({**base, "pair": [4, "tag"]})
        with pytest.raises(TypeError, match="expected tuple of length 2, got 1"):
            allotest.config_echo({**base, "pair": (4,)})
        with pytest.raises(TypeError, match="missing dict key 'pair'"):
            allotest.config_echo({k: v for k, v in base.items() if k != "pair"})

    def test_slice_struct_return(self) -> None:
        result = allotest.slice_struct_return()
        assert result == {"items": [4, 5, 6], "label": "view"}
        assert isinstance(result, dict)


class TestBytesMappingConversions:
    """Test the opt-in MethodOptions.bytes mapping."""

    def test_default_str_rejects_bytes(self) -> None:
        assert allotest.identity_str("hello") == "hello"
        with pytest.raises(TypeError):
            allotest.identity_str(b"hello")  # ty: ignore[invalid-argument-type]

    def test_identity_binary(self) -> None:
        assert allotest.identity_binary(b"hello") == b"hello"
        assert allotest.identity_binary(b"") == b""
        assert allotest.identity_binary(b"\x00\xff") == b"\x00\xff"
        with pytest.raises(TypeError, match="expected bytes"):
            allotest.identity_binary("hello")  # ty: ignore[invalid-argument-type]

    def test_binary_optional_and_sentinel(self) -> None:
        assert allotest.binary_optional_echo(None) is None
        assert allotest.binary_optional_echo(b"abc") == b"abc"
        assert allotest.binary_optional_echo(b"") == b""
        with pytest.raises(TypeError, match="expected bytes"):
            allotest.binary_optional_echo("abc")  # ty: ignore[invalid-argument-type]

    def test_binary_tuple(self) -> None:
        result = allotest.binary_tuple_echo((b"a", b"b"))
        assert result == (b"a", b"b")
        assert isinstance(result, tuple)
        with pytest.raises(TypeError, match="expected bytes"):
            allotest.binary_tuple_echo(("a", "b"))  # ty: ignore[invalid-argument-type]

    def test_binary_array(self) -> None:
        assert allotest.binary_array_echo([b"a", b"b"]) == [b"b", b"a"]
        assert allotest.binary_array_echo((b"a", b"b")) == [b"b", b"a"]
        with pytest.raises(TypeError, match="expected bytes"):
            allotest.binary_array_echo(["a", "b"])  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError, match="expected sequence of length 2, got 1"):
            allotest.binary_array_echo([b"a"])

    def test_binary_struct(self) -> None:
        result = allotest.binary_struct_echo(
            {"name": b"cfg", "label": b"tag", "tags": [b"a", b"b"]}
        )
        assert result == {"name": b"cfg", "label": b"tag", "tags": [b"a", b"b"]}
        defaults = allotest.binary_struct_echo({"name": b"cfg"})
        assert defaults == {"name": b"cfg", "label": None, "tags": [b"a", b"b"]}
        with pytest.raises(TypeError, match="expected bytes"):
            allotest.binary_struct_echo({"name": "cfg"})
        with pytest.raises(TypeError, match="expected bytes"):
            allotest.binary_struct_echo({"name": b"cfg", "tags": ["a", "b"]})

    def test_binary_default(self) -> None:
        assert allotest.binary_default() == b"fallback"
        assert allotest.binary_default(b"x") == b"x"
        with pytest.raises(TypeError, match="expected bytes"):
            allotest.binary_default("x")  # ty: ignore[invalid-argument-type]

    def test_binary_options(self) -> None:
        assert allotest.binary_options_echo(data=b"abc") == {
            "data": b"abc",
            "label": None,
            "mode": b"raw",
        }
        assert allotest.binary_options_echo(
            data=b"abc", label=b"tag", mode=b"custom"
        ) == {
            "data": b"abc",
            "label": b"tag",
            "mode": b"custom",
        }
        with pytest.raises(TypeError, match="expected bytes"):
            allotest.binary_options_echo(data="abc")  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError):
            allotest.binary_options_echo(data=b"abc", label="tag")  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError):
            allotest.binary_options_echo(data=b"abc", mode="raw")  # ty: ignore[invalid-argument-type]

    def test_standalone_bytes_helpers(self) -> None:
        assert allotest.bytes_helper_from_py(b"abc") == b"abc"
        assert allotest.bytes_helper_to_py(b"abc") == b"abc"
        assert allotest.bytes_helper_alloc(b"abc") == b"abc"
        for func in (
            allotest.bytes_helper_from_py,
            allotest.bytes_helper_to_py,
            allotest.bytes_helper_alloc,
        ):
            with pytest.raises(TypeError, match="expected bytes"):
                func("abc")  # ty: ignore[invalid-argument-type]

    def test_standalone_alloc_bytes_struct(self) -> None:
        assert allotest.bytes_helper_alloc_struct({"data": b"x", "label": b"y"}) == {
            "data": b"x",
            "label": b"y",
            "mode": b"raw",
        }
        with pytest.raises(TypeError, match="expected bytes"):
            allotest.bytes_helper_alloc_struct({"data": "x"})

    def test_dunder_bytes_mapping(self) -> None:
        box = allotest.BinaryDunder()
        assert (b"abc" in box) is True
        assert (b"abcd" in box) is False
        with pytest.raises(TypeError, match="expected bytes"):
            _ = "abc" in box  # ty: ignore[unsupported-operator]

    def test_property_bytes_mapping(self) -> None:
        box = allotest.BinaryPropertyBox()
        assert box.value == b"value"
        box.value = b"new"
        assert box.value == b"value"
        with pytest.raises(TypeError, match="expected bytes"):
            box.value = "new"


class TestRecursiveAllocation:
    """Test recursive slice allocation in py.fromPyAlloc and freePyAlloc."""

    def test_slice_of_slices_sum(self) -> None:
        assert allotest.recursive_alloc_slice_sum([[1, 2], [3]]) == 6
        assert allotest.recursive_alloc_slice_sum(((1, 2), (3,))) == 6
        assert allotest.recursive_alloc_slice_sum([]) == 0
        assert allotest.recursive_alloc_slice_sum([[], [1]]) == 1
        with pytest.raises(TypeError, match="expected a sequence"):
            allotest.recursive_alloc_slice_sum(42)  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError):
            allotest.recursive_alloc_slice_sum([[1, 2], [3, "bad"]])  # ty: ignore[invalid-argument-type]
        # Cleanup after a nested failure leaves allocator state usable.
        assert allotest.recursive_alloc_slice_sum([[1], [2]]) == 3

    def test_tuple_with_slice(self) -> None:
        assert allotest.recursive_alloc_pair_echo(([1, 2, 3], "label")) == (
            [1, 2, 3],
            "label",
        )
        assert allotest.recursive_alloc_pair_echo(([], "")) == ([], "")
        with pytest.raises(TypeError, match="expected tuple of length 2, got 1"):
            allotest.recursive_alloc_pair_echo((1,))  # ty: ignore[invalid-argument-type]
        with pytest.raises(TypeError):
            allotest.recursive_alloc_pair_echo((["bad"], "label"))  # ty: ignore[invalid-argument-type]
        # Default fromPyAlloc byte-slice copying accepts bytes-like inputs.
        assert allotest.recursive_alloc_pair_echo(([1], b"bytes")) == (
            [1],
            "bytes",
        )

    def test_nested_struct_config(self) -> None:
        source = {
            "name": "cfg",
            "tags": ["a", "b"],
            "matrix": [[1, 2], [3, 4]],
            "pair": ([5, 6], "tag"),
        }
        assert allotest.recursive_alloc_config_echo(source) == {
            "name": "cfg",
            "tags": ["a", "b"],
            "matrix": [[1, 2], [3, 4]],
            "pair": ([5, 6], "tag"),
            "note": None,
        }
        assert allotest.recursive_alloc_config_echo({**source, "note": "hello"}) == {
            "name": "cfg",
            "tags": ["a", "b"],
            "matrix": [[1, 2], [3, 4]],
            "pair": ([5, 6], "tag"),
            "note": "hello",
        }
        # Default fromPyAlloc byte-slice handling copies from bytes-like inputs.
        assert allotest.recursive_alloc_config_echo(
            {**source, "name": bytearray(b"cfg")}
        )["name"] == "cfg"

    def test_nested_struct_errors_cleanup(self) -> None:
        source = {
            "name": "cfg",
            "tags": ["a"],
            "matrix": [[1, 2], [3, 4]],
            "pair": ([5], "tag"),
        }
        with pytest.raises(TypeError, match="missing dict key 'matrix'"):
            allotest.recursive_alloc_config_echo({k: v for k, v in source.items() if k != "matrix"})
        with pytest.raises(TypeError):
            allotest.recursive_alloc_config_echo({**source, "matrix": [[1], [2, "bad"]]})
        bytes_like = allotest.recursive_alloc_config_echo(
            {**source, "pair": ([1], b"bytes")}
        )
        assert bytes_like["pair"] == ([1], "bytes")
        # Successful conversion still works after partial nested failures.
        assert allotest.recursive_alloc_config_echo(source)["matrix"] == [[1, 2], [3, 4]]
