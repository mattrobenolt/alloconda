"""Tests for PEP 489 multi-phase module state and cleanup hooks."""

from __future__ import annotations

import gc
import importlib
import json
import os
import subprocess
import sys
import textwrap
import weakref
from pathlib import Path
from typing import Any

import pytest

import allotest._allotest as ext

PROJECT_ROOT = Path(__file__).resolve().parents[1]


def _run_child(script: str) -> dict[str, Any]:
    env = os.environ.copy()
    existing = env.get("PYTHONPATH")
    env["PYTHONPATH"] = (
        str(PROJECT_ROOT)
        if not existing
        else f"{PROJECT_ROOT}{os.pathsep}{existing}"
    )
    result = subprocess.run(
        [sys.executable, "-c", textwrap.dedent(script)],
        cwd=PROJECT_ROOT,
        env=env,
        capture_output=True,
        text=True,
        check=True,
    )
    payload = result.stdout.strip().splitlines()
    assert payload, result.stderr
    return json.loads(payload[-1])


class TestModuleStateInProcess:
    """Exercise module state hooks in the currently loaded module."""

    def test_hooks_are_wired_on_module_definition(self) -> None:
        # Bits: 1 = traverse, 2 = clear, 4 = free.
        assert ext.state_hook_flags() == 7
        counts = ext.module_state_hook_counts()
        assert counts[0] >= 1
        assert ext.state_init_name_len() == len(ext.__name__)

    def test_state_counter_and_cache_roundtrip(self) -> None:
        original = ext.state_get_count()
        ext.state_set_cache(None)
        try:
            assert ext.state_add(5) == original + 5
            assert ext.state_add(-2) == original + 3
            assert ext.state_get_count() == original + 3
            assert ext.state_from_module(ext) == original + 3

            marker = object()
            ext.state_set_cache(marker)
            assert ext.state_get_cache() is marker
            ext.state_set_cache("replacement")
            assert ext.state_get_cache() == "replacement"
            assert ext.state_get_cache() is not marker
        finally:
            ext.state_set_cache(None)
            ext.state_add(original - ext.state_get_count())

    def test_state_accessor_rejects_non_modules_and_stateless_modules(self) -> None:
        with pytest.raises(TypeError):
            ext.state_from_module(None)
        with pytest.raises(TypeError):
            ext.state_from_module(42)
        with pytest.raises(TypeError, match="no alloconda module state"):
            ext.state_from_module(ext.sub)

    def test_state_traverse_runs_during_gc(self) -> None:
        class Target:
            pass

        target = Target()
        target_ref = weakref.ref(target)
        ext.state_set_cache(target)
        del target

        before = ext.module_state_hook_counts()[1]
        gc.collect()
        after = ext.module_state_hook_counts()[1]
        assert after > before
        assert target_ref() is not None

        ext.state_set_cache(None)
        gc.collect()
        assert target_ref() is None

    def test_reload_preserves_state_without_reinitializing(self) -> None:
        original = ext.state_get_count()
        before = ext.module_state_hook_counts()
        try:
            ext.state_add(3)
            reloaded = importlib.reload(ext)
            assert reloaded is ext
            assert ext.state_get_count() == original + 3
            assert ext.module_state_hook_counts() == before
            assert ext.__name__ == "allotest._allotest"
        finally:
            ext.state_add(original - ext.state_get_count())


