"""Shared source distribution builder for the CLI and PEP 517 backend."""

from __future__ import annotations

import io
import os
import tarfile
import tomllib
from pathlib import Path
from typing import Any

import click

from .cli_helpers import (
    is_generated_stub,
    matches_any,
    normalize_dist_name,
    read_project_metadata,
    resolve_license_file,
    resolve_package_dir,
)
from .wheel_builder import format_metadata

# Directory/file names that hold generated artifacts, VCS metadata, or local
# environment state and must never be shipped in an sdist.
_IGNORED_PARTS = frozenset(
    {
        ".git",
        ".hg",
        ".svn",
        ".zig-cache",
        "zig-out",
        "zig-pkg",
        ".venv",
        "venv",
        ".virtualenv",
        ".direnv",
        ".envrc",
        "dist",
        "build",
        "wheels",
        ".wheeltest",
        "__pycache__",
        ".pytest_cache",
        ".ruff_cache",
        ".mypy_cache",
        ".tox",
        ".nox",
        ".cache",
        ".hypothesis",
    }
)
_IGNORED_FILE_NAMES = frozenset({".envrc", ".DS_Store", ".coverage", "uv.lock"})
_IGNORED_DIR_SUFFIXES = (".egg-info", ".dist-info")
_IGNORED_FILE_SUFFIXES = (".pyc", ".pyo", ".so", ".dylib", ".pyd")
_ROOT_REQUIRED_PREFIXES = ("LICENSE", "LICENCE", "COPYING", "NOTICE", "README")


def build_sdist(
    *,
    out_dir: Path,
    project_dir: Path | None = None,
    package_dir: Path | None = None,
    include: list[str] | None = None,
    exclude: list[str] | None = None,
) -> Path:
    """Build a gzipped source distribution and return its path.

    The archive root is ``<normalized-name>-<version>/`` and contains a
    ``PKG-INFO`` file formatted from the same Core Metadata as wheel
    ``METADATA``, plus the project's metadata files, source trees, README, and
    license files. Generated/cache/VCS directories and symlinks are skipped.
    """
    root = (project_dir or Path.cwd()).resolve()
    if not root.is_dir():
        raise ValueError(f"Project directory not found: {root}")
    pyproject = root / "pyproject.toml"
    if not pyproject.is_file():
        raise ValueError(f"pyproject.toml not found in project directory: {root}")

    out_dir = Path(out_dir)
    try:
        out_dir.mkdir(parents=True, exist_ok=True)
    except OSError as exc:
        raise ValueError(
            f"Could not create sdist output directory {out_dir}: {exc}"
        ) from exc
    if not out_dir.is_dir():
        raise ValueError(f"Sdist output path is not a directory: {out_dir}")

    metadata = read_project_metadata(root, None)
    project_table = _read_project_table(root)
    dist_name = normalize_dist_name(metadata.name)
    version = metadata.version
    prefix = f"{dist_name}-{version}"
    archive_path = out_dir / f"{prefix}.tar.gz"

    skip_prefixes, archive_rel = _output_exclusions(root, out_dir, archive_path)
    project_files = _iter_project_files(root)
    required = {"pyproject.toml"}
    for name in ("build.zig", "build.zig.zon"):
        if (root / name).is_file() and not (root / name).is_symlink():
            required.add(name)
    required.update(_declared_metadata_files(root, project_table))
    for rel, _path in project_files:
        if _is_conventional_root_file(rel):
            required.add(rel)

    source_roots = _resolve_source_roots(root, package_dir)
    license_files = metadata.license_files or []
    license_file_set = set(license_files)
    generated_stub_rels = {
        rel
        for rel, path in project_files
        if path.suffix == ".pyi" and is_generated_stub(path)
    }
    generated_stub_dirs = {
        path.parent for rel, path in project_files if rel in generated_stub_rels
    }

    selected: dict[str, Path] = {}
    for rel, path in project_files:
        if _is_skipped_output(rel, skip_prefixes, archive_rel):
            continue
        if rel == "PKG-INFO":
            # Always regenerate the sdist root metadata instead of archiving a
            # stale copy from an extracted sdist.
            continue
        if rel in generated_stub_rels:
            # Stubs written by alloconda are build artifacts; they are
            # regenerated from the Zig sources when building a wheel.
            continue
        if path.name == "py.typed" and path.parent in generated_stub_dirs:
            # py.typed was installed alongside a generated stub by the build;
            # preserve user-authored py.typed markers in packages that do not
            # have generated stubs.
            continue
        if rel in license_file_set:
            # Added separately through resolve_license_file so ignored/hidden
            # license paths and symlinks inside the tree are handled safely.
            continue
        if rel in required:
            selected[rel] = path
            continue
        if _is_under_any(rel, source_roots):
            if exclude and matches_any(rel, exclude):
                continue
            selected[rel] = path
            continue
        if include and not matches_any(rel, include):
            continue
        if exclude and matches_any(rel, exclude):
            continue
        selected[rel] = path

    try:
        with tarfile.open(archive_path, "w:gz") as tf:
            pkg_info = format_metadata(metadata).encode("utf-8")
            info = tarfile.TarInfo(f"{prefix}/PKG-INFO")
            info.size = len(pkg_info)
            info.mode = 0o644
            info.mtime = 0
            tf.addfile(info, io.BytesIO(pkg_info))

            for rel in sorted(license_files):
                source = resolve_license_file(root, rel)
                tf.add(source, arcname=f"{prefix}/{rel}", recursive=False)

            for rel in sorted(selected):
                tf.add(selected[rel], arcname=f"{prefix}/{rel}", recursive=False)
    except tarfile.TarError as exc:
        raise ValueError(
            f"Could not write source distribution {archive_path}: {exc}"
        ) from exc

    return archive_path


