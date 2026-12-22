"""Tests for cli_helpers module."""

import builtins
import subprocess
import sys
import types
from collections.abc import Mapping, Sequence
from pathlib import Path

import click
import pytest
from click.testing import CliRunner

from alloconda.cli_helpers import (
    CLICK_OPTIMIZE_CHOICES,
    LEGACY_ALIASES,
    OPTIMIZE_CHOICES,
    default_platform_tag,
    detect_module_name,
    infer_module_name_from_filename,
    lib_suffix_for_target,
    load_symbol_names,
    normalize_optimize_mode,
    resolve_arch,
    resolve_optimize_mode,
    resolve_pbs_target,
    resolve_platform_tag,
    resolve_python_version_value,
    resolve_zig_target,
    run_zig_build,
)


class TestOptimizeModes:
    """Tests for optimize mode normalization and resolution."""

    def test_canonical_choices(self) -> None:
        assert OPTIMIZE_CHOICES == ("debug", "safe", "fast", "small")

    def test_click_choices_include_canonical_and_legacy(self) -> None:
        for mode in OPTIMIZE_CHOICES:
            assert mode in CLICK_OPTIMIZE_CHOICES
        for alias in LEGACY_ALIASES:
            assert alias in CLICK_OPTIMIZE_CHOICES

    @pytest.mark.parametrize("mode", OPTIMIZE_CHOICES)
    def test_normalize_accepts_canonical_modes(self, mode: str) -> None:
        assert normalize_optimize_mode(mode) == mode

    @pytest.mark.parametrize(
        ("alias", "canonical"),
        [
            ("Debug", "debug"),
            ("ReleaseSafe", "safe"),
            ("ReleaseFast", "fast"),
            ("ReleaseSmall", "small"),
        ],
    )
    def test_normalize_accepts_legacy_aliases(
        self, alias: str, canonical: str
    ) -> None:
        assert normalize_optimize_mode(alias) == canonical

    @pytest.mark.parametrize(
        "value", ["Release", "releasefast", "FAST", " fast ", "", "bogus"]
    )
    def test_normalize_rejects_unknown_modes(self, value: str) -> None:
        with pytest.raises(ValueError) as exc_info:
            normalize_optimize_mode(value)
        message = str(exc_info.value)
        assert f"Unsupported optimize mode: {value}." in message
        assert "Use one of: debug, safe, fast, small" in message

    def test_resolve_non_release_returns_debug(self) -> None:
        assert (
            resolve_optimize_mode(release=False, optimize_flag="fast", config={})
            == "debug"
        )
        assert (
            resolve_optimize_mode(
                release=False,
                optimize_flag=None,
                config={"optimize": "ReleaseSmall"},
            )
            == "debug"
        )

    @pytest.mark.parametrize("mode", OPTIMIZE_CHOICES)
    def test_resolve_release_accepts_canonical_modes(self, mode: str) -> None:
        assert (
            resolve_optimize_mode(release=True, optimize_flag=mode, config={}) == mode
        )

    @pytest.mark.parametrize(
        ("alias", "canonical"),
        [
            ("Debug", "debug"),
            ("ReleaseSafe", "safe"),
            ("ReleaseFast", "fast"),
            ("ReleaseSmall", "small"),
        ],
    )
    def test_resolve_release_normalizes_legacy_alias(
        self, alias: str, canonical: str
    ) -> None:
        assert (
            resolve_optimize_mode(release=True, optimize_flag=alias, config={})
            == canonical
        )

    def test_resolve_release_uses_config_and_flag_override(self) -> None:
        assert (
            resolve_optimize_mode(
                release=True,
                optimize_flag=None,
                config={"optimize": "ReleaseSafe"},
            )
            == "safe"
        )
        assert (
            resolve_optimize_mode(
                release=True,
                optimize_flag="small",
                config={"optimize": "ReleaseFast"},
            )
            == "small"
        )

    def test_resolve_release_unset_returns_none(self) -> None:
        assert (
            resolve_optimize_mode(release=True, optimize_flag=None, config={}) is None
        )

    def test_resolve_invalid_raises_click_exception(self) -> None:
        with pytest.raises(click.ClickException) as exc_info:
            resolve_optimize_mode(
                release=True, optimize_flag="Release", config={}
            )
        message = str(exc_info.value)
        assert "Unsupported optimize mode: Release." in message
        assert "Use one of: debug, safe, fast, small" in message