class TestModuleStateLifecycle:
    """Verify cleanup and isolation across distinct module instances."""

    def test_reimport_isolates_state_and_runs_cleanup_hooks(self) -> None:
        outcome = _run_child(
            """
            import gc
            import json
            import sys
            import weakref

            import allotest._allotest as ext

            class Marker:
                pass

            assert ext.state_hook_flags() == 7
            assert ext.state_init_name_len() == len(ext.__name__)
            assert ext.state_get_count() == 0
            assert ext.state_get_cache() is None

            marker = Marker()
            marker_ref = weakref.ref(marker)
            assert ext.state_add(41) == 41
            ext.state_set_cache(marker)
            del marker
            assert marker_ref() is not None

            before = ext.module_state_hook_counts()
            gc.collect()
            after_gc = ext.module_state_hook_counts()
            assert after_gc[1] > before[1]

            for name in list(sys.modules):
                if name == "allotest" or name.startswith("allotest."):
                    del sys.modules[name]
            del ext
            gc.collect()
            gc.collect()
            gc.collect()
            assert marker_ref() is None

            import allotest._allotest as ext2

            counts = ext2.module_state_hook_counts()
            assert counts[0] == 2, counts
            assert counts[2] >= 1, counts
            assert counts[3] == 1, counts
            assert ext2.state_get_count() == 0
            assert ext2.state_get_cache() is None
            assert ext2.state_init_name_len() == len(ext2.__name__)
            print(json.dumps({"counts": counts}))
            """
        )
        assert outcome["counts"][0] == 2

    def test_partial_state_init_failure_cleans_up(self) -> None:
        outcome = _run_child(
            """
            import gc
            import json
            import sys

            import allotest._allotest as ext

            initial = ext.module_state_hook_counts()
            assert initial[0] == 1, initial
            assert initial[2] == 0, initial
            assert initial[3] == 0, initial
            ext.module_state_fail_next_init()
            for name in list(sys.modules):
                if name == "allotest" or name.startswith("allotest."):
                    del sys.modules[name]
            del ext
            gc.collect()
            gc.collect()

            try:
                import allotest._allotest  # noqa: F401
            except RuntimeError as exc:
                assert "simulated module state init failure" in str(exc)
            else:
                raise AssertionError("expected module state init failure")

            gc.collect()
            gc.collect()
            import allotest._allotest as ext2

            counts = ext2.module_state_hook_counts()
            assert counts[0] == 3, counts
            assert counts[2] >= 2, counts
            assert counts[3] == 2, counts
            assert ext2.state_get_count() == 0
            assert ext2.state_get_cache() is None
            print(json.dumps({"counts": counts}))
            """
        )
        assert outcome["counts"][0] == 3


class TestCachedModuleAPIs:
    """Exercise alloconda's per-interpreter cached Python module APIs."""

    def test_cached_module_lookups_return_expected_objects(self) -> None:
        import dataclasses
        import typing

        assert ext.cached_builtins_name() == "builtins"
        assert ext.cached_builtins_has_len() is True
        assert ext.cached_typing_name() == "typing"
        assert ext.cached_typing_has_any() is True
        assert ext.cached_dataclasses_name() == "dataclasses"
        assert ext.cached_none_type_name() == "NoneType"
        assert ext.cached_unwrap_optional_name(typing.Optional[int]) == "int"  # noqa: UP045
        assert ext.cached_unwrap_optional_name(int) is None

        @dataclasses.dataclass
        class Sample:
            value: int

        assert ext.is_dataclass(Sample) is True
        assert ext.is_dataclass(Sample(1)) is True
        assert ext.is_dataclass(object()) is False


class TestClassExceptionRegistryLifecycle:
    """Verify per-interpreter class/exception registries survive reimports."""

    def test_reimport_rebuilds_class_and_exception_registries(self) -> None:
        outcome = _run_child(
            """
            import gc
            import json
            import sys

            import allotest._allotest as ext

            old_adder_type = ext.Adder
            old_error_type = ext.MyError
            old_adder = ext.Adder()
            assert old_adder.add(2, 3) == 5
            box = ext.PayloadBox(41)
            assert box.get() == 41
            assert ext.payloadbox_payload_from(box) == 41

            for name in list(sys.modules):
                if name == "allotest" or name.startswith("allotest."):
                    del sys.modules[name]
            del box
            del ext
            gc.collect()
            gc.collect()

            import allotest._allotest as ext2

            assert ext2.Adder is not old_adder_type
            assert ext2.MyError is not old_error_type
            assert ext2.Adder().add(4, 5) == 9
            box2 = ext2.PayloadBox(12)
            assert box2.get() == 12
            assert ext2.payloadbox_payload_from(box2) == 12
            try:
                ext2.raise_my_error("reimported")
            except ext2.MyError as exc:
                assert str(exc) == "reimported"
            else:
                raise AssertionError("expected MyError after reimport")
            assert ext2.my_error_type() is ext2.MyError
            assert old_adder.add(1, 1) == 2
            print(json.dumps({"ok": True}))
            """
        )
        assert outcome["ok"] is True


