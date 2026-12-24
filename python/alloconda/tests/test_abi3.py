"""Tests for ABI3 / stable-ABI support."""

from __future__ import annotations

import tomllib
import zipfile
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda.build_backend import (
    build_editable,
    build_wheel,
    prepare_metadata_for_build_wheel,
)
from alloconda.cli_build import build as build_cmd
from alloconda.cli_develop import develop as develop_cmd
from alloconda.cli_helpers import (
    get_extension_suffix,
    parse_abi3_setting,
    resolve_abi3_min_version,
    resolve_extension_suffix,
    run_zig_build,
)
from alloconda.cli_wheel import wheel as wheel_cmd
from alloconda.cli_wheel_all import wheel_all
from alloconda.wheel_builder import WheelTags, resolve_wheel_tags
from alloconda.wheel_builder import build_wheel as build_wheel_impl


def write_project(root: Path, config: str = "") -> None:
    root.mkdir()
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.0.0"\n[tool.alloconda]\n' + config
    )
    package_dir = root / "demo"
    package_dir.mkdir()
    (package_dir / "__init__.py").write_text("")


def write_fake_lib(tmp_path: Path) -> Path:
    lib_path = tmp_path / "libdemo.so"
    lib_path.write_bytes(b"fake library")
    return lib_path


class TestAbi3Tags:
    """Wheel tag calculation for stable-ABI builds."""

    def test_defaults_to_cp311_abi3(self) -> None:
        tags = resolve_wheel_tags(
            python_tag=None,
            abi_tag=None,
            platform_tag="manylinux_2_28_x86_64",
            manylinux=None,
            musllinux=None,
            arch=None,
            abi3=True,
        )
        assert tags == WheelTags("cp311", "abi3", "manylinux_2_28_x86_64")

    @pytest.mark.parametrize(
        ("min_version", "python_tag"),
        [
            ("3.11", "cp311"),
            ("3.11.18", "cp311"),
            ("3.12", "cp312"),
            ("3.13", "cp313"),
            ("3.14", "cp314"),
            ("3.15", "cp315"),
        ],
    )
    def test_min_version_controls_python_tag(
        self, min_version: str, python_tag: str
    ) -> None:
        tags = resolve_wheel_tags(
            python_tag=None,
            abi_tag=None,
            platform_tag="manylinux_2_28_x86_64",
            manylinux=None,
            musllinux=None,
            arch=None,
            abi3=True,
            abi3_min_version=min_version,
        )
        assert tags.python_tag == python_tag
        assert tags.abi_tag == "abi3"
        assert tags.platform_tag == "manylinux_2_28_x86_64"

    def test_explicit_tags_override_defaults(self) -> None:
        tags = resolve_wheel_tags(
            python_tag="cp312",
            abi_tag=None,
            platform_tag=None,
            manylinux="2_28",
            musllinux=None,
            arch="x86_64",
            abi3=True,
            abi3_min_version="3.11",
        )
        assert tags == WheelTags("cp312", "abi3", "manylinux_2_28_x86_64")

    def test_non_abi3_tags_unchanged(self) -> None:
        tags = resolve_wheel_tags(
            python_tag="cp312",
            abi_tag=None,
            platform_tag="manylinux_2_28_x86_64",
            manylinux=None,
            musllinux=None,
            arch=None,
        )
        assert tags == WheelTags("cp312", "cp312", "manylinux_2_28_x86_64")


class TestAbi3VersionResolution:
    """Minimum Python version resolution and config parsing."""

    def test_default(self) -> None:
        assert resolve_abi3_min_version(None, None) == "3.11"

    def test_python_version_fallback(self) -> None:
        assert resolve_abi3_min_version(None, "3.12") == "3.12"
        assert resolve_abi3_min_version(None, "3.12.4") == "3.12"

    def test_explicit_abi3_version_wins(self) -> None:
        assert resolve_abi3_min_version("3.13", "3.12") == "3.13"
        assert resolve_abi3_min_version("3.13.1", "3.12") == "3.13"

    @pytest.mark.parametrize("value", ["2.7", "3.9", "3.10", "bogus", ""])
    def test_rejects_unsupported_versions(self, value: str) -> None:
        with pytest.raises(ValueError):
            resolve_abi3_min_version(value, None)

    def test_parse_abi3_setting(self) -> None:
        assert parse_abi3_setting(None) == (False, None)
        assert parse_abi3_setting(True) == (True, None)
        assert parse_abi3_setting(False) == (False, None)
        assert parse_abi3_setting("true") == (True, None)
        assert parse_abi3_setting("false") == (False, None)
        assert parse_abi3_setting("3.12") == (True, "3.12")
        assert parse_abi3_setting("3.12.4") == (True, "3.12")

    def test_parse_abi3_setting_rejects_bad_version(self) -> None:
        with pytest.raises(ValueError):
            parse_abi3_setting("bogus")