def _read_project_table(root: Path) -> dict[str, Any]:
    pyproject = root / "pyproject.toml"
    try:
        data = tomllib.loads(pyproject.read_text(encoding="utf-8"))
    except (OSError, ValueError) as exc:
        raise ValueError(f"Could not read {pyproject}: {exc}") from exc
    project = data.get("project", {})
    return project if isinstance(project, dict) else {}


def _declared_metadata_files(root: Path, project: dict[str, Any]) -> set[str]:
    files: set[str] = set()
    readme = project.get("readme")
    if isinstance(readme, str):
        rel = _canonical_file(root, readme)
        if rel is not None:
            files.add(rel)
    elif isinstance(readme, dict):
        rel = _canonical_file(root, readme.get("file"))
        if rel is not None:
            files.add(rel)
    license_value = project.get("license")
    if isinstance(license_value, dict):
        rel = _canonical_file(root, license_value.get("file"))
        if rel is not None:
            files.add(rel)
    return files


def _canonical_file(root: Path, value: object) -> str | None:
    if not isinstance(value, str) or not value:
        return None
    try:
        resolved = (root / value).resolve(strict=True)
        relative = resolved.relative_to(root)
    except OSError, RuntimeError, ValueError:
        return None
    if not resolved.is_file():
        return None
    return relative.as_posix()


def _resolve_source_roots(root: Path, package_dir: Path | None) -> set[str]:
    roots: set[str] = set()
    src = root / "src"
    if src.is_dir() and not src.is_symlink():
        roots.add("src")

    candidate: Path | None
    if package_dir is not None:
        package_path = Path(package_dir)
        if not package_path.is_absolute():
            package_path = root / package_path
        candidate = package_path
    else:
        try:
            candidate = resolve_package_dir(None, base_dir=root)
        except click.ClickException:
            candidate = None

    if candidate is not None:
        try:
            relative = candidate.resolve().relative_to(root)
        except OSError, RuntimeError, ValueError:
            relative = None
        if relative is not None and relative != Path("."):
            roots.add(relative.as_posix())
    return roots


def _is_conventional_root_file(rel: str) -> bool:
    if "/" in rel:
        return False
    upper = rel.upper()
    for prefix in _ROOT_REQUIRED_PREFIXES:
        if upper == prefix or upper.startswith(
            (f"{prefix}.", f"{prefix}-", f"{prefix}_")
        ):
            return True
    return False


def _is_under_any(rel: str, roots: set[str]) -> bool:
    return any(rel == root or rel.startswith(f"{root}/") for root in roots)


def _output_exclusions(
    root: Path, out_dir: Path, archive_path: Path
) -> tuple[list[str], str | None]:
    prefixes: list[str] = []
    try:
        out_relative = out_dir.resolve().relative_to(root)
    except OSError, RuntimeError, ValueError:
        out_relative = None
    if out_relative is not None and out_relative != Path("."):
        prefixes.append(out_relative.as_posix())

    try:
        archive_relative = archive_path.resolve().relative_to(root)
    except OSError, RuntimeError, ValueError:
        archive_relative = None
    archive_rel = archive_relative.as_posix() if archive_relative is not None else None
    return prefixes, archive_rel


def _is_skipped_output(
    rel: str, skip_prefixes: list[str], archive_rel: str | None
) -> bool:
    if archive_rel is not None and rel == archive_rel:
        return True
    for prefix in skip_prefixes:
        if prefix and (rel == prefix or rel.startswith(f"{prefix}/")):
            return True
    return False


def _iter_project_files(root: Path) -> list[tuple[str, Path]]:
    files: list[tuple[str, Path]] = []
    for dirpath, dirnames, filenames in os.walk(root, topdown=True, followlinks=False):
        current = Path(dirpath)
        rel_dir = current.relative_to(root)
        kept_dirs: list[str] = []
        for name in dirnames:
            rel = rel_dir / name
            child = current / name
            if _is_sdist_ignored(rel) or child.is_symlink():
                continue
            kept_dirs.append(name)
        dirnames[:] = sorted(kept_dirs)

        for name in filenames:
            path = current / name
            rel = rel_dir / name
            if path.is_symlink() or not path.is_file():
                continue
            if _is_sdist_ignored(rel):
                continue
            files.append((rel.as_posix(), path))
    files.sort(key=lambda item: item[0])
    return files


def _is_sdist_ignored(path: Path) -> bool:
    """Return True when a project-relative path is generated/VCS/cache state."""
    for part in path.parts:
        if part in _IGNORED_PARTS or part in _IGNORED_FILE_NAMES:
            return True
        if part.endswith(_IGNORED_DIR_SUFFIXES):
            return True
    return path.suffix in _IGNORED_FILE_SUFFIXES