class TestSubinterpreterBehavior:
    """Test subinterpreter support and per-interpreter isolation."""

    def test_subinterpreter_import_matches_slot_support(self) -> None:
        script = f"""
            import json
            import sys

            try:
                import _interpreters as interp_mod
            except ImportError:
                try:
                    import _xxsubinterpreters as interp_mod
                except ImportError:
                    print(json.dumps({{"status": "skip"}}))
                    raise SystemExit(0)

            code = (
                "import sys\\n"
                "sys.path.insert(0, {str(PROJECT_ROOT)!r})\\n"
                "import allotest._allotest\\n"
            )
            interp = interp_mod.create()
            try:
                try:
                    result = interp_mod.run_string(interp, code)
                except Exception as exc:
                    text = f"{{type(exc).__name__}}: {{exc}}"
                    status = (
                        "rejected"
                        if "ImportError" in text or "subinterpreters" in text
                        else f"unexpected: {{text}}"
                    )
                    print(json.dumps({{"status": status}}))
                else:
                    if result is None:
                        status = "imported"
                    else:
                        err_type = str(getattr(result, "type", ""))
                        msg = str(getattr(result, "msg", result))
                        if "ImportError" in err_type or "subinterpreters" in msg:
                            status = "rejected"
                        else:
                            status = f"unexpected: {{msg}}"
                    print(json.dumps({{"status": status}}))
            finally:
                interp_mod.destroy(interp)
            """
        outcome = _run_child(script)
        if outcome["status"] == "skip":
            pytest.skip("subinterpreter API not available")
        if ext.multiple_interpreters_slot() or sys.version_info < (3, 12):
            assert outcome["status"] == "imported", outcome
        else:
            # Only ABI3 builds with a minimum below 3.12 omit the slot on
            # Python 3.12+; CPython's default isolated subinterpreter then
            # rejects the module.
            assert outcome["status"] == "rejected", outcome

    def test_subinterpreter_isolation_cached_apis_and_cleanup(self) -> None:
        if not ext.multiple_interpreters_slot() and sys.version_info >= (3, 12):
            pytest.skip(
                "this build omits Py_mod_multiple_interpreters for 3.12+ subinterpreters"
            )
        script = """
            import gc
            import json
            import sys

            try:
                import _interpreters as interp_mod
            except ImportError:
                try:
                    import _xxsubinterpreters as interp_mod
                except ImportError:
                    print(json.dumps({"status": "skip"}))
                    raise SystemExit(0)

            PROJECT_ROOT = __PROJECT_ROOT__
            sys.path.insert(0, PROJECT_ROOT)
            import allotest._allotest as ext

            original_count = ext.state_get_count()
            ext.state_set_cache(None)
            ext.state_add(1000 - original_count)
            main_count = ext.state_get_count()
            main_marker = object()
            ext.state_set_cache(main_marker)

            main_class_id = id(ext.Adder)
            main_exc_id = id(ext.MyError)

            sub_code = (
                "import dataclasses, gc, sys, typing, weakref\\n"
                f"sys.path.insert(0, {PROJECT_ROOT!r})\\n"
                "import allotest._allotest as sub\\n"
                f"assert id(sub.Adder) != {main_class_id}, 'class identity shared'\\n"
                f"assert id(sub.MyError) != {main_exc_id}, 'exception identity shared'\\n"
                "adder = sub.Adder()\\n"
                "assert adder.add(2, 3) == 5\\n"
                "assert sub.PayloadBox(41).get() == 41\\n"
                "base = sub.BaseAdder()\\n"
                "assert base.add(1, 2) == 3\\n"
                "assert sub.baseadder_is_instance(base) is True\\n"
                "assert sub.baseadder_is_instance(adder) is False\\n"
                "try:\\n"
                "    sub.raise_my_error('boom')\\n"
                "except sub.MyError as exc:\\n"
                "    assert str(exc) == 'boom'\\n"
                "else:\\n"
                "    raise AssertionError('expected MyError')\\n"
                "assert sub.my_error_type() is sub.MyError\\n"
                "assert sub.state_get_count() == 0\\n"
                "assert sub.state_get_cache() is None\\n"
                "assert sub.state_add(7) == 7\\n"
                "assert sub.state_get_count() == 7\\n"
                "class Marker:\\n"
                "    pass\\n"
                "marker = Marker()\\n"
                "marker_ref = weakref.ref(marker)\\n"
                "sub.state_set_cache(marker)\\n"
                "del marker\\n"
                "gc.collect()\\n"
                "assert marker_ref() is not None\\n"
                "sub.state_set_cache(None)\\n"
                "gc.collect()\\n"
                "assert marker_ref() is None\\n"
                "holder = sub.Adder()\\n"
                "try:\\n"
                "    holder_ref = weakref.ref(holder)\\n"
                "except TypeError:\\n"
                "    holder_ref = None\\n"
                "del holder\\n"
                "gc.collect()\\n"
                "if holder_ref is not None:\\n"
                "    assert holder_ref() is None\\n"
                "sub.gil_sleep_ms(1)\\n"
                "assert sub.add(2, 3) == 5\\n"
                "sub.gil_restore_then_deinit()\\n"
                "assert sub.add(3, 4) == 7\\n"
                "assert sub.cached_builtins_name() == 'builtins'\\n"
                "assert sub.cached_builtins_has_len() is True\\n"
                "assert sub.cached_typing_name() == 'typing'\\n"
                "assert sub.cached_typing_has_any() is True\\n"
                "assert sub.cached_dataclasses_name() == 'dataclasses'\\n"
                "assert sub.cached_none_type_name() == 'NoneType'\\n"
                "assert sub.cached_unwrap_optional_name(typing.Optional[int]) == 'int'\\n"
                "assert sub.cached_unwrap_optional_name(int) is None\\n"
                "@dataclasses.dataclass\\n"
                "class SubData:\\n"
                "    value: int\\n"
                "assert sub.is_dataclass(SubData)\\n"
                "assert sub.is_dataclass(SubData(1))\\n"
                "assert not sub.is_dataclass(object())\\n"
                "old_type = sub.Adder\\n"
                "old_exc = sub.MyError\\n"
                "for name in list(sys.modules):\\n"
                "    if name == 'allotest' or name.startswith('allotest.'):\\n"
                "        del sys.modules[name]\\n"
                "del sub\\n"
                "gc.collect()\\n"
                "gc.collect()\\n"
                "import allotest._allotest as sub2\\n"
                "assert sub2.Adder is not old_type\\n"
                "assert sub2.MyError is not old_exc\\n"
                "assert sub2.Adder().add(4, 5) == 9\\n"
                "assert sub2.state_get_count() == 0\\n"
                "assert sub2.cached_none_type_name() == 'NoneType'\\n"
                "gc.collect()\\n"
            )

            interp = interp_mod.create()
            try:
                try:
                    result = interp_mod.run_string(interp, sub_code)
                except Exception as exc:
                    raise RuntimeError(
                        f"subinterpreter failed: {type(exc).__name__}: {exc}"
                    ) from exc
                if result is not None:
                    detail = getattr(result, "errdisplay", None) or result
                    raise RuntimeError(f"subinterpreter failed: {detail}")
            finally:
                interp_mod.destroy(interp)

            assert ext.state_get_count() == main_count
            assert ext.state_get_cache() is main_marker

            # Repeated interpreter teardown exercises per-interpreter dict cleanup.
            for _ in range(3):
                interp = interp_mod.create()
                try:
                    result = interp_mod.run_string(
                        interp,
                        f"import sys\\nsys.path.insert(0, {PROJECT_ROOT!r})\\n"
                        "import allotest._allotest as sub\\n"
                        "assert sub.Adder().add(1, 1) == 2\\n"
                        "assert sub.cached_none_type_name() == 'NoneType'\\n"
                        "import gc\\ngc.collect()\\n",
                    )
                    if result is not None:
                        raise RuntimeError(f"cleanup cycle failed: {result}")
                finally:
                    interp_mod.destroy(interp)

            ext.state_set_cache(None)
            ext.state_add(original_count - ext.state_get_count())
            print(json.dumps({"status": "ok"}))
            """
        outcome = _run_child(
            script.replace("__PROJECT_ROOT__", repr(str(PROJECT_ROOT)))
        )
        if outcome["status"] == "skip":
            pytest.skip("subinterpreter API not available")
        assert outcome["status"] == "ok", outcome


