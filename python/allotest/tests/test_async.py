"""Tests for async protocol slots (__await__, __aiter__, __anext__)."""

import asyncio
import inspect
from typing import Any

import pytest

import allotest


async def _await_value(awaitable: allotest.AwaitableValue) -> int:
    return await awaitable


async def _collect(counter: allotest.AsyncCounter) -> list[int]:
    return [value async for value in counter]


async def _next_value(counter: allotest.AsyncCounter) -> int:
    return await anext(counter)


async def _next_or_default(counter: allotest.AsyncCounter) -> int | str:
    return await anext(counter, "fallback")


class TestAwaitSlot:
    def test_await_returns_value(self) -> None:
        assert asyncio.run(_await_value(allotest.AwaitableValue(42))) == 42
        assert asyncio.run(_await_value(allotest.AwaitableValue(-5))) == -5

    def test_await_multiple_values(self) -> None:
        async def main() -> tuple[int, int]:
            first = await allotest.AwaitableValue(1)
            second = await allotest.AwaitableValue(2)
            return first, second

        assert asyncio.run(main()) == (1, 2)

    def test_await_protocol_iterator(self) -> None:
        iterator = allotest.AwaitableValue(7).__await__()
        assert iter(iterator) is iterator
        with pytest.raises(StopIteration) as first:
            next(iterator)
        assert first.value.value == 7
        with pytest.raises(StopIteration):
            next(iterator)

    def test_isawaitable(self) -> None:
        assert inspect.isawaitable(allotest.AwaitableValue(0))

    def test_subclass_inherits_await(self) -> None:
        class Derived(allotest.AwaitableValue):
            pass

        assert asyncio.run(_await_value(Derived(11))) == 11

    def test_gather_multiple_awaitables(self) -> None:
        async def main() -> list[int]:
            values = await asyncio.gather(
                _await_value(allotest.AwaitableValue(10)),
                _await_value(allotest.AwaitableValue(20)),
            )
            return list(values)

        assert asyncio.run(main()) == [10, 20]

    def test_await_non_awaitable_raises(self) -> None:
        async def main(awaitable: Any) -> Any:
            return await awaitable

        with pytest.raises(TypeError):
            asyncio.run(main(object()))


class TestAsyncIteratorSlots:
    def test_async_for(self) -> None:
        assert asyncio.run(_collect(allotest.AsyncCounter(4))) == [0, 1, 2, 3]

    def test_async_for_empty(self) -> None:
        assert asyncio.run(_collect(allotest.AsyncCounter(0))) == []

    def test_aiter_returns_self(self) -> None:
        counter = allotest.AsyncCounter(2)
        assert aiter(counter) is counter

    def test_anext_returns_awaitable(self) -> None:
        counter = allotest.AsyncCounter(1)
        awaitable = anext(counter)
        assert inspect.isawaitable(awaitable)

        async def main() -> int:
            return await awaitable

        assert asyncio.run(main()) == 0

    def test_anext_builtin(self) -> None:
        counter = allotest.AsyncCounter(2)
        assert asyncio.run(_next_value(counter)) == 0
        assert asyncio.run(_next_value(counter)) == 1

    def test_anext_exhausted_raises_stop_async_iteration(self) -> None:
        with pytest.raises(StopAsyncIteration):
            asyncio.run(_next_value(allotest.AsyncCounter(0)))

    def test_anext_default(self) -> None:
        assert asyncio.run(_next_or_default(allotest.AsyncCounter(0))) == "fallback"
        assert asyncio.run(_next_or_default(allotest.AsyncCounter(1))) == 0

    def test_async_for_break(self) -> None:
        async def main() -> list[int]:
            values: list[int] = []
            async for value in allotest.AsyncCounter(3):
                values.append(value)
                if len(values) == 2:
                    break
            return values

        assert asyncio.run(main()) == [0, 1]


class TestAsyncBuiltinValidation:
    def test_aiter_requires_aiter_slot(self) -> None:
        value: Any = allotest.AwaitableValue(0)
        with pytest.raises(TypeError):
            aiter(value)

    def test_anext_requires_anext_slot(self) -> None:
        value: Any = allotest.AwaitableValue(0)
        with pytest.raises(TypeError):
            anext(value)