class TestAbi3ExtensionSuffix:
    """Extension suffix selection for stable-ABI builds."""

    def test_abi3_default_suffix(self) -> None:
        assert resolve_extension_suffix(None, abi3=True) == ".abi3.so"

    def test_explicit_suffix_wins(self) -> None:
        assert resolve_extension_suffix(".custom.so", abi3=True) == ".custom.so"

    def test_non_abi3_suffix_unchanged(self) -> None:
        assert resolve_extension_suffix(None, abi3=False) == get_extension_suffix()


class TestZigBuildAbi3Flags:
    """Zig build command-line flags for ABI3."""

    def _capture(
        self,
        monkeypatch: pytest.MonkeyPatch,
        *,
        abi3: bool = False,
        abi3_version: str | None = None,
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
            True,
            None,
            "/tmp/python-include",
            abi3=abi3,
            abi3_version=abi3_version,
        )
        assert len(commands) == 1
        return commands[0]

    def test_abi3_flags_use_default_version(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        cmd = self._capture(monkeypatch, abi3=True)
        assert "-Dabi3=true" in cmd
        assert "-Dabi3-min-version=3.11" in cmd

    def test_abi3_flags_use_requested_version(
        self, monkeypatch: pytest.MonkeyPatch
    ) -> None:
        cmd = self._capture(monkeypatch, abi3=True, abi3_version="3.12")
        assert "-Dabi3=true" in cmd
        assert "-Dabi3-min-version=3.12" in cmd

    def test_non_abi3_build_omits_flags(self, monkeypatch: pytest.MonkeyPatch) -> None:
        cmd = self._capture(monkeypatch)
        assert "-Dabi3=true" not in cmd
        assert not any(arg.startswith("-Dabi3-min-version=") for arg in cmd)


class TestAbi3WheelBuilder:
    """Wheel assembly with ABI3 tags and suffix."""

    def test_build_wheel_emits_abi3_tag_and_suffix(self, tmp_path: Path) -> None:
        root = tmp_path / "project"
        write_project(root)
        lib_path = write_fake_lib(tmp_path)
        out_dir = tmp_path / "dist"

        wheel_path = build_wheel_impl(
            release=False,
            optimize="debug",
            zig_target=None,
            lib_path=lib_path,
            module_name="demo",
            package_dir=root / "demo",
            python_version=None,
            pbs_target=None,
            python_cache=None,
            ext_suffix=None,
            out_dir=out_dir,
            project_dir=root,
            python_tag=None,
            abi_tag=None,
            platform_tag="manylinux_2_28_x86_64",
            manylinux=None,
            musllinux=None,
            arch=None,
            build_step=None,
            no_init=True,
            force_init=False,
            skip_build=True,
            include=None,
            exclude=None,
            fetch=False,
            use_pypi_zig=False,
            abi3=True,
        )

        assert wheel_path.name == "demo-0.0.0-cp311-abi3-manylinux_2_28_x86_64.whl"
        with zipfile.ZipFile(wheel_path) as zf:
            names = set(zf.namelist())
            wheel_text = zf.read("demo-0.0.0.dist-info/WHEEL").decode()
        assert "demo/demo.abi3.so" in names
        assert "Tag: cp311-abi3-manylinux_2_28_x86_64" in wheel_text

    def test_build_wheel_uses_abi3_version_and_explicit_suffix(
        self, tmp_path: Path
    ) -> None:
        root = tmp_path / "project"
        write_project(root)
        lib_path = write_fake_lib(tmp_path)
        out_dir = tmp_path / "dist"

        wheel_path = build_wheel_impl(
            release=False,
            optimize="debug",
            zig_target=None,
            lib_path=lib_path,
            module_name="demo",
            package_dir=root / "demo",
            python_version=None,
            pbs_target=None,
            python_cache=None,
            ext_suffix=".custom.so",
            out_dir=out_dir,
            project_dir=root,
            python_tag=None,
            abi_tag=None,
            platform_tag="manylinux_2_28_x86_64",
            manylinux=None,
            musllinux=None,
            arch=None,
            build_step=None,
            no_init=True,
            force_init=False,
            skip_build=True,
            include=None,
            exclude=None,
            fetch=False,
            use_pypi_zig=False,
            abi3=True,
            abi3_version="3.12",
        )

        assert wheel_path.name == "demo-0.0.0-cp312-abi3-manylinux_2_28_x86_64.whl"
        with zipfile.ZipFile(wheel_path) as zf:
            names = set(zf.namelist())
        assert "demo/demo.custom.so" in names


class TestAbi3BackendSettings:
    """PEP 517 backend settings for ABI3."""

    @pytest.mark.parametrize(
        ("config", "config_settings", "expected_abi3", "expected_version"),
        [
            ('abi3 = true\npython-version = "3.12"\n', {}, True, "3.12"),
            ('abi3 = "3.13"\n', {}, True, "3.13"),
            (
                'abi3 = true\npython-version = "3.12"\nabi3-version = "3.14"\n',
                {},
                True,
                "3.14",
            ),
            ("abi3 = true\n", {"abi3": "false"}, False, None),
            ("abi3 = true\n", {"abi3-version": "3.15"}, True, "3.15"),
        ],
    )
    def test_build_wheel_passes_abi3_settings(
        self,
        monkeypatch: pytest.MonkeyPatch,
        tmp_path: Path,
        config: str,
        config_settings: dict[str, str],
        expected_abi3: bool,
        expected_version: str | None,
    ) -> None:
        root = tmp_path / "project"
        write_project(root, config)
        captured: dict[str, object] = {}

        def fake_build_wheel_impl(**kwargs: object) -> Path:
            captured.update(kwargs)
            out_dir = kwargs["out_dir"]
            assert isinstance(out_dir, Path)
            out_dir.mkdir(parents=True, exist_ok=True)
            return out_dir / "demo-0.0.0.whl"

        monkeypatch.setattr(
            "alloconda.build_backend.build_wheel_impl", fake_build_wheel_impl
        )

        result = build_wheel(
            str(tmp_path / "dist"),
            {"project-dir": str(root), **config_settings},
        )

        assert result == "demo-0.0.0.whl"
        assert captured["abi3"] is expected_abi3
        assert captured["abi3_version"] == expected_version

    def test_prepare_metadata_writes_abi3_wheel_tag(self, tmp_path: Path) -> None:
        root = tmp_path / "project"
        write_project(root, "abi3 = true\n")
        metadata_dir = tmp_path / "metadata"
        metadata_dir.mkdir()

        dist_info = prepare_metadata_for_build_wheel(
            str(metadata_dir),
            {
                "project-dir": str(root),
                "platform-tag": "manylinux_2_28_x86_64",
            },
        )

        wheel_text = (metadata_dir / dist_info / "WHEEL").read_text()
        assert "Tag: cp311-abi3-manylinux_2_28_x86_64" in wheel_text

    def test_build_editable_emits_abi3_wheel_and_suffix(self, tmp_path: Path) -> None:
        root = tmp_path / "project"
        write_project(root, "abi3 = true\n")
        lib_path = write_fake_lib(tmp_path)
        out_dir = tmp_path / "dist"
        out_dir.mkdir()

        wheel_name = build_editable(
            str(out_dir),
            {
                "project-dir": str(root),
                "package-dir": str(root / "demo"),
                "lib": str(lib_path),
                "module-name": "demo",
                "skip-build": "true",
                "no-init": "true",
                "platform-tag": "manylinux_2_28_x86_64",
            },
        )

        assert wheel_name == "demo-0.0.0-cp311-abi3-manylinux_2_28_x86_64.whl"
        with zipfile.ZipFile(out_dir / wheel_name) as zf:
            wheel_text = zf.read("demo-0.0.0.dist-info/WHEEL").decode()
        assert "Tag: cp311-abi3-manylinux_2_28_x86_64" in wheel_text
        assert (root / "demo" / "demo.abi3.so").is_file()


class TestAbi3Cli:
    """CLI flags and config for ABI3."""

    def test_wheel_all_dry_run_picks_one_abi3_wheel_per_platform(
        self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        root = tmp_path / "project"
        write_project(root)
        monkeypatch.chdir(root)

        result = CliRunner().invoke(
            wheel_all,
            [
                "--python-version",
                "3.11",
                "--python-version",
                "3.13",
                "--no-fetch",
                "--dry-run",
                "--abi3",
            ],
        )

        assert result.exit_code == 0, result.output
        assert "Total: 4 wheels" in result.output
        assert "3.11" in result.output
        assert "3.13" not in result.output

    def test_wheel_all_dry_run_abi3_defaults_to_311(
        self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        root = tmp_path / "project"
        write_project(root)
        monkeypatch.chdir(root)

        result = CliRunner().invoke(
            wheel_all,
            ["--no-fetch", "--dry-run", "--abi3"],
        )

        assert result.exit_code == 0, result.output
        assert "Total: 4 wheels" in result.output
        assert "3.11" in result.output

    def test_wheel_passes_resolved_abi3_settings(
        self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        root = tmp_path / "project"
        write_project(root, 'abi3 = true\npython-version = "3.12"\n')
        captured: dict[str, object] = {}

        def fake_build_wheel(**kwargs: object) -> Path:
            captured.update(kwargs)
            return root / "demo-0.0.0.whl"

        monkeypatch.setattr("alloconda.cli_wheel.build_wheel", fake_build_wheel)

        result = CliRunner().invoke(wheel_cmd, ["--project-dir", str(root)])

        assert result.exit_code == 0, result.output
        assert captured["abi3"] is True
        assert captured["abi3_version"] == "3.12"

    def test_wheel_rejects_invalid_abi3_version_cleanly(
        self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        root = tmp_path / "project"
        write_project(root, 'abi3 = "bogus"\n')

        def fake_build_wheel(**_kwargs: object) -> Path:
            raise AssertionError("build_wheel should not be called")

        monkeypatch.setattr("alloconda.cli_wheel.build_wheel", fake_build_wheel)

        result = CliRunner().invoke(wheel_cmd, ["--project-dir", str(root)])

        assert result.exit_code == 1
        assert "Invalid Python version" in result.output
        assert "Traceback" not in result.output

    def test_build_passes_abi3_config(
        self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        root = tmp_path / "project"
        write_project(root, 'abi3 = "3.12"\n')
        captured: dict[str, object] = {}

        def fake_build_extension(**kwargs: object) -> Path:
            captured.update(kwargs)
            return root / "dummy"

        monkeypatch.setattr("alloconda.cli_build.build_extension", fake_build_extension)
        monkeypatch.chdir(root)

        result = CliRunner().invoke(build_cmd, [])

        assert result.exit_code == 0, result.output
        assert captured["abi3"] is True
        assert captured["abi3_version"] == "3.12"

    def test_build_flag_overrides_abi3_version(
        self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        root = tmp_path / "project"
        write_project(root)
        captured: dict[str, object] = {}

        def fake_build_extension(**kwargs: object) -> Path:
            captured.update(kwargs)
            return root / "dummy"

        monkeypatch.setattr("alloconda.cli_build.build_extension", fake_build_extension)
        monkeypatch.chdir(root)

        result = CliRunner().invoke(build_cmd, ["--abi3", "--abi3-version", "3.13"])

        assert result.exit_code == 0, result.output
        assert captured["abi3"] is True
        assert captured["abi3_version"] == "3.13"

    def test_develop_passes_abi3_config_settings(
        self, monkeypatch: pytest.MonkeyPatch, tmp_path: Path
    ) -> None:
        root = tmp_path / "project"
        write_project(root)
        captured: dict[str, list[str]] = {}

        def fake_run(cmd: list[str], **_kwargs: object) -> None:
            captured["cmd"] = cmd

        monkeypatch.setattr("alloconda.cli_develop.subprocess.run", fake_run)
        monkeypatch.setattr(
            "alloconda.cli_develop._resolve_uv_python", lambda _root: "/usr/bin/python"
        )
        monkeypatch.chdir(root)

        result = CliRunner().invoke(
            develop_cmd, ["--uv", "--abi3", "--abi3-version", "3.12"]
        )

        assert result.exit_code == 0, result.output
        cmd = captured["cmd"]
        assert "--config-settings" not in cmd
        data = tomllib.loads((root / "pyproject.toml").read_text())
        settings = data["tool"]["uv"]["config-settings-package"]["demo"]
        assert settings["debug"] == "true"
        assert settings["abi3"] == "true"
        assert settings["abi3-version"] == "3.12"
