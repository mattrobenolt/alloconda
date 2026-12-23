"""Tests for generated Python stub installation and packaging."""

from __future__ import annotations

import zipfile
from pathlib import Path

from alloconda.cli_helpers import (
    GENERATED_STUB_MARKER,
    ProjectMetadata,
    build_extension,
    copy_generated_stub,
    find_generated_stub,
    is_generated_stub,
)
from alloconda.wheel_builder import WheelOptions, assemble_wheel, build_wheel

GENERATED_STUB = (
    f"{GENERATED_STUB_MARKER}. Do not edit.\n\ndef demo(x: int) -> int: ...\n"
)


def write_package(root: Path, module_name: str = "_demo") -> Path:
    package_dir = root / module_name.removeprefix("_")
    package_dir.mkdir(parents=True)
    (package_dir / "__init__.py").write_text("")
    return package_dir


class TestStubHelpers:
    def test_find_generated_stub_next_to_library(self, tmp_path: Path) -> None:
        lib_path = tmp_path / "libdemo.so"
        lib_path.write_bytes(b"lib")
        assert find_generated_stub(lib_path, "demo") is None

        stub_path = tmp_path / "demo.pyi"
        stub_path.write_text(GENERATED_STUB)

        assert find_generated_stub(lib_path, "demo") == stub_path
        assert find_generated_stub(lib_path, "other") is None

    def test_copy_generated_stub_installs_stub_and_py_typed(
        self, tmp_path: Path
    ) -> None:
        source = tmp_path / "out" / "_demo.pyi"
        source.parent.mkdir()
        source.write_text(GENERATED_STUB)
        package_dir = tmp_path / "pkg"
        package_dir.mkdir()

        destination = copy_generated_stub(source, package_dir, "_demo")

        assert destination == package_dir / "_demo.pyi"
        assert destination is not None
        assert destination.read_text() == GENERATED_STUB
        assert (package_dir / "py.typed").is_file()
        assert is_generated_stub(destination)

    def test_copy_preserves_handwritten_stub(self, tmp_path: Path) -> None:
        source = tmp_path / "out" / "_demo.pyi"
        source.parent.mkdir()
        source.write_text(GENERATED_STUB)
        package_dir = tmp_path / "pkg"
        package_dir.mkdir()
        destination = package_dir / "_demo.pyi"
        destination.write_text("# handwritten\n")

        assert copy_generated_stub(source, package_dir, "_demo") is None
        assert destination.read_text() == "# handwritten\n"
        assert not (package_dir / "py.typed").exists()
        assert not is_generated_stub(destination)

    def test_copy_refreshes_generated_stub(self, tmp_path: Path) -> None:
        source = tmp_path / "out" / "_demo.pyi"
        source.parent.mkdir()
        source.write_text(GENERATED_STUB)
        package_dir = tmp_path / "pkg"
        package_dir.mkdir()
        destination = package_dir / "_demo.pyi"
        destination.write_text(f"{GENERATED_STUB_MARKER}\nstale\n")

        result = copy_generated_stub(source, package_dir, "_demo")

        assert result == destination
        assert destination.read_text() == GENERATED_STUB
        assert (package_dir / "py.typed").is_file()

    def test_force_overwrites_handwritten_stub(self, tmp_path: Path) -> None:
        source = tmp_path / "out" / "_demo.pyi"
        source.parent.mkdir()
        source.write_text(GENERATED_STUB)
        package_dir = tmp_path / "pkg"
        package_dir.mkdir()
        destination = package_dir / "_demo.pyi"
        destination.write_text("# handwritten\n")

        result = copy_generated_stub(source, package_dir, "_demo", force=True)

        assert result == destination
        assert destination.read_text() == GENERATED_STUB


class TestBuildExtensionStubCopy:
    def _build(
        self,
        project_root: Path,
        *,
        module_name: str = "_demo",
        package_dir: Path | None = None,
    ) -> Path:
        return build_extension(
            release=False,
            optimize="debug",
            module_name=module_name,
            lib_path=project_root
            / "zig-out"
            / "lib"
            / f"lib{module_name.removeprefix('_')}.so",
            package_dir=package_dir or project_root / "demo",
            ext_suffix=".so",
            zig_target=None,
            python_include=None,
            build_step=None,
            no_init=True,
            force_init=False,
            skip_build=True,
            workdir=project_root,
        )

    def test_build_copies_generated_stub_and_py_typed(self, tmp_path: Path) -> None:
        project_root = tmp_path / "project"
        package_dir = write_package(project_root)
        lib_dir = project_root / "zig-out" / "lib"
        lib_dir.mkdir(parents=True)
        lib_path = lib_dir / "libdemo.so"
        lib_path.write_bytes(b"fake library")
        (lib_dir / "_demo.pyi").write_text(GENERATED_STUB)

        destination = self._build(project_root)

        assert destination == package_dir / "_demo.so"
        assert (package_dir / "_demo.so").read_bytes() == b"fake library"
        assert (package_dir / "_demo.pyi").read_text() == GENERATED_STUB
        assert (package_dir / "py.typed").is_file()

    def test_build_preserves_handwritten_stub(self, tmp_path: Path) -> None:
        project_root = tmp_path / "project"
        package_dir = write_package(project_root)
        lib_dir = project_root / "zig-out" / "lib"
        lib_dir.mkdir(parents=True)
        lib_path = lib_dir / "libdemo.so"
        lib_path.write_bytes(b"fake library")
        (lib_dir / "_demo.pyi").write_text(GENERATED_STUB)
        (package_dir / "_demo.pyi").write_text("# handwritten stub\n")

        self._build(project_root)

        assert (package_dir / "_demo.pyi").read_text() == "# handwritten stub\n"
        assert not (package_dir / "py.typed").exists()