class TestSubinterpreterSubmodules:
    """Verify submodule caches, finder, and lazy loading in subinterpreters."""

    def test_subinterpreter_submodule_isolation_lazy_and_cleanup(self) -> None:
        if not ext.multiple_interpreters_slot() and sys.version_info >= (3, 12):
            pytest.skip(
                "this build omits Py_mod_multiple_interpreters for 3.12+ subinterpreters"
            )
        script = """
            import gc
            import importlib
            import importlib.abc
            import importlib.machinery
            import importlib.util
            import json
            import sys
            import textwrap

            try:
                import _interpreters as interp_mod
            except ImportError:
                try:
                    import _xxsubinterpreters as interp_mod
                except ImportError:
                    print(json.dumps({"status": "skip"}))
                    raise SystemExit(0)

            PROJECT_ROOT = __PROJECT_ROOT__
            sys.path.insert(0, PROJECT_ROOT)
            import allotest._allotest as ext

            main_finders = [
                finder
                for finder in sys.meta_path
                if type(finder).__name__ == "_SubmoduleFinder"
            ]
            assert len(main_finders) == 1, main_finders
            main_lazy = ext.lazy_sub
            assert "lazy_add" not in vars(main_lazy)
            assert main_lazy.LazyAdder().add(1, 1) == 2
            main_deep = importlib.import_module("allotest._allotest.lazy_dotted.deep")
            assert main_deep.deep_value() == 55
            main_ids = {
                "module": id(ext),
                "sub_module": id(ext.sub),
                "sub_class": id(ext.sub.SubAdder),
                "sub_exception": id(ext.sub.SubError),
                "lazy_module": id(main_lazy),
                "lazy_class": id(main_lazy.LazyAdder),
                "lazy_exception": id(main_lazy.LazyError),
                "lazy_dotted_deep": id(main_deep),
                "finder_instance": id(main_finders[0]),
                "finder_type": id(type(main_finders[0])),
                "loader_type": id(type(ext.sub.__loader__)),
            }

            sub_code = textwrap.dedent(
                r'''
                import gc
                import importlib
                import importlib.abc
                import importlib.machinery
                import importlib.util
                import sys

                sys.path.insert(0, __PROJECT_ROOT__)
                import allotest._allotest as sub

                main_ids = __MAIN_IDS__

                assert id(sub) != main_ids["module"]
                assert id(sub.sub) != main_ids["sub_module"]
                assert id(sub.sub.SubAdder) != main_ids["sub_class"]
                assert id(sub.sub.SubError) != main_ids["sub_exception"]
                assert sub.sub.SubAdder().add(2, 3) == 5
                assert sub.sub.SubBox(9).get() == 9
                try:
                    sub.sub.sub_raise_error("sub boom")
                except sub.sub.SubError as exc:
                    assert str(exc) == "sub boom"
                else:
                    raise AssertionError("expected SubError")
                assert sub.sub.sub_error_type() is sub.sub.SubError

                finders = [
                    finder
                    for finder in sys.meta_path
                    if type(finder).__name__ == "_SubmoduleFinder"
                ]
                assert len(finders) == 1, finders
                finder = finders[0]
                assert id(finder) != main_ids["finder_instance"]
                assert id(type(finder)) != main_ids["finder_type"]
                assert isinstance(finder, importlib.abc.MetaPathFinder)
                assert id(type(sub.sub.__loader__)) != main_ids["loader_type"]
                assert isinstance(sub.sub.__loader__, importlib.abc.Loader)
                assert isinstance(sub.__spec__, importlib.machinery.ModuleSpec)
                assert sub.__path__ == []
                assert sub.sub.__path__ == []
                assert (
                    importlib.util.find_spec("allotest._allotest.sub")
                    is sub.sub.__spec__
                )
                assert (
                    importlib.util.find_spec("allotest._allotest.sub.deep")
                    is sub.sub.deep.__spec__
                )
                assert (
                    importlib.util.find_spec("allotest._allotest.sub.deep.leaf")
                    is sub.sub.deep.leaf.__spec__
                )
                assert (
                    importlib.util.find_spec("allotest._allotest.extra")
                    is sub.extra.__spec__
                )
                assert importlib.util.find_spec("allotest._allotest.missing") is None
                assert importlib.reload(sub.sub) is sub.sub
                assert sub.sub.SubAdder().add(3, 4) == 7
                assert sub.sub.__all__ == sorted(sub.sub.__all__)
                assert "sub_add" in dir(sub.sub)

                async def _agen():
                    yield 1

                agen = _agen()
                assert sub.async_generator_check(agen) is True
                assert sub.async_generator_check(object()) is False
                del agen

                lazy = sub.lazy_sub
                assert lazy.__name__ == "allotest._allotest.lazy_sub"
                assert lazy.__package__ == "allotest._allotest"
                assert lazy.__doc__ == "Lazy child module."
                assert lazy.__path__ == []
                assert "lazy_add" not in vars(lazy)
                assert "LazyAdder" not in vars(lazy)
                assert "LazyError" not in vars(lazy)
                assert "deep" not in vars(lazy)
                assert "nested_lazy" not in vars(lazy)
                lazy_spec = lazy.__spec__
                assert isinstance(lazy_spec, importlib.machinery.ModuleSpec)
                assert lazy_spec.name == "allotest._allotest.lazy_sub"
                assert lazy_spec.origin == "allotest._allotest"
                assert lazy_spec.submodule_search_locations == []
                assert lazy.__loader__ is lazy_spec.loader
                assert isinstance(lazy.__loader__, importlib.abc.Loader)
                assert "lazy_add" in lazy.__all__
                assert "lazy_add" in dir(lazy)
                assert (
                    importlib.util.find_spec("allotest._allotest.lazy_sub")
                    is lazy_spec
                )
                assert (
                    importlib.import_module("allotest._allotest.lazy_sub") is lazy
                )
                assert "lazy_add" not in vars(lazy)
                assert lazy.lazy_add(2, 3) == 5
                assert "lazy_add" in vars(lazy)
                assert "deep" in vars(lazy)
                assert lazy.LazyAdder().add(4, 5) == 9
                assert id(lazy.LazyAdder) != main_ids["lazy_class"]
                assert id(lazy.LazyError) != main_ids["lazy_exception"]
                assert lazy.lazy_error_type() is lazy.LazyError
                try:
                    lazy.lazy_raise_error("lazy boom")
                except lazy.LazyError as exc:
                    assert str(exc) == "lazy boom"
                else:
                    raise AssertionError("expected LazyError")
                assert lazy.deep.lazy_deep_ping() == "lazy-deep-pong"
                assert lazy.nested_lazy.nested_lazy_value() == 88

                lazy_dotted = sub.lazy_dotted
                assert "lazy_dotted_add" not in vars(lazy_dotted)
                assert "deep" not in vars(lazy_dotted)
                deep_spec = importlib.util.find_spec(
                    "allotest._allotest.lazy_dotted.deep"
                )
                assert isinstance(deep_spec, importlib.machinery.ModuleSpec)
                assert deep_spec.name == "allotest._allotest.lazy_dotted.deep"
                assert deep_spec.origin == "allotest._allotest.lazy_dotted"
                assert deep_spec.parent == "allotest._allotest.lazy_dotted"
                assert "allotest._allotest.lazy_dotted.deep" not in sys.modules
                assert "lazy_dotted_add" not in vars(lazy_dotted)
                __import__("allotest._allotest.lazy_dotted.deep")
                deep_module = sys.modules["allotest._allotest.lazy_dotted.deep"]
                assert id(deep_module) != main_ids["lazy_dotted_deep"]
                assert deep_module.deep_value() == 55
                assert deep_module.DEEP_TAG == 55
                assert lazy_dotted.deep is deep_module
                assert "lazy_dotted_add" not in vars(lazy_dotted)
                assert lazy_dotted.lazy_dotted_add(5, 6) == 11
                assert "lazy_dotted_add" in vars(lazy_dotted)
                assert lazy_dotted.deep is deep_module
                assert importlib.reload(deep_module) is deep_module

                old_sub_module = sub.sub
                old_sub_class = sub.sub.SubAdder
                old_lazy_module = lazy
                old_lazy_class = lazy.LazyAdder
                old_loader_type = type(sub.sub.__loader__)
                for name in list(sys.modules):
                    if name == "allotest" or name.startswith("allotest."):
                        del sys.modules[name]
                del lazy
                del lazy_dotted
                del deep_module
                del sub
                gc.collect()
                gc.collect()

                import allotest._allotest as sub2

                assert sub2.sub is not old_sub_module
                assert sub2.sub.SubAdder is not old_sub_class
                assert sub2.lazy_sub is not old_lazy_module
                assert id(sub2.sub.SubAdder) != main_ids["sub_class"]
                assert sub2.sub.SubAdder().add(4, 5) == 9
                try:
                    sub2.sub.sub_raise_error("reimported")
                except sub2.sub.SubError as exc:
                    assert str(exc) == "reimported"
                else:
                    raise AssertionError("expected SubError after reimport")
                assert (
                    importlib.util.find_spec("allotest._allotest.sub")
                    is sub2.sub.__spec__
                )
                assert id(type(sub2.sub.__loader__)) != main_ids["loader_type"]
                assert type(sub2.sub.__loader__) is old_loader_type
                remaining_finders = [
                    item
                    for item in sys.meta_path
                    if type(item).__name__ == "_SubmoduleFinder"
                ]
                assert len(remaining_finders) == 1
                assert remaining_finders[0] is finder
                lazy2 = sub2.lazy_sub
                assert "lazy_add" not in vars(lazy2)
                assert (
                    importlib.import_module("allotest._allotest.lazy_sub") is lazy2
                )
                assert "lazy_add" not in vars(lazy2)
                assert lazy2.lazy_add(1, 2) == 3
                assert lazy2.LazyAdder is not old_lazy_class
                assert id(lazy2.LazyAdder) != main_ids["lazy_class"]
                loader = lazy2.__spec__.loader
                clone = loader.create_module(lazy2.__spec__)
                assert "lazy_add" not in vars(clone)
                loader.exec_module(clone)
                assert "lazy_add" not in vars(clone)
                assert clone.lazy_add(1, 1) == 2
                assert (
                    importlib.util.find_spec("allotest._allotest.lazy_dotted.deep")
                    is not None
                )
                assert "allotest._allotest.lazy_dotted.deep" not in sys.modules
                gc.collect()
                '''
            )
            sub_code = sub_code.replace("__PROJECT_ROOT__", repr(PROJECT_ROOT))
            sub_code = sub_code.replace("__MAIN_IDS__", repr(main_ids))

            interp = interp_mod.create()
            try:
                try:
                    result = interp_mod.run_string(interp, sub_code)
                except Exception as exc:
                    raise RuntimeError(
                        f"subinterpreter failed: {type(exc).__name__}: {exc}"
                    ) from exc
                if result is not None:
                    detail = getattr(result, "errdisplay", None) or result
                    raise RuntimeError(f"subinterpreter failed: {detail}")
            finally:
                interp_mod.destroy(interp)

            assert id(ext) == main_ids["module"]
            assert id(ext.sub.SubAdder) == main_ids["sub_class"]
            assert ext.sub.SubAdder().add(1, 1) == 2
            assert id(ext.lazy_sub.LazyAdder) == main_ids["lazy_class"]
            assert len(main_finders) == 1
            assert id(main_finders[0]) == main_ids["finder_instance"]
            assert main_finders[0] in sys.meta_path

            for _ in range(2):
                cleanup_code = textwrap.dedent(
                    f'''
                    import gc
                    import importlib.util
                    import sys

                    sys.path.insert(0, {PROJECT_ROOT!r})
                    import allotest._allotest as child
                    assert "lazy_add" not in vars(child.lazy_sub)
                    assert child.lazy_sub.lazy_add(2, 2) == 4
                    assert (
                        importlib.util.find_spec(
                            "allotest._allotest.lazy_dotted.deep"
                        )
                        is not None
                    )
                    gc.collect()
                    '''
                )
                interp = interp_mod.create()
                try:
                    result = interp_mod.run_string(interp, cleanup_code)
                    if result is not None:
                        detail = getattr(result, "errdisplay", None) or result
                        raise RuntimeError(
                            f"subinterpreter cleanup cycle failed: {detail}"
                        )
                finally:
                    interp_mod.destroy(interp)

            print(json.dumps({"status": "ok"}))
            """
        outcome = _run_child(
            script.replace("__PROJECT_ROOT__", repr(str(PROJECT_ROOT)))
        )
        if outcome["status"] == "skip":
            pytest.skip("subinterpreter API not available")
        assert outcome["status"] == "ok", outcome
