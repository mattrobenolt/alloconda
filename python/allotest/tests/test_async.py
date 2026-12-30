"""Tests for async protocol slots, Py_am_send, async generators, and asyncio."""

import asyncio
import inspect
import sys
from collections.abc import AsyncIterator, Generator, Iterator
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


async def _await_send(awaitable: allotest.SendAwaitable) -> int:
    return await awaitable


class TestSendSlot:
    def test_await_uses_am_send_slot(self) -> None:
        obj = allotest.SendAwaitable(42, 0, False, None)
        assert asyncio.run(_await_send(obj)) == 42
        assert obj.send_calls() + obj.next_calls() == 1

    def test_await_am_send_yields_then_returns(self) -> None:
        obj = allotest.SendAwaitable(42, 2, False, None)
        assert asyncio.run(_await_send(obj)) == 42
        assert obj.send_calls() + obj.next_calls() == 3

    def test_await_am_send_error_propagates(self) -> None:
        obj = allotest.SendAwaitable(0, 0, True, None)
        with pytest.raises(ValueError, match="send failed"):
            asyncio.run(_await_send(obj))
        assert obj.send_calls() + obj.next_calls() == 1

    def test_asyncio_callback_steps_am_send_slot(self) -> None:
        async def main() -> tuple[str, Any, int, int]:
            obj = allotest.SendAwaitable(42, 1, False, 99)
            future = allotest.pending_future()

            def step() -> None:
                kind, value = allotest.object_send(obj, None)
                future.set_result((kind, value))

            allotest.schedule_soon(step)
            kind, value = await future
            return kind, value, obj.send_calls(), obj.next_calls()

        assert asyncio.run(main()) == ("yielded", 99, 1, 0)

    def test_pyiter_send_yield_and_return(self) -> None:
        obj = allotest.SendAwaitable(7, 1, False, 99)
        kind, value = allotest.object_send(obj, None)
        assert (kind, value) == ("yielded", 99)
        kind, value = allotest.object_send(obj, None)
        assert (kind, value) == ("returned", 7)
        assert obj.send_calls() == 2

    def test_pyiter_send_yield_none(self) -> None:
        obj = allotest.SendAwaitable(5, 1, False, None)
        kind, value = allotest.object_send(obj, None)
        assert kind == "yielded"
        assert value is None

    def test_pyiter_send_generator_interop(self) -> None:
        def gen() -> Generator[int, None, int]:
            yield 1
            return 42

        iterator = gen()
        assert allotest.object_send(iterator, None) == ("yielded", 1)
        assert allotest.object_send(iterator, None) == ("returned", 42)

    def test_pyiter_send_generator_sends_values(self) -> None:
        def accumulator() -> Generator[int, int, int]:
            total = 0
            for i in range(3):
                sent = yield i
                total += sent
            return total

        iterator = accumulator()
        assert allotest.object_send(iterator, None) == ("yielded", 0)
        assert allotest.object_send(iterator, 10) == ("yielded", 1)
        assert allotest.object_send(iterator, 20) == ("yielded", 2)
        assert allotest.object_send(iterator, 0) == ("returned", 30)

    def test_pyiter_send_generator_error_propagates(self) -> None:
        def bad() -> Iterator[int]:
            yield 1
            raise ValueError("generator failed")

        iterator = bad()
        assert allotest.object_send(iterator, None) == ("yielded", 1)
        with pytest.raises(ValueError, match="generator failed"):
            allotest.object_send(iterator, None)

    def test_pyiter_send_sent_arg_refcount(self) -> None:
        sentinel = object()
        echo = allotest.SendEcho()
        before = sys.getrefcount(sentinel)
        kind, value = allotest.object_send(echo, sentinel)
        assert kind == "returned"
        assert value is sentinel
        assert sys.getrefcount(sentinel) == before + 1
        del value
        assert sys.getrefcount(sentinel) == before

    def test_pyiter_send_error_does_not_leak_sent_arg(self) -> None:
        sentinel = object()
        failing = allotest.SendAwaitable(0, 0, True, None)
        before = sys.getrefcount(sentinel)
        with pytest.raises(ValueError, match="send failed"):
            allotest.object_send(failing, sentinel)
        assert sys.getrefcount(sentinel) == before

    def test_pyiter_send_object_and_optional_receivers(self) -> None:
        sentinel = object()
        assert allotest.object_send(allotest.SendEcho(), sentinel) == (
            "returned",
            sentinel,
        )
        assert allotest.object_send(allotest.SendOptionalEcho(), sentinel) == (
            "returned",
            sentinel,
        )


