"""Tests for the PEP 517 build backend."""

from __future__ import annotations

import csv
import io
import tarfile
import zipfile
from pathlib import Path

import pytest

from alloconda.build_backend import build_editable, build_sdist, build_wheel
from alloconda.cli_helpers import GENERATED_STUB_MARKER, read_project_metadata
from alloconda.cli_inspect import inspect_wheel
from alloconda.wheel_builder import format_metadata


def write_project(root: Path, config: str = "") -> None:
    root.mkdir()
    (root / "pyproject.toml").write_text(
        '[project]\nname = "demo"\nversion = "0.0.0"\n[tool.alloconda]\n' + config
    )


def patch_wheel_builder(monkeypatch: pytest.MonkeyPatch, captured: dict[str, object]):
    def fake_build_wheel_impl(**kwargs: object) -> Path:
        captured.update(kwargs)
        out_dir = kwargs["out_dir"]
        assert isinstance(out_dir, Path)
        out_dir.mkdir(parents=True, exist_ok=True)
        return out_dir / "demo-0.0.0.whl"

    monkeypatch.setattr(
        "alloconda.build_backend.build_wheel_impl", fake_build_wheel_impl
    )


def test_build_wheel_passes_single_element_list_as_string(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'python-version = ["3.13"]\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    filename = build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    assert filename == "demo-0.0.0.whl"
    assert captured["python_version"] == "3.13"
    assert isinstance(captured["python_version"], str)


def test_build_wheel_passes_string_python_version(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'python-version = "3.13"\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    assert captured["python_version"] == "3.13"


def test_build_wheel_normalizes_config_settings_python_version_list(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root)
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(
        str(tmp_path / "dist"),
        {"project-dir": str(root), "python-version": ["3.14"]},
    )

    assert captured["python_version"] == "3.14"


@pytest.mark.parametrize(
    "config_value",
    ['["3.11", "3.12"]', "[3.13]"],
)
def test_build_wheel_rejects_invalid_python_version_list(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path, config_value: str
) -> None:
    root = tmp_path / "project"
    write_project(root, f"python-version = {config_value}\n")
    called = False

    def fake_build_wheel_impl(**_kwargs: object) -> Path:
        nonlocal called
        called = True
        raise AssertionError("build_wheel_impl should not be called")

    monkeypatch.setattr(
        "alloconda.build_backend.build_wheel_impl", fake_build_wheel_impl
    )

    with pytest.raises(ValueError) as exc_info:
        build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    message = str(exc_info.value)
    assert "python-version" in message
    assert "--python-version" in message
    assert "wheel-all" in message
    assert not called


@pytest.mark.parametrize(
    ("config_value", "expected"),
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
def test_build_wheel_normalizes_optimize_mode(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    config_value: str,
    expected: str,
) -> None:
    root = tmp_path / "project"
    write_project(root, f'optimize = "{config_value}"\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    assert captured["release"] is True
    assert captured["optimize"] == expected


def test_build_wheel_config_setting_optimize_overrides_config(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'optimize = "ReleaseFast"\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(
        str(tmp_path / "dist"),
        {"project-dir": str(root), "optimize": "small"},
    )

    assert captured["optimize"] == "small"


def test_build_wheel_debug_overrides_optimize(
    monkeypatch: pytest.MonkeyPatch, tmp_path: Path
) -> None:
    root = tmp_path / "project"
    write_project(root, 'optimize = "fast"\n')
    captured: dict[str, object] = {}
    patch_wheel_builder(monkeypatch, captured)

    build_wheel(
        str(tmp_path / "dist"),
        {"project-dir": str(root), "debug": "true"},
    )

    assert captured["release"] is False
    assert captured["optimize"] == "debug"


@pytest.mark.parametrize("config_value", ["Release", "releasefast", "bogus"])
def test_build_wheel_rejects_invalid_optimize_mode(
    monkeypatch: pytest.MonkeyPatch,
    tmp_path: Path,
    config_value: str,
) -> None:
    root = tmp_path / "project"
    write_project(root, f'optimize = "{config_value}"\n')
    called = False

    def fake_build_wheel_impl(**_kwargs: object) -> Path:
        nonlocal called
        called = True
        raise AssertionError("build_wheel_impl should not be called")

    monkeypatch.setattr(
        "alloconda.build_backend.build_wheel_impl", fake_build_wheel_impl
    )

    with pytest.raises(ValueError) as exc_info:
        build_wheel(str(tmp_path / "dist"), {"project-dir": str(root)})

    message = str(exc_info.value)
    assert "Unsupported optimize mode" in message
    assert "Use one of: debug, safe, fast, small" in message
    assert not called


def test_build_sdist_excludes_direnv_and_envrc(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_project(root, 'python-version = ["3.13"]\n')
    (root / "README.md").write_text("# Demo\n")
    (root / "src" / "demo").mkdir(parents=True)
    (root / "src" / "demo" / "__init__.py").write_text('"""Demo."""\n')

    outside = tmp_path / "outside.txt"
    outside.write_text("outside the tree\n")
    (root / ".envrc").write_text("use flake\n")
    (root / ".direnv").mkdir()
    (root / ".direnv" / "direnv.toml").write_text("[global]\n")
    escape = root / ".direnv" / "escape"
    escape.symlink_to(outside)
    assert escape.is_symlink()
    assert Path(escape.readlink()).is_absolute()
    assert not escape.readlink().is_relative_to(root)

    sdist_dir = tmp_path / "dist"
    sdist_dir.mkdir()

    archive_name = build_sdist(str(sdist_dir), {"project-dir": str(root)})

    with tarfile.open(sdist_dir / archive_name, "r:gz") as tf:
        members = tf.getmembers()
        names = [member.name for member in members]

    prefix = "demo-0.0.0"
    assert f"{prefix}/pyproject.toml" in names
    assert f"{prefix}/README.md" in names
    assert f"{prefix}/src/demo/__init__.py" in names
    assert not any(name.startswith(f"{prefix}/.direnv") for name in names)
    assert f"{prefix}/.envrc" not in names
    assert not any(member.issym() for member in members)
    assert not any("outside" in name for name in names)


def write_sdist_project(root: Path, config: str = "") -> None:
    root.mkdir()
    (root / "pyproject.toml").write_text(
        "[project]\n"
        'name = "demo"\n'
        'version = "1.2.3"\n'
        'description = "Demo project"\n'
        'readme = "README.md"\n'
        'license = "MIT"\n'
        'license-files = ["LICENSE", "licenses/LICENSE.MIT"]\n'
        'requires-python = ">=3.14"\n'
        'keywords = ["zig", "python"]\n'
        'authors = [{name = "Alice", email = "alice@example.com"}]\n'
        'dependencies = ["click>=8"]\n'
        "[project.urls]\n"
        'Homepage = "https://example.com"\n'
        "[tool.alloconda]\n"
        'package-dir = "python/demo"\n' + config
    )
    files = {
        "README.md": "# Demo\n\nProject body.\n",
        "LICENSE": "MIT\n",
        "licenses/LICENSE.MIT": "mit\n",
        "build.zig": "// build\n",
        "build.zig.zon": ".{}\n",
        "src/root.zig": "// root\n",
        "python/demo/__init__.py": '"""Demo."""\n',
    }
    for relative, content in files.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)


def test_build_sdist_creates_output_dir_and_pkg_info(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_sdist_project(root)
    sdist_dir = tmp_path / "missing" / "sdist"

    archive_name = build_sdist(str(sdist_dir), {"project-dir": str(root)})

    assert archive_name == "demo-1.2.3.tar.gz"
    archive_path = sdist_dir / archive_name
    assert archive_path.is_file()
    with tarfile.open(archive_path, "r:gz") as tf:
        pkg_info_file = tf.extractfile("demo-1.2.3/PKG-INFO")
        assert pkg_info_file is not None
        pkg_info = pkg_info_file.read().decode()
        names = set(tf.getnames())

    metadata = read_project_metadata(root, None)
    assert pkg_info == format_metadata(metadata)
    assert pkg_info.startswith("Metadata-Version: 2.4\n")
    assert "Name: demo\n" in pkg_info
    assert "Version: 1.2.3\n" in pkg_info
    assert "Author-email: Alice <alice@example.com>\n" in pkg_info
    assert "Keywords: zig,python\n" in pkg_info
    assert "License-Expression: MIT\n" in pkg_info
    assert "License-File: LICENSE\n" in pkg_info
    assert "License-File: licenses/LICENSE.MIT\n" in pkg_info
    assert "Requires-Dist: click>=8\n" in pkg_info
    assert "Project-URL: Homepage, https://example.com\n" in pkg_info
    assert pkg_info.endswith("# Demo\n\nProject body.\n")
    prefix = "demo-1.2.3"
    for expected in (
        "PKG-INFO",
        "pyproject.toml",
        "README.md",
        "LICENSE",
        "licenses/LICENSE.MIT",
        "build.zig",
        "build.zig.zon",
        "src/root.zig",
        "python/demo/__init__.py",
    ):
        assert f"{prefix}/{expected}" in names


def test_build_sdist_excludes_generated_and_cache_artifacts(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_sdist_project(root)
    generated = {
        ".git/HEAD": "ref",
        ".hg/store": "x",
        ".svn/entries": "x",
        ".zig-cache/cache": "x",
        "zig-out/lib/libdemo.so": "x",
        "zig-pkg/pkg.zig": "x",
        ".venv/bin/python": "x",
        "venv/bin/python": "x",
        ".virtualenv/bin/python": "x",
        ".direnv/direnv.toml": "x",
        ".envrc": "use flake",
        "dist/old.tar.gz": "x",
        "build/generated.txt": "x",
        "wheels/old.whl": "x",
        ".wheeltest/state": "x",
        "__pycache__/mod.pyc": "x",
        "python/demo/__pycache__/mod.pyc": "x",
        "python/demo/mod.pyc": "x",
        ".pytest_cache/state": "x",
        ".ruff_cache/state": "x",
        ".mypy_cache/state": "x",
        ".tox/state": "x",
        ".nox/state": "x",
        "demo.egg-info/PKG-INFO": "x",
        ".DS_Store": "x",
    }
    for relative, content in generated.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    outside = tmp_path / "outside.txt"
    outside.write_text("outside\n")
    (root / "link-to-outside").symlink_to(outside)
    (root / "link-dir").symlink_to(tmp_path)

    sdist_dir = tmp_path / "dist"
    archive_name = build_sdist(str(sdist_dir), {"project-dir": str(root)})

    with tarfile.open(sdist_dir / archive_name, "r:gz") as tf:
        members = tf.getmembers()
    names = [member.name for member in members]
    prefix = "demo-1.2.3"
    assert f"{prefix}/pyproject.toml" in names
    assert f"{prefix}/PKG-INFO" in names
    for relative in generated:
        assert not any(
            name == f"{prefix}/{relative}" or name.startswith(f"{prefix}/{relative}/")
            for name in names
        ), relative
    assert not any("link-to-outside" in name for name in names)
    assert not any("link-dir" in name for name in names)
    assert not any("outside" in name for name in names)
    assert not any(member.issym() or member.islnk() for member in members)
    assert all(name.startswith(f"{prefix}/") for name in names)


def test_build_sdist_skips_built_artifacts_like_clean_tree(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_sdist_project(root)
    source_files = {
        "python/demo/helpers.py": "VALUE = 1\n",
        "python/demo/handwritten.pyi": "# Hand-written stub.\nVALUE: int\n",
        "python/demo/subpkg/__init__.py": "",
        "python/demo/subpkg/custom.pyi": "# Hand-written nested stub.\n",
        "python/demo/manual/__init__.py": "",
        "python/demo/manual/py.typed": "",
        "python/demo/manual/stub.pyi": "# Manual stub.\n",
        "python/demo/namespace/helper.py": "NAMESPACE = True\n",
    }
    for relative, content in source_files.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)

    clean_dir = tmp_path / "clean-dist"
    clean_name = build_sdist(str(clean_dir), {"project-dir": str(root)})
    with tarfile.open(clean_dir / clean_name, "r:gz") as tf:
        clean_names = set(tf.getnames())

    generated_stub = f"{GENERATED_STUB_MARKER}. Do not edit.\n\nvalue: int\n"
    built_artifacts: dict[str, str | bytes] = {
        "python/demo/_demo.cpython-315-aarch64-linux-gnu.so": b"\x7fELF",
        "python/demo/_demo.dylib": b"dylib",
        "python/demo/_demo.pyi": generated_stub,
        "python/demo/py.typed": "",
        "python/demo/subpkg/_sub.cpython-315-x86_64-linux-gnu.so": b"\x7fELF",
        "python/demo/subpkg/_sub.pyi": generated_stub,
        "python/demo/subpkg/py.typed": "",
        "python/demo/namespace/_ns.cpython-315-aarch64-linux-gnu.so": b"\x7fELF",
        "uv.lock": "version = 1\n",
    }
    for relative, content in built_artifacts.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            path.write_bytes(content)
        else:
            path.write_text(content)

    built_dir = tmp_path / "built-dist"
    built_name = build_sdist(str(built_dir), {"project-dir": str(root)})
    with tarfile.open(built_dir / built_name, "r:gz") as tf:
        built_names = set(tf.getnames())

    prefix = "demo-1.2.3"
    for relative in built_artifacts:
        assert f"{prefix}/{relative}" not in built_names, relative
    for relative in source_files:
        assert f"{prefix}/{relative}" in built_names, relative
    assert built_names == clean_names
    assert f"{prefix}/python/demo/manual/py.typed" in built_names


def test_build_sdist_honors_config_settings_and_tool_config(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_sdist_project(
        root,
        'include = ["*.pyi"]\nexclude = ["tests/*", "configured.txt"]\n',
    )
    extras = {
        "stubs/demo.pyi": "class Demo: ...\n",
        "tests/test_demo.py": "def test(): pass\n",
        "configured.txt": "configured\n",
        "override.txt": "override\n",
        "unmatched.txt": "unmatched\n",
    }
    for relative, content in extras.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content)
    sdist_dir = tmp_path / "dist"

    archive_name = build_sdist(str(sdist_dir), {"project-dir": str(root)})

    with tarfile.open(sdist_dir / archive_name, "r:gz") as tf:
        names = set(tf.getnames())
    prefix = "demo-1.2.3"
    assert f"{prefix}/stubs/demo.pyi" in names
    assert f"{prefix}/tests/test_demo.py" not in names
    assert f"{prefix}/configured.txt" not in names
    assert f"{prefix}/unmatched.txt" not in names
    assert f"{prefix}/python/demo/__init__.py" in names
    assert f"{prefix}/src/root.zig" in names
    assert f"{prefix}/pyproject.toml" in names

    override_dir = tmp_path / "override-dist"
    override_name = build_sdist(
        str(override_dir),
        {
            "project-dir": str(root),
            "include": ["override.txt"],
            "exclude": ["override.txt"],
        },
    )
    with tarfile.open(override_dir / override_name, "r:gz") as tf:
        override_names = set(tf.getnames())
    assert f"{prefix}/override.txt" not in override_names
    assert f"{prefix}/stubs/demo.pyi" not in override_names
    assert f"{prefix}/python/demo/__init__.py" in override_names
    assert f"{prefix}/pyproject.toml" in override_names


def test_build_sdist_requires_pyproject(tmp_path: Path) -> None:
    empty = tmp_path / "empty"
    empty.mkdir()

    with pytest.raises(ValueError, match="pyproject.toml not found"):
        build_sdist(str(tmp_path / "dist"), {"project-dir": str(empty)})


def test_build_sdist_rejects_non_directory_output(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_sdist_project(root)
    blocked = tmp_path / "blocked"
    blocked.write_text("not a directory\n")

    with pytest.raises(ValueError, match="Could not create sdist output directory"):
        build_sdist(str(blocked), {"project-dir": str(root)})


def test_build_wheel_from_extracted_sdist(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_sdist_project(root)
    sdist_dir = tmp_path / "sdist"
    archive_name = build_sdist(str(sdist_dir), {"project-dir": str(root)})

    extract_dir = tmp_path / "extract"
    extract_dir.mkdir()
    with tarfile.open(sdist_dir / archive_name, "r:gz") as tf:
        tf.extractall(extract_dir, filter="data")
    extracted = extract_dir / "demo-1.2.3"
    assert (extracted / "PKG-INFO").is_file()

    lib_path = tmp_path / "libdemo.bin"
    lib_path.write_bytes(b"fake library")
    wheel_dir = tmp_path / "wheel"
    wheel_name = build_wheel(
        str(wheel_dir),
        {
            "project-dir": str(extracted),
            "package-dir": str(extracted / "python" / "demo"),
            "lib": str(lib_path),
            "module-name": "demo",
            "skip-build": "true",
            "no-init": "true",
        },
    )

    assert wheel_name.endswith(".whl")
    dist_info = "demo-1.2.3.dist-info"
    with zipfile.ZipFile(wheel_dir / wheel_name) as zf:
        names = set(zf.namelist())
        wheel_metadata = zf.read(f"{dist_info}/METADATA").decode()
        record = zf.read(f"{dist_info}/RECORD").decode()
    assert "demo/__init__.py" in names
    assert any(
        name.startswith("demo/demo") and name.endswith((".so", ".dylib"))
        for name in names
    )
    assert f"{dist_info}/licenses/LICENSE" in names
    assert f"{dist_info}/licenses/licenses/LICENSE.MIT" in names
    assert wheel_metadata == (extracted / "PKG-INFO").read_text()
    assert f"{dist_info}/licenses/LICENSE," in record
    assert f"{dist_info}/RECORD,,\n" in record


def assert_record_lists_itself(wheel_path: Path, dist_info: str) -> None:
    record_name = f"{dist_info}/RECORD"
    with zipfile.ZipFile(wheel_path) as zf:
        record_text = zf.read(record_name).decode()
        archive_files = {
            name for name in zf.namelist() if not name.endswith("/")
        }

    rows = list(csv.reader(io.StringIO(record_text)))
    paths = [row[0] for row in rows]
    assert paths == sorted(paths)
    assert set(paths) == archive_files
    assert paths.count(record_name) == 1
    assert [row for row in rows if row[0] == record_name] == [
        [record_name, "", ""]
    ]


def test_build_wheel_record_includes_self_entry(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_sdist_project(root)
    lib_path = tmp_path / "libdemo.so"
    lib_path.write_bytes(b"fake library")
    wheel_dir = tmp_path / "wheel"

    wheel_name = build_wheel(
        str(wheel_dir),
        {
            "project-dir": str(root),
            "package-dir": str(root / "python" / "demo"),
            "lib": str(lib_path),
            "module-name": "demo",
            "skip-build": "true",
            "no-init": "true",
            "python-tag": "cp315",
            "abi-tag": "cp315",
            "platform-tag": "manylinux_2_28_x86_64",
            "ext-suffix": ".so",
        },
    )

    wheel_path = wheel_dir / wheel_name
    assert_record_lists_itself(wheel_path, "demo-1.2.3.dist-info")
    assert inspect_wheel(wheel_path, verify=True)["valid"] is True


def test_build_editable_record_includes_self_entry(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_sdist_project(root)
    lib_path = tmp_path / "libdemo.so"
    lib_path.write_bytes(b"fake library")
    wheel_dir = tmp_path / "wheel"
    wheel_dir.mkdir()

    wheel_name = build_editable(
        str(wheel_dir),
        {
            "project-dir": str(root),
            "package-dir": str(root / "python" / "demo"),
            "lib": str(lib_path),
            "module-name": "demo",
            "skip-build": "true",
            "no-init": "true",
            "python-tag": "cp315",
            "abi-tag": "cp315",
            "platform-tag": "manylinux_2_28_x86_64",
            "ext-suffix": ".so",
        },
    )

    assert wheel_name == "demo-1.2.3-cp315-cp315-manylinux_2_28_x86_64.whl"
    assert_record_lists_itself(wheel_dir / wheel_name, "demo-1.2.3.dist-info")


def test_build_sdist_from_extracted_sdist_has_single_pkg_info(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_sdist_project(root)
    first_dir = tmp_path / "first"
    first_name = build_sdist(str(first_dir), {"project-dir": str(root)})
    extract_dir = tmp_path / "extract"
    extract_dir.mkdir()
    with tarfile.open(first_dir / first_name, "r:gz") as tf:
        tf.extractall(extract_dir, filter="data")
    extracted = extract_dir / "demo-1.2.3"

    second_dir = tmp_path / "second"
    second_name = build_sdist(str(second_dir), {"project-dir": str(extracted)})

    with tarfile.open(second_dir / second_name, "r:gz") as tf:
        names = tf.getnames()
    assert names.count("demo-1.2.3/PKG-INFO") == 1
