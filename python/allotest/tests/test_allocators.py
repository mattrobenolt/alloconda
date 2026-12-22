"""Tests for the Python memory allocator domains exposed as Zig allocators."""

import allotest


class TestPythonAllocators:
    """Exercise py.memAllocator, py.rawAllocator, and py.objAllocator."""

    def test_container_roundtrip_all_domains(self) -> None:
        assert allotest.allocator_container_sum() == (2016, 2016, 2016)

    def test_aligned_alloc_realloc_resize_free(self) -> None:
        for _ in range(3):
            assert allotest.allocator_alignment_check() is True

    def test_out_of_memory_returns_zig_error(self) -> None:
        assert allotest.allocator_oom_check() is True

    def test_raw_allocator_usable_without_gil(self) -> None:
        assert allotest.allocator_raw_without_gil() == 32640