async def _agen_values() -> AsyncIterator[int]:
    yield 1
    yield 2
    yield 3


async def _agen_throw() -> AsyncIterator[int]:
    try:
        yield 1
    except ValueError:
        yield 99


class TestAsyncGeneratorWrapper:
    def test_is_async_generator(self) -> None:
        agen = _agen_values()
        assert allotest.async_generator_check(agen) is True
        assert allotest.async_generator_check(object()) is False
        assert allotest.async_generator_check([]) is False
        assert allotest.async_generator_check(_agen_values) is False

    def test_async_generator_roundtrip(self) -> None:
        agen = _agen_values()
        assert allotest.async_generator_roundtrip(agen) is agen
        with pytest.raises(TypeError, match="expected async generator"):
            allotest.async_generator_roundtrip(object())

    def test_asend_anext_aiter_and_aclose(self) -> None:
        async def main() -> tuple[int, int, bool]:
            agen = _agen_values()
            first = await allotest.async_generator_asend(agen, None)
            second = await allotest.async_generator_anext(agen)
            same = allotest.async_generator_aiter(agen) is agen
            await allotest.async_generator_aclose(agen)
            return first, second, same

        assert asyncio.run(main()) == (1, 2, True)

    def test_asend_after_aclose_raises_stop_async_iteration(self) -> None:
        async def main() -> None:
            agen = _agen_values()
            assert await allotest.async_generator_asend(agen, None) == 1
            await allotest.async_generator_aclose(agen)
            with pytest.raises(StopAsyncIteration):
                await allotest.async_generator_asend(agen, None)

        asyncio.run(main())

    def test_athrow(self) -> None:
        async def main() -> int:
            agen = _agen_throw()
            assert await allotest.async_generator_asend(agen, None) == 1
            return await allotest.async_generator_athrow(agen, ValueError("boom"))

        assert asyncio.run(main()) == 99

    def test_rejects_non_async_generator(self) -> None:
        with pytest.raises(TypeError, match="expected async generator"):
            allotest.async_generator_asend(object(), None)


async def _coro_value() -> str:
    await asyncio.sleep(0)
    return "task-done"


async def _await_future(future: Any) -> Any:
    return await future


class TestAsyncioIntegration:
    def test_schedule_soon_runs_callback(self) -> None:
        async def main() -> list[str]:
            seen: list[str] = []
            handle = allotest.schedule_soon(lambda: seen.append("soon"))
            assert handle is not None
            assert seen == []
            await asyncio.sleep(0)
            return seen

        assert asyncio.run(main()) == ["soon"]

    def test_schedule_later_runs_callback(self) -> None:
        async def main() -> list[str]:
            seen: list[str] = []
            allotest.schedule_later(0.001, lambda: seen.append("later"))
            await asyncio.sleep(0.05)
            return seen

        assert asyncio.run(main()) == ["later"]

    def test_schedule_requires_running_loop(self) -> None:
        with pytest.raises(RuntimeError):
            allotest.schedule_soon(lambda: None)

    def test_resolved_future_await(self) -> None:
        async def main() -> int:
            return await allotest.resolved_future(42)

        assert asyncio.run(main()) == 42

    def test_failed_future_propagates_exception(self) -> None:
        async def main() -> None:
            await allotest.failed_future("boom")

        with pytest.raises(ValueError, match="boom"):
            asyncio.run(main())

    def test_create_task_returns_task(self) -> None:
        async def main() -> str:
            task = allotest.create_task(_coro_value())
            assert isinstance(task, asyncio.Task)
            return await task

        assert asyncio.run(main()) == "task-done"

    def test_scheduled_callback_resolves_future(self) -> None:
        async def main() -> int:
            future = allotest.pending_future()

            def resolve() -> None:
                future.set_result(99)

            allotest.schedule_soon(resolve)
            return await future

        assert asyncio.run(main()) == 99

    def test_task_cancellation_cancels_pending_future(self) -> None:
        async def main() -> bool:
            future = allotest.pending_future()
            task = asyncio.create_task(_await_future(future))
            await asyncio.sleep(0)
            task.cancel()
            with pytest.raises(asyncio.CancelledError):
                await task
            return future.cancelled()

        assert asyncio.run(main()) is True