class TestWheelStubPackaging:
    def _assemble(
        self,
        tmp_path: Path,
        *,
        source_stub: str | None,
        generated_stub: bool = True,
    ) -> Path:
        project_root = tmp_path / "project"
        package_dir = write_package(project_root)
        if source_stub is not None:
            (package_dir / "_demo.pyi").write_text(source_stub)
        lib_path = tmp_path / "zig-out" / "lib" / "libdemo.so"
        lib_path.parent.mkdir(parents=True)
        lib_path.write_bytes(b"fake library")
        stub_source = None
        if generated_stub:
            stub_source = lib_path.parent / "_demo.pyi"
            stub_source.write_text(GENERATED_STUB)
        metadata = ProjectMetadata(
            name="demo",
            version="1.0.0",
            summary=None,
            license=None,
            classifiers=[],
            requires_python=None,
            dependencies=[],
        )
        opts = WheelOptions(
            python_tag="cp315",
            abi_tag="cp315",
            platform_tag="manylinux_2_28_x86_64",
            ext_suffix=".so",
            out_dir=tmp_path / "dist",
            no_init=True,
            force_init=False,
            include=None,
            exclude=None,
            stub_source=stub_source,
        )
        opts.out_dir.mkdir(parents=True, exist_ok=True)
        return assemble_wheel(
            lib_path=lib_path,
            module_name="_demo",
            package_dir=package_dir,
            metadata=metadata,
            opts=opts,
        )

    @staticmethod
    def _names(wheel: Path) -> set[str]:
        with zipfile.ZipFile(wheel) as archive:
            return set(archive.namelist())

    def test_wheel_includes_generated_stub_and_py_typed(self, tmp_path: Path) -> None:
        wheel = self._assemble(tmp_path, source_stub=None)

        names = self._names(wheel)
        assert "demo/_demo.pyi" in names
        assert "demo/py.typed" in names
        with zipfile.ZipFile(wheel) as archive:
            assert archive.read("demo/_demo.pyi").decode() == GENERATED_STUB

    def test_wheel_preserves_handwritten_stub(self, tmp_path: Path) -> None:
        wheel = self._assemble(tmp_path, source_stub="# handwritten\n")

        names = self._names(wheel)
        assert "demo/_demo.pyi" in names
        assert "demo/py.typed" not in names
        with zipfile.ZipFile(wheel) as archive:
            assert archive.read("demo/_demo.pyi").decode() == "# handwritten\n"

    def test_wheel_without_generated_stub_keeps_source_files(
        self, tmp_path: Path
    ) -> None:
        wheel = self._assemble(tmp_path, source_stub=None, generated_stub=False)

        names = self._names(wheel)
        assert "demo/_demo.pyi" not in names
        assert "demo/py.typed" not in names


class TestBuildWheelStubWiring:
    def test_build_wheel_resolves_generated_stub(self, tmp_path: Path) -> None:
        project_root = tmp_path / "project"
        package_dir = write_package(project_root)
        project_root.mkdir(exist_ok=True)
        (project_root / "pyproject.toml").write_text(
            '[project]\nname = "demo"\nversion = "1.0.0"\n'
        )
        lib_path = project_root / "zig-out" / "lib" / "libdemo.so"
        lib_path.parent.mkdir(parents=True)
        lib_path.write_bytes(b"fake library")
        (lib_path.parent / "_demo.pyi").write_text(GENERATED_STUB)

        wheel = build_wheel(
            release=False,
            optimize="debug",
            zig_target=None,
            lib_path=lib_path,
            module_name="_demo",
            package_dir=package_dir,
            python_version=None,
            pbs_target=None,
            python_cache=None,
            ext_suffix=".so",
            out_dir=tmp_path / "dist",
            project_dir=project_root,
            python_tag="cp315",
            abi_tag="cp315",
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
        )

        with zipfile.ZipFile(wheel) as archive:
            names = set(archive.namelist())
            assert "demo/_demo.pyi" in names
            assert "demo/py.typed" in names
            assert archive.read("demo/_demo.pyi").decode() == GENERATED_STUB