class TestRunZigBuild:
    """Tests for run_zig_build optimize flag handling."""

    def _capture_command(
        self,
        monkeypatch: pytest.MonkeyPatch,
        *,
        release: bool,
        optimize: str | None = None,
    ) -> list[str]:
        commands: list[list[str]] = []

        def fake_run(cmd: list[str], **_kwargs: object) -> None:
            commands.append(cmd)

        monkeypatch.setattr(
            "alloconda.cli_helpers.resolve_zig_command",
            lambda use_pypi_zig=False: ["zig"],
        )
        monkeypatch.setattr("alloconda.cli_helpers.subprocess.run", fake_run)

        run_zig_build(
            release,
            None,
            "/tmp/python-include",
            optimize=optimize,
        )
        assert len(commands) == 1
        return commands[0]

    def test_default_release_uses_fast(self, monkeypatch: pytest.MonkeyPatch) -> None:
        cmd = self._capture_command(monkeypatch, release=True)
        assert "-Doptimize=fast" in cmd
        assert "-Doptimize=ReleaseFast" not in cmd
        assert "-Dpython-include=/tmp/python-include" in cmd

    @pytest.mark.parametrize(
        ("optimize", "expected"),
        [
            ("debug", "debug"),
            ("safe", "safe"),
            ("fast", "fast"),
            ("small", "small"),
            ("Debug", "debug"),
            ("ReleaseSafe", "safe"),
            ("ReleaseFast", "fast"),
            ("ReleaseSmall", "small"),
        ],
    )
    def test_explicit_optimize_is_canonicalized(
        self, monkeypatch: pytest.MonkeyPatch, optimize: str, expected: str
    ) -> None:
        cmd = self._capture_command(monkeypatch, release=True, optimize=optimize)
        assert f"-Doptimize={expected}" in cmd

    def test_non_release_without_optimize_omits_flag(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        cmd = self._capture_command(monkeypatch, release=False)
        assert not any(arg.startswith("-Doptimize=") for arg in cmd)

    def test_invalid_optimize_raises_click_exception(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        with pytest.raises(click.ClickException) as exc_info:
            self._capture_command(monkeypatch, release=True, optimize="bogus")
        assert "Use one of: debug, safe, fast, small" in str(exc_info.value)

    def test_zig_build_failure_raises_click_exception(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        def fake_run(cmd: list[str], **_kwargs: object) -> None:
            raise subprocess.CalledProcessError(returncode=2, cmd=cmd)

        monkeypatch.setattr(
            "alloconda.cli_helpers.resolve_zig_command",
            lambda use_pypi_zig=False: ["zig"],
        )
        monkeypatch.setattr("alloconda.cli_helpers.subprocess.run", fake_run)

        with pytest.raises(click.ClickException) as exc_info:
            run_zig_build(release=True, zig_target=None, python_include="/tmp/inc")

        assert str(exc_info.value) == "zig build failed (exit code 2)"

    def test_zig_build_failure_exits_cleanly(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        def fake_run(cmd: list[str], **_kwargs: object) -> None:
            raise subprocess.CalledProcessError(returncode=1, cmd=cmd)

        monkeypatch.setattr(
            "alloconda.cli_helpers.resolve_zig_command",
            lambda use_pypi_zig=False: ["zig"],
        )
        monkeypatch.setattr("alloconda.cli_helpers.subprocess.run", fake_run)

        @click.command()
        def build_cmd() -> None:
            run_zig_build(release=True, zig_target=None, python_include="/tmp/inc")

        result = CliRunner().invoke(build_cmd, [])

        assert result.exit_code == 1
        assert "Error: zig build failed (exit code 1)" in result.output
        assert "Traceback" not in result.output


class TestResolvePythonVersionValue:
    """Tests for resolve_python_version_value."""

    def test_none(self) -> None:
        assert resolve_python_version_value(None) is None

    def test_string(self) -> None:
        assert resolve_python_version_value("3.13") == "3.13"

    def test_single_element_list(self) -> None:
        assert resolve_python_version_value(["3.13"]) == "3.13"

    @pytest.mark.parametrize("value", [["3.11", "3.12"], [], [3.13], 3.13])
    def test_rejects_invalid_value(self, value: object) -> None:
        with pytest.raises(ValueError) as exc_info:
            resolve_python_version_value(value)
        message = str(exc_info.value)
        assert "python-version" in message
        assert "--python-version" in message
        assert "wheel-all" in message


class TestResolveArch:
    """Tests for resolve_arch function."""

    def test_x86_64(self) -> None:
        assert resolve_arch("x86_64") == "x86_64"

    def test_amd64_normalized(self) -> None:
        assert resolve_arch("amd64") == "x86_64"

    def test_aarch64(self) -> None:
        assert resolve_arch("aarch64") == "aarch64"

    def test_arm64_normalized(self) -> None:
        assert resolve_arch("arm64") == "aarch64"

    def test_case_insensitive(self) -> None:
        assert resolve_arch("AMD64") == "x86_64"
        assert resolve_arch("ARM64") == "aarch64"


class TestResolvePlatformTag:
    """Tests for resolve_platform_tag function."""

    def test_manylinux_shorthand(self) -> None:
        """Manylinux shorthand is expanded."""
        result = resolve_platform_tag(None, "2_28", None, "x86_64")
        assert result == "manylinux_2_28_x86_64"

    def test_musllinux_shorthand(self) -> None:
        """Musllinux shorthand is expanded."""
        result = resolve_platform_tag(None, None, "1_2", "x86_64")
        assert result == "musllinux_1_2_x86_64"

    def test_explicit_platform_tag(self) -> None:
        """Explicit platform tag is used as-is."""
        result = resolve_platform_tag("macosx_14_0_arm64", None, None, None)
        assert result == "macosx_14_0_arm64"

    def test_rejects_linux_platform_tag(self) -> None:
        """Generic linux_* platform tags are rejected."""
        import click

        with pytest.raises(click.ClickException) as exc_info:
            resolve_platform_tag("linux_x86_64", None, None, None)
        assert "not accepted by PyPI" in str(exc_info.value)
        assert "--manylinux" in str(exc_info.value)

    def test_rejects_linux_aarch64(self) -> None:
        """Generic linux_aarch64 is also rejected."""
        import click

        with pytest.raises(click.ClickException):
            resolve_platform_tag("linux_aarch64", None, None, None)

    def test_rejects_platform_tag_with_manylinux(self) -> None:
        """Cannot specify both platform-tag and manylinux."""
        import click

        with pytest.raises(click.ClickException) as exc_info:
            resolve_platform_tag("some_tag", "2_28", None, None)
        assert "Use either" in str(exc_info.value)

    def test_rejects_platform_tag_with_musllinux(self) -> None:
        """Cannot specify both platform-tag and musllinux."""
        import click

        with pytest.raises(click.ClickException):
            resolve_platform_tag("some_tag", None, "1_2", None)

    def test_rejects_windows_platform_tag(self) -> None:
        """Windows platform tags are rejected."""
        import click

        with pytest.raises(click.ClickException) as exc_info:
            resolve_platform_tag("win_amd64", None, None, "x86_64")
        assert "Windows" in str(exc_info.value)


class TestWindowsTargets:
    """Tests for removal of Windows target support."""

    def test_rejects_windows_platform_tag_in_pbs_target(self) -> None:
        """Windows platform tags do not infer a PBS target."""
        import click

        with pytest.raises(click.ClickException) as exc_info:
            resolve_pbs_target(None, "win_amd64", None, None, "x86_64")
        assert "Windows" in str(exc_info.value)

    def test_rejects_windows_pbs_target(self) -> None:
        """Explicit Windows PBS targets are rejected."""
        import click

        with pytest.raises(click.ClickException) as exc_info:
            resolve_pbs_target("x86_64-pc-windows-msvc", None, None, None, "x86_64")
        assert "Windows" in str(exc_info.value)

    def test_rejects_windows_zig_target(self) -> None:
        """Explicit Windows Zig targets are rejected."""
        import click

        with pytest.raises(click.ClickException) as exc_info:
            resolve_zig_target("x86_64-windows-msvc", None, None, None)
        assert "Windows" in str(exc_info.value)

    def test_windows_lib_suffix_is_not_inferred(self) -> None:
        """No Windows library suffix is inferred."""
        assert lib_suffix_for_target("x86_64-windows-msvc", None) is None
        assert lib_suffix_for_target(None, "win_amd64") is None

    def test_macos_and_linux_lib_suffixes(self) -> None:
        """macOS and Linux library suffixes remain supported."""
        assert lib_suffix_for_target("aarch64-macos", None) == ".dylib"
        assert lib_suffix_for_target("x86_64-linux-gnu.2.28", None) == ".so"
        assert lib_suffix_for_target(None, "macosx_14_0_arm64") == ".dylib"
        assert lib_suffix_for_target(None, "manylinux_2_28_x86_64") == ".so"


class TestDefaultPlatformTag:
    """Tests for default_platform_tag function."""

    def test_returns_string(self) -> None:
        """Returns a platform tag string."""
        tag = default_platform_tag()
        assert isinstance(tag, str)
        assert len(tag) > 0

    def test_no_hyphens_or_dots(self) -> None:
        """Platform tag has underscores, not hyphens or dots."""
        tag = default_platform_tag()
        assert "-" not in tag
        assert "." not in tag

    def test_linux_defaults_to_manylinux(self) -> None:
        """On Linux, defaults to manylinux_2_28 instead of generic linux."""
        tag = default_platform_tag()
        # If we're on Linux, it should be manylinux
        if "linux" in tag.lower():
            assert tag.startswith("manylinux_2_28_")


class _FakeLief(types.ModuleType):
    logging: object
    parse: object


def _install_fake_lief(
    monkeypatch: pytest.MonkeyPatch,
    *,
    symbols: list[str] | None = None,
    parse_error: Exception | None = None,
    parse_returns_none: bool = False,
) -> None:
    fake = _FakeLief("lief")
    fake.logging = types.SimpleNamespace(
        LEVEL=types.SimpleNamespace(ERROR=1),
        set_level=lambda _level: None,
    )

    if parse_error is not None:

        def fake_parse(_path: str) -> None:
            raise parse_error

    elif parse_returns_none:

        def fake_parse(_path: str) -> None:
            return None

    else:
        binary = types.SimpleNamespace(
            exported_symbols=[
                types.SimpleNamespace(name=name) for name in symbols or []
            ],
            dynamic_symbols=[],
            symbols=[],
        )

        def fake_parse(_path: str) -> object:
            return binary

    fake.parse = fake_parse
    monkeypatch.setitem(sys.modules, "lief", fake)


def _install_tool_mocks(
    monkeypatch: pytest.MonkeyPatch,
    *,
    system: str = "Linux",
    available: tuple[str, ...] = (),
    outputs: dict[str, tuple[int, str]] | None = None,
    calls: list[list[str]] | None = None,
) -> None:
    monkeypatch.setattr("alloconda.cli_helpers.platform.system", lambda: system)
    monkeypatch.setattr(
        "alloconda.cli_helpers.shutil.which",
        lambda name: f"/usr/bin/{name}" if name in available else None,
    )
    tool_outputs = outputs or {}

    def fake_run(cmd: list[str], **_kwargs: object) -> subprocess.CompletedProcess[str]:
        if calls is not None:
            calls.append(cmd)
        tool = cmd[0]
        returncode, stdout = tool_outputs.get(tool, (0, ""))
        return subprocess.CompletedProcess(cmd, returncode, stdout=stdout, stderr="")

    monkeypatch.setattr("alloconda.cli_helpers.subprocess.run", fake_run)


def _block_lief_import(monkeypatch: pytest.MonkeyPatch, exc: Exception) -> None:
    real_import = builtins.__import__

    def fake_import(
        name: str,
        globals_: Mapping[str, object] | None = None,
        locals_: Mapping[str, object] | None = None,
        fromlist: Sequence[str] | None = (),
        level: int = 0,
    ) -> types.ModuleType:
        if name == "lief":
            raise exc
        return real_import(name, globals_, locals_, fromlist, level)

    monkeypatch.setattr(builtins, "__import__", fake_import)


class TestModuleNameDetection:
    """Tests for module-name detection and its fallbacks."""

    def test_lief_success_returns_unique_pyinit(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _install_fake_lief(monkeypatch, symbols=["PyInit__pgz", "helper"])
        calls: list[list[str]] = []
        _install_tool_mocks(monkeypatch, calls=calls)

        assert detect_module_name(Path("lib_pgz.so")) == "_pgz"
        assert calls == []

    def test_lief_multiple_symbols_still_raise(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _install_fake_lief(monkeypatch, symbols=["PyInit__pgz", "PyInit_other"])

        with pytest.raises(click.ClickException) as exc_info:
            detect_module_name(Path("lib_pgz.so"))

        message = str(exc_info.value)
        assert "Multiple PyInit_* symbols found" in message
        assert "PyInit__pgz" in message
        assert "PyInit_other" in message

    def test_lief_without_pyinit_falls_back_to_filename(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _install_fake_lief(monkeypatch, symbols=["helper"])
        calls: list[list[str]] = []
        _install_tool_mocks(monkeypatch, calls=calls)

        assert detect_module_name(Path("lib_allotest.so")) == "_allotest"
        assert calls == []

    def test_lief_parse_error_falls_back_to_readelf(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _install_fake_lief(monkeypatch, parse_error=RuntimeError("bad library"))
        calls: list[list[str]] = []
        _install_tool_mocks(
            monkeypatch,
            available=("nm", "readelf"),
            outputs={
                "nm": (1, ""),
                "readelf": (
                    0,
                    (
                        "Symbol table '.dynsym' contains 3 entries:\n"
                        "   Num:    Value          Size Type    Bind   Vis      Ndx Name\n"
                        "     1: 0000000000001100    32 FUNC    GLOBAL DEFAULT   12 PyInit__pgz\n"
                        "     2: 0000000000000000     0 FUNC    GLOBAL DEFAULT  UND PyInit_ignored\n"
                        "     3: 0000000000000000     0 NOTYPE  LOCAL  DEFAULT  UND\n"
                    ),
                ),
            },
            calls=calls,
        )

        assert detect_module_name(Path("lib_pgz.so")) == "_pgz"
        assert [cmd[0] for cmd in calls] == ["nm", "readelf"]

    def test_lief_parse_returns_none_falls_back_to_filename(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _install_fake_lief(monkeypatch, parse_returns_none=True)
        calls: list[list[str]] = []
        _install_tool_mocks(monkeypatch, calls=calls)

        assert detect_module_name(Path("libfastproto.so")) == "fastproto"
        assert calls == []

    def test_lief_import_error_falls_back_to_nm(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setitem(sys.modules, "lief", None)
        calls: list[list[str]] = []
        _install_tool_mocks(
            monkeypatch,
            available=("nm", "readelf"),
            outputs={
                "nm": (
                    0,
                    (
                        "0000000000001180 T PyInit__pgz\n"
                        "0000000000001220 T helper_symbol\n"
                    ),
                ),
            },
            calls=calls,
        )

        assert detect_module_name(Path("lib_pgz.so")) == "_pgz"
        assert calls == [["nm", "-D", "--defined-only", "lib_pgz.so"]]

    def test_lief_oserror_falls_back_to_nm(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        _block_lief_import(
            monkeypatch,
            OSError("libstdc++.so.6: cannot open shared object file"),
        )
        calls: list[list[str]] = []
        _install_tool_mocks(
            monkeypatch,
            available=("nm",),
            outputs={
                "nm": (
                    0,
                    (
                        "                 U PyInit_ignored\n"
                        "0000000000001180 T PyInit__pgz\n"
                    ),
                ),
            },
            calls=calls,
        )

        assert detect_module_name(Path("lib_pgz.so")) == "_pgz"
        assert calls == [["nm", "-D", "--defined-only", "lib_pgz.so"]]

    def test_macos_uses_nm_gU(self, monkeypatch: pytest.MonkeyPatch) -> None:
        monkeypatch.setitem(sys.modules, "lief", None)
        calls: list[list[str]] = []
        _install_tool_mocks(
            monkeypatch,
            system="Darwin",
            available=("nm",),
            outputs={"nm": (0, "0000000000000f80 T _PyInit__pgz\n")},
            calls=calls,
        )

        assert detect_module_name(Path("lib_pgz.dylib")) == "_pgz"
        assert calls == [["nm", "-gU", "lib_pgz.dylib"]]

    def test_tools_unavailable_falls_back_to_filename(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setitem(sys.modules, "lief", None)
        calls: list[list[str]] = []
        _install_tool_mocks(monkeypatch, calls=calls)

        assert detect_module_name(Path("zig-out/lib/lib_pgz.so")) == "_pgz"
        assert calls == []

    def test_tools_without_pyinit_falls_back_to_filename(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setitem(sys.modules, "lief", None)
        calls: list[list[str]] = []
        _install_tool_mocks(
            monkeypatch,
            available=("nm", "readelf"),
            outputs={
                "nm": (0, "0000000000001180 T helper_symbol\n"),
                "readelf": (
                    0,
                    "     1: 0000000000001180     8 FUNC GLOBAL DEFAULT 12 helper_symbol\n",
                ),
            },
            calls=calls,
        )

        assert detect_module_name(Path("libfastproto.so")) == "fastproto"
        assert [cmd[0] for cmd in calls] == ["nm", "readelf"]

    def test_external_tool_multiple_symbols_raises(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setitem(sys.modules, "lief", None)
        _install_tool_mocks(
            monkeypatch,
            available=("nm",),
            outputs={
                "nm": (
                    0,
                    (
                        "0000000000001180 T PyInit__pgz\n"
                        "0000000000001220 T PyInit_other\n"
                    ),
                ),
            },
        )

        with pytest.raises(click.ClickException) as exc_info:
            detect_module_name(Path("lib_pgz.so"))

        assert "Multiple PyInit_* symbols found" in str(exc_info.value)

    def test_no_symbols_and_uninferable_filename_raises(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setattr("alloconda.cli_helpers.load_symbol_names", lambda _path: [])

        with pytest.raises(click.ClickException) as exc_info:
            detect_module_name(Path("extension.bin"))

        assert str(exc_info.value) == "No PyInit_* symbols found in extension.bin"

    def test_load_symbol_names_returns_empty_when_all_sources_fail(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        monkeypatch.setitem(sys.modules, "lief", None)
        _install_tool_mocks(monkeypatch)

        assert load_symbol_names(Path("lib_pgz.so")) == []


class TestFilenameModuleInference:
    """Tests for filename-based module-name inference."""

    @pytest.mark.parametrize(
        ("filename", "expected"),
        [
            ("lib_pgz.so", "_pgz"),
            ("lib_allotest.so", "_allotest"),
            ("libfastproto.so", "fastproto"),
            ("lib_pgz.dylib", "_pgz"),
            ("lib.so", None),
            ("extension.bin", None),
        ],
    )
    def test_infer_module_name_from_filename(
        self, filename: str, expected: str | None
    ) -> None:
        assert infer_module_name_from_filename(Path(filename)) == expected
