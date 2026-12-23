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


class TestSubinterpreterBehavior:
    """Document and test subinterpreter import gating."""

    def test_subinterpreter_import_is_rejected_on_python_312_plus(self) -> None:
        if sys.version_info < (3, 12):
            pytest.skip("Py_mod_multiple_interpreters gating exists on Python 3.12+")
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
        assert outcome["status"] == "rejected"
