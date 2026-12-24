from __future__ import annotations

import importlib.metadata
import json
import os
import re
import secrets
import shutil
import subprocess
import tomllib
import zlib
from dataclasses import dataclass
from pathlib import Path
from typing import Any
from urllib.parse import quote, unquote, urlsplit, urlunsplit

import click
import tomlkit
from jinja2 import Environment, PackageLoader, StrictUndefined

from . import __version__
from . import cli_output as out
from .cli_helpers import resolve_zig_command

ALLOCONDA_REPO_URL = "https://github.com/mattrobenolt/alloconda"
DEFAULT_ALLOCONDA_URL = f"git+{ALLOCONDA_REPO_URL}#main"
ALLOCONDA_DIST_NAME = "alloconda"
PACKAGE_NAME_RE = re.compile(r"\.name\s*=\s*\.([A-Za-z_][A-Za-z0-9_]*)")
RELEASE_VERSION_RE = re.compile(r"^\d+(?:\.\d+)*(?:(?:a|b|rc)\d+)?(?:\.post\d+)?$")
ZON_VERSION = "0.0.1"
MINIMUM_ZIG_VERSION = "0.17.0"
DEFAULT_REQUIRES_PYTHON = ">=3.11"
README_FILENAME = "README.md"
TEMPLATE_ENV = Environment(
    loader=PackageLoader("alloconda", "templates"),
    autoescape=False,
    keep_trailing_newline=True,
    undefined=StrictUndefined,
)


def normalize_name(name: str) -> str:
    name = name.strip()
    name = re.sub(r"[^A-Za-z0-9_]+", "_", name)
    if not name:
        return "alloconda_module"
    if name[0].isdigit():
        name = f"_{name}"
    return name


def read_project_name(dest_dir: Path) -> str | None:
    pyproject = dest_dir / "pyproject.toml"
    if not pyproject.is_file():
        return None
    data = tomllib.loads(pyproject.read_text())
    project = data.get("project", {})
    name = project.get("name")
    return name if isinstance(name, str) else None


def is_url(value: str) -> bool:
    return value.startswith(
        (
            "git+https://",
            "git+http://",
            "https://",
            "http://",
        )
    )


def save_alloconda_dependency(
    url: str,
    dest_dir: Path,
    use_pypi_zig: bool = False,
) -> None:
    cmd = [*resolve_zig_command(use_pypi_zig), "fetch", "--save=alloconda", url]
    out.verbose_cmd(cmd)
    captured_stdout = ""
    captured_stderr = ""
    with out.spinner(
        "Fetching alloconda dependency (this may take a moment)...",
        success="Fetched alloconda dependency",
    ):
        try:
            result = subprocess.run(
                cmd,
                cwd=dest_dir,
                capture_output=True,
                text=True,
                check=False,
            )
        except OSError as exc:
            raise click.ClickException(f"zig fetch failed: {exc}") from exc
        captured_stdout = result.stdout.strip()
        captured_stderr = result.stderr.strip()
        if result.returncode != 0:
            detail = captured_stderr or captured_stdout
            message = f"zig fetch failed (exit code {result.returncode})"
            if detail:
                message = f"{message}: {detail}"
            raise click.ClickException(message)
    if captured_stdout:
        out.plain(captured_stdout)
    if captured_stderr:
        out.plain(captured_stderr, err=True)


def resolve_fingerprint(dest_dir: Path, use_pypi_zig: bool = False) -> str:
    """Return a Zig 0.17-compatible fingerprint for the project in ``dest_dir``.

    Zig 0.17 stores a fingerprint as a packed u64 containing a nonzero 32-bit
    project id and the CRC32 of the package name (see
    ``lib/compiler/Maker/Package.zig``). Compute it directly instead of running
    ``zig build`` to read the mismatch diagnostic: on a cold global cache,
    ``zig build`` compiles Zig's build runner first (~55s) even though the
    fingerprint check then fails immediately. ``use_pypi_zig`` is accepted for
    backwards compatibility but is no longer needed because Zig is not invoked.
    """
    del use_pypi_zig
    build_zon_path = dest_dir / "build.zig.zon"
    match = PACKAGE_NAME_RE.search(build_zon_path.read_text())
    if match is None:
        raise click.ClickException(
            f"Could not determine package name from {build_zon_path}"
        )
    package_name = match.group(1)
    with out.spinner(
        "Resolving project fingerprint...",
        success="Resolved project fingerprint",
    ):
        checksum = zlib.crc32(package_name.encode("utf-8")) & 0xFFFFFFFF
        project_id = secrets.randbelow(0xFFFFFFFE) + 1
        return f"0x{((checksum << 32) | project_id):x}"


def update_fingerprint(path: Path, fingerprint: str) -> None:
    text = path.read_text()
    updated = re.sub(
        r"\.fingerprint\s*=\s*0x[0-9a-fA-F]+",
        f".fingerprint = {fingerprint}",
        text,
        count=1,
    )
    path.write_text(updated)


def render_template(name: str, context: dict[str, str]) -> str:
    return TEMPLATE_ENV.get_template(name).render(**context)


@dataclass(frozen=True)
class BuildRequirement:
    """Resolved ``build-system.requires`` entry for a generated project."""

    requirement: str
    pinned_revision: str | None = None
    local_path: Path | None = None
    warning: str | None = None


@dataclass(frozen=True)
class ZigDependency:
    """Resolved ``build.zig.zon`` alloconda dependency for a scaffold."""

    url: str
    ref: str | None = None
    label: str | None = None
    warning: str | None = None


def _alloconda_requirement_name(use_zig_extra: bool) -> str:
    return "alloconda[zig]" if use_zig_extra else "alloconda"


def _read_alloconda_direct_url() -> tuple[bool, dict[str, Any] | None]:
    """Return ``(installed, direct_url)`` for the running alloconda dist.

    ``direct_url`` is ``None`` for an index (PyPI) install and a parsed PEP 610
    dictionary for a source/VCS/local install.
    """
    try:
        dist = importlib.metadata.distribution(ALLOCONDA_DIST_NAME)
    except importlib.metadata.PackageNotFoundError:
        return False, None
    except Exception:  # noqa: BLE001 - metadata backends vary
        return False, None
    if dist is None:
        return False, None
    try:
        raw = dist.read_text("direct_url.json")
    except Exception:  # noqa: BLE001 - metadata backends vary
        raw = None
    if not raw:
        return True, None
    try:
        data = json.loads(raw)
    except json.JSONDecodeError:
        return True, {}
    if not isinstance(data, dict):
        return True, {}
    return True, data


def _source_tree_dir() -> Path | None:
    package_dir = Path(__file__).resolve().parent
    if any(part in {"site-packages", "dist-packages"} for part in package_dir.parts):
        return None
    project_dir = package_dir.parent
    if (project_dir / "pyproject.toml").is_file():
        return project_dir
    if (package_dir / "pyproject.toml").is_file():
        return package_dir
    return None


def _git_package_url(repo_url: str, ref: str) -> str:
    base = repo_url.strip().rstrip("/")
    if not base.startswith("git+"):
        base = f"git+{base}"
    return f"{base}#{ref}"


def _release_tag_for_version(version: str) -> str | None:
    value = version.strip()
    if not value or not RELEASE_VERSION_RE.fullmatch(value):
        return None
    return f"v{value}"


def _fallback_zig_dependency(warning: str) -> ZigDependency:
    return ZigDependency(
        url=DEFAULT_ALLOCONDA_URL,
        ref="main",
        warning=warning,
    )


def _release_tag_at_head(git_root: Path, version: str) -> str | None:
    tags_output = _git_output(git_root, "tag", "--points-at", "HEAD")
    if not tags_output:
        return None
    tags = [line.strip() for line in tags_output.splitlines() if line.strip()]
    release_tag = _release_tag_for_version(version)
    if release_tag is not None:
        return release_tag if release_tag in tags else None
    for tag in tags:
        if tag.startswith("v") and _release_tag_for_version(tag[1:]) == tag:
            return tag
    return None


def _zig_dependency_from_local_checkout(
    source_path: Path, version: str
) -> ZigDependency:
    try:
        resolved = source_path.expanduser().resolve()
    except OSError:
        resolved = source_path
    checkout_dir = resolved if resolved.is_dir() else resolved.parent
    git_root = _find_git_root(checkout_dir)
    if git_root is None:
        return _fallback_zig_dependency(
            f"alloconda is running from a local source checkout at {resolved} "
            "without a usable git remote; build.zig.zon will fetch the main "
            "branch of alloconda, which may include unreleased changes. Pass "
            "--alloconda-path with a local checkout to pin the local source."
        )

    revision = _git_output(git_root, "rev-parse", "HEAD")
    remote = _git_output(git_root, "remote", "get-url", "origin")
    if remote is None:
        remote = _git_output(git_root, "config", "--get", "remote.origin.url")
    git_url = _normalize_git_url(remote) if remote else None
    if git_url is None or revision is None or not _valid_revision(revision):
        return _fallback_zig_dependency(
            f"alloconda is running from a local source checkout at {resolved} "
            "but its git revision or remote could not be determined; "
            "build.zig.zon will fetch the main branch of alloconda, which may "
            "include unreleased changes. Pass --alloconda-path with a local "
            "checkout to pin the local source."
        )

    revision = revision.strip()
    release_tag = _release_tag_at_head(git_root, version)
    if release_tag is not None:
        return ZigDependency(
            url=_git_package_url(git_url, release_tag),
            ref=release_tag,
            label=f"release tag {release_tag}",
        )
    if not _revision_reachable_on_origin(git_root, revision):
        return _fallback_zig_dependency(
            f"alloconda is running from a local source checkout at {resolved} "
            f"but commit {revision[:12]} is not reachable from the origin "
            "remote (it may be unpushed or local-only); build.zig.zon will "
            "fetch the main branch of alloconda, which may not match the "
            "running source. Push the commit or pass --alloconda-path with "
            "a local checkout."
        )
    return ZigDependency(
        url=_git_package_url(git_url, revision),
        ref=revision,
        label=f"source commit {revision[:12]}",
    )


def _zig_dependency_from_direct_url(
    data: dict[str, Any], version: str
) -> ZigDependency:
    vcs_info = data.get("vcs_info")
    if isinstance(vcs_info, dict):
        vcs = vcs_info.get("vcs")
        url = data.get("url")
        commit_id = vcs_info.get("commit_id")
        requested = vcs_info.get("requested_revision")
        git_url = _normalize_git_url(url) if isinstance(url, str) else None
        if vcs == "git" and git_url is not None:
            release_tag = _release_tag_for_version(version)
            requested_text = requested.strip() if isinstance(requested, str) else None
            if release_tag is not None and requested_text == release_tag:
                return ZigDependency(
                    url=_git_package_url(git_url, release_tag),
                    ref=release_tag,
                    label=f"release tag {release_tag}",
                )
            revision = (
                commit_id
                if isinstance(commit_id, str) and _valid_revision(commit_id)
                else requested
            )
            if isinstance(revision, str) and _valid_revision(revision):
                revision = revision.strip()
                label = (
                    f"source commit {revision[:12]}"
                    if revision == commit_id
                    else f"source revision {revision}"
                )
                return ZigDependency(
                    url=_git_package_url(git_url, revision),
                    ref=revision,
                    label=label,
                )
        return _fallback_zig_dependency(
            "alloconda is installed from a git source checkout but its "
            "revision or URL could not be determined; build.zig.zon will "
            "fetch the main branch of alloconda, which may include unreleased "
            "changes. Pass --alloconda-path to pin a local checkout or "
            "specific URL."
        )

    url = data.get("url")
    if isinstance(url, str) and url.startswith("file:"):
        source_path = _file_url_to_path(url)
        if source_path is not None:
            subdirectory = data.get("subdirectory")
            if isinstance(subdirectory, str) and subdirectory:
                candidate = source_path / subdirectory
                if candidate.exists():
                    source_path = candidate
            return _zig_dependency_from_local_checkout(source_path, version)
        return _fallback_zig_dependency(
            "alloconda is running from a local source checkout with an "
            "invalid file URL; build.zig.zon will fetch the main branch of "
            "alloconda, which may include unreleased changes. Pass "
            "--alloconda-path with a local checkout to pin the local source."
        )

    return _fallback_zig_dependency(
        "alloconda is installed from a direct source URL; build.zig.zon will "
        "fetch the main branch of alloconda, which may include unreleased "
        "changes. Pass --alloconda-path to pin a local checkout or specific "
        "URL."
    )


def resolve_default_alloconda_zig_dependency(
    version: str | None = None,
) -> ZigDependency:
    """Resolve the default ``build.zig.zon`` dependency for scaffolds.

    Released index installs pin the matching release tag (``v<version>``).
    Source checkouts pin an exact release tag at ``HEAD`` when present, else
    the running commit when reachable from ``origin``; unreleased or
    unpushed checkouts fall back to ``main`` with a warning.
    """
    if version is None:
        version = __version__
    installed, direct_url = _read_alloconda_direct_url()
    if installed:
        if direct_url is None:
            release_tag = _release_tag_for_version(version)
            if release_tag is not None:
                return ZigDependency(
                    url=_git_package_url(ALLOCONDA_REPO_URL, release_tag),
                    ref=release_tag,
                    label=f"release tag {release_tag}",
                )
            return _fallback_zig_dependency(
                f"alloconda version {version!r} does not map to a release tag; "
                "build.zig.zon will fetch the main branch of alloconda, which "
                "may include unreleased changes. Pass --alloconda-path to pin "
                "a local checkout or specific URL."
            )
        return _zig_dependency_from_direct_url(direct_url, version)
    source_dir = _source_tree_dir()
    if source_dir is not None:
        return _zig_dependency_from_local_checkout(source_dir, version)
    return _fallback_zig_dependency(
        "could not determine the running alloconda installation or source "
        "checkout; build.zig.zon will fetch the main branch of alloconda, "
        "which may include unreleased changes. Pass --alloconda-path to pin "
        "a local checkout or specific URL."
    )


def _normalize_git_url(value: str) -> str | None:
    text = value.strip()
    if not text:
        return None
    text = text.removeprefix("git+")
    if text.startswith("git@") and ":" in text:
        host_part, path_part = text.split(":", 1)
        host = host_part.split("@", 1)[1]
        text = f"https://{host}/{path_part.lstrip('/')}"
    elif text.startswith("ssh://"):
        parsed = urlsplit(text)
        if not parsed.hostname:
            return None
        text = f"https://{parsed.hostname}/{parsed.path.lstrip('/')}"
    parsed = urlsplit(text)
    if parsed.scheme not in {"http", "https"} or not parsed.netloc:
        return None
    path = parsed.path.rstrip("/")
    if not path.strip("/"):
        return None
    path = path.removesuffix(".git")
    return urlunsplit((parsed.scheme, parsed.netloc, path, "", ""))


def _normalize_subdirectory(value: object) -> str | None:
    if not isinstance(value, str):
        return None
    text = value.strip().replace("\\", "/").strip("/")
    if not text or text == ".":
        return None
    parts = [part for part in text.split("/") if part not in {"", "."}]
    if not parts or any(part == ".." for part in parts):
        return None
    return quote("/".join(parts), safe="/")


def _valid_revision(value: str) -> bool:
    text = value.strip()
    return bool(text) and not any(char.isspace() or char in "@#" for char in text)


def _pinned_requirement(
    name: str,
    git_url: str,
    revision: str,
    subdirectory: str | None,
) -> BuildRequirement:
    url = f"git+{git_url}@{revision}"
    if subdirectory:
        url = f"{url}#subdirectory={subdirectory}"
    return BuildRequirement(
        requirement=f"{name} @ {url}",
        pinned_revision=revision,
    )


def _source_warning(detail: str) -> str:
    return (
        f"{detail}. PyPI may be behind the running alloconda source, so the "
        "generated build-system.requires can resolve an older release."
    )


def _normalized_dist_name(name: str) -> str:
    return re.sub(r"[-_.]+", "_", name).lower()


def _resolve_local_alloconda_project(path_value: str) -> Path | None:
    """Locate the alloconda Python project inside a local ``--alloconda-path``.

    The path usually points at the repository root (the Zig package), but the
    build backend requirement is built from the Python project inside it.
    """
    try:
        candidate = Path(path_value).expanduser().resolve()
    except OSError:
        return None
    if candidate.is_file():
        candidate = candidate.parent
    if not candidate.is_dir():
        return None
    for option in (candidate, candidate / "python" / "alloconda"):
        pyproject = option / "pyproject.toml"
        if not pyproject.is_file():
            continue
        try:
            data = tomllib.loads(pyproject.read_text())
        except OSError, tomllib.TOMLDecodeError:
            continue
        project = data.get("project")
        if not isinstance(project, dict):
            continue
        project_name = project.get("name")
        if (
            isinstance(project_name, str)
            and _normalized_dist_name(project_name) == "alloconda"
        ):
            return option
    return None


def _requirement_from_local_path(project_dir: Path, name: str) -> BuildRequirement:
    resolved = project_dir.resolve()
    return BuildRequirement(
        requirement=f"{name} @ {resolved.as_uri()}",
        local_path=resolved,
    )


def _file_url_to_path(value: str) -> Path | None:
    parsed = urlsplit(value)
    if parsed.scheme != "file" or parsed.netloc not in {"", "localhost"}:
        return None
    path = unquote(parsed.path)
    return Path(path) if path else None


def _find_git_root(path: Path) -> Path | None:
    current = path if path.is_dir() else path.parent
    for candidate in (current, *current.parents):
        if (candidate / ".git").exists():
            return candidate
    return None


def _git_output(git_root: Path, *args: str) -> str | None:
    try:
        result = subprocess.run(
            ["git", "-C", str(git_root), *args],
            capture_output=True,
            text=True,
            check=False,
        )
    except OSError, subprocess.SubprocessError:
        return None
    if result.returncode != 0:
        return None
    output = result.stdout.strip()
    return output or None


def _revision_reachable_on_origin(git_root: Path, revision: str) -> bool:
    """Return whether ``revision`` is contained in an ``origin`` remote ref."""
    refs = _git_output(
        git_root,
        "for-each-ref",
        "--contains",
        revision,
        "--format=%(refname)",
        "refs/remotes/origin/",
    )
    return bool(refs)


def _requirement_from_local_checkout(source_path: Path, name: str) -> BuildRequirement:
    try:
        resolved = source_path.expanduser().resolve()
    except OSError:
        resolved = source_path
    checkout_dir = resolved if resolved.is_dir() else resolved.parent
    git_root = _find_git_root(checkout_dir)
    if git_root is None:
        return BuildRequirement(
            requirement=name,
            warning=_source_warning(
                f"alloconda is running from a local source checkout at {resolved} "
                "without a usable git remote"
            ),
        )

    revision = _git_output(git_root, "rev-parse", "HEAD")
    remote = _git_output(git_root, "remote", "get-url", "origin")
    if remote is None:
        remote = _git_output(git_root, "config", "--get", "remote.origin.url")
    git_url = _normalize_git_url(remote) if remote else None
    if git_url is None or revision is None or not _valid_revision(revision):
        return BuildRequirement(
            requirement=name,
            warning=_source_warning(
                f"alloconda is running from a local source checkout at {resolved} "
                "but its git revision or remote could not be determined"
            ),
        )

    revision = revision.strip()
    if not _revision_reachable_on_origin(git_root, revision):
        return BuildRequirement(
            requirement=name,
            warning=(
                f"alloconda is running from a local checkout at {resolved} but "
                f"commit {revision[:12]} is not reachable from the origin "
                "remote (it may be unpushed or local-only). Using the plain "
                f"'{name}' build requirement instead of an uninstallable git "
                "pin; push the commit to publish it or pass --alloconda-path "
                "with a local checkout. PyPI may be behind the running source."
            ),
        )

    try:
        relative = resolved.relative_to(git_root)
    except ValueError:
        relative = Path(".")
    subdirectory = _normalize_subdirectory(relative.as_posix())
    return _pinned_requirement(name, git_url, revision, subdirectory)


def _requirement_from_direct_url(data: dict[str, Any], name: str) -> BuildRequirement:
    vcs_info = data.get("vcs_info")
    if isinstance(vcs_info, dict):
        vcs = vcs_info.get("vcs")
        revision = vcs_info.get("commit_id") or vcs_info.get("requested_revision")
        url = data.get("url")
        if (
            vcs == "git"
            and isinstance(url, str)
            and isinstance(revision, str)
            and _valid_revision(revision)
        ):
            git_url = _normalize_git_url(url)
            if git_url is not None:
                return _pinned_requirement(
                    name,
                    git_url,
                    revision.strip(),
                    _normalize_subdirectory(data.get("subdirectory")),
                )
        return BuildRequirement(
            requirement=name,
            warning=_source_warning(
                "alloconda is installed from a git source checkout but its "
                "revision or URL could not be determined"
            ),
        )

    url = data.get("url")
    if isinstance(url, str) and url.startswith("file:"):
        source_path = _file_url_to_path(url)
        if source_path is not None:
            subdirectory = data.get("subdirectory")
            if isinstance(subdirectory, str) and subdirectory:
                candidate = source_path / subdirectory
                if candidate.exists():
                    source_path = candidate
            return _requirement_from_local_checkout(source_path, name)
        return BuildRequirement(
            requirement=name,
            warning=_source_warning(
                "alloconda is running from a local source checkout with an "
                "invalid file URL"
            ),
        )

    return BuildRequirement(
        requirement=name,
        warning=_source_warning("alloconda is installed from a direct source URL"),
    )


def resolve_alloconda_requirement(
    use_zig_extra: bool,
    alloconda_path: str | None = None,
) -> BuildRequirement:
    """Resolve the build-system requirement for the running alloconda.

    Released index installs keep the plain ``alloconda`` (or
    ``alloconda[zig]``) requirement. An explicit local ``--alloconda-path``
    checkout uses a ``file://`` requirement when it contains the alloconda
    Python project. Source/VCS installs are pinned to the running git revision
    when that revision is reachable from the origin remote, and otherwise fall
    back to the plain requirement with a warning.
    """
    name = _alloconda_requirement_name(use_zig_extra)
    if alloconda_path and not is_url(alloconda_path):
        local_project = _resolve_local_alloconda_project(alloconda_path)
        if local_project is not None:
            return _requirement_from_local_path(local_project, name)
    installed, direct_url = _read_alloconda_direct_url()
    if installed:
        if direct_url is None:
            return BuildRequirement(requirement=name)
        return _requirement_from_direct_url(direct_url, name)
    source_dir = _source_tree_dir()
    if source_dir is None:
        return BuildRequirement(requirement=name)
    return _requirement_from_local_checkout(source_dir, name)


def update_pyproject(
    pyproject_path: Path,
    package_dir: str,
    *,
    build_requires: list[str] | None = None,
) -> bool:
    if not pyproject_path.is_file():
        doc = tomlkit.document()
        updated = True  # Creating new file

        # Create [project] section with basic metadata
        project_name = Path(package_dir).name
        project = tomlkit.table()
        project.add("name", project_name)
        project.add("version", "0.1.0")
        project.add("description", "Add your description here")
        project.add("readme", README_FILENAME)
        project.add("requires-python", DEFAULT_REQUIRES_PYTHON)
        project.add("dependencies", [])
        doc["project"] = project
    else:
        doc = tomlkit.parse(pyproject_path.read_text())
        updated = False
        project = doc.get("project")
        if isinstance(project, dict) and "readme" not in project:
            dynamic = project.get("dynamic")
            dynamic_readme = isinstance(dynamic, list) and "readme" in dynamic
            if not dynamic_readme:
                project["readme"] = README_FILENAME
                updated = True

    if build_requires is None:
        build_requires = [
            resolve_alloconda_requirement(
                use_zig_extra=shutil.which("zig") is None
            ).requirement
        ]
    build_system = tomlkit.table()
    build_system.add("requires", list(build_requires))
    build_system.add("build-backend", "alloconda.build_backend")
    if doc.get("build-system") != dict(build_system):
        doc["build-system"] = build_system
        updated = True

    tool = doc.get("tool")
    if tool is None:
        tool = tomlkit.table()
        doc["tool"] = tool
        updated = True

    alloconda = tool.get("alloconda")
    if alloconda is None:
        alloconda = tomlkit.table()
        tool["alloconda"] = alloconda
        updated = True

    if "package-dir" not in alloconda:
        alloconda["package-dir"] = package_dir
        updated = True

    if updated:
        pyproject_path.write_text(tomlkit.dumps(doc))
    return updated


class _ScaffoldTransaction:
    """Track files written by scaffold so failures can restore the tree."""

    def __init__(self) -> None:
        self._created_files: list[Path] = []
        self._created_dirs: list[Path] = []
        self._original_files: dict[Path, bytes] = {}

    def record(self, path: Path) -> None:
        if path in self._created_files or path in self._original_files:
            return
        if path.exists():
            if path.is_file():
                try:
                    self._original_files[path] = path.read_bytes()
                except OSError:
                    pass
            return
        missing_dirs: list[Path] = []
        parent = path.parent
        while not parent.exists():
            missing_dirs.append(parent)
            if parent == parent.parent:
                break
            parent = parent.parent
        for directory in reversed(missing_dirs):
            if directory not in self._created_dirs:
                self._created_dirs.append(directory)
        self._created_files.append(path)

    def rollback(self) -> None:
        for path in reversed(self._created_files):
            try:
                path.unlink(missing_ok=True)
            except OSError:
                pass
        for path, data in self._original_files.items():
            try:
                path.write_bytes(data)
            except OSError:
                pass
        for directory in reversed(self._created_dirs):
            try:
                directory.rmdir()
            except OSError:
                pass


def write_file(path: Path, content: str, force: bool) -> None:
    if path.exists() and not force:
        raise click.ClickException(f"Refusing to overwrite existing file: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(content)


def ensure_package_dir(
    dest_dir: Path,
    package_name: str,
    transaction: _ScaffoldTransaction | None = None,
) -> Path:
    package_dir = dest_dir / "python" / package_name
    init_path = package_dir / "__init__.py"
    if not init_path.exists() and transaction is not None:
        transaction.record(init_path)
    package_dir.mkdir(parents=True, exist_ok=True)
    if not init_path.exists():
        init_path.write_text("")
    return package_dir


def ensure_scaffold_readme(
    dest_dir: Path,
    project_name: str,
    transaction: _ScaffoldTransaction | None = None,
) -> bool:
    """Create a minimal README.md when the project does not have one."""
    readme_path = dest_dir / README_FILENAME
    if readme_path.exists():
        return False
    if transaction is not None:
        transaction.record(readme_path)
    readme_path.parent.mkdir(parents=True, exist_ok=True)
    readme_path.write_text(f"# {project_name}\n\nAdd your description here.\n")
    return True


def scaffold_project(
    dest_dir: Path,
    *,
    project_name: str | None = None,
    module_name: str | None = None,
    alloconda_path: str | None = None,
    force: bool = False,
    use_pypi_zig: bool = False,
) -> None:
    """Scaffold an alloconda project in ``dest_dir``.

    Creates ``build.zig``, ``build.zig.zon``, ``src/root.zig``, the Python
    package directory, a minimal ``README.md`` when absent, and a basic
    ``pyproject.toml`` when one does not exist. When ``alloconda_path`` is
    omitted, the Zig dependency defaults to the running release tag for a
    released install and to a source-compatible ref for checkouts.
    """
    dest_dir = dest_dir.resolve()
    inferred_name = project_name or read_project_name(dest_dir) or dest_dir.name
    package_name = normalize_name(inferred_name)
    module_name = module_name or f"_{package_name}"

    out.section("Initializing alloconda project")
    out.verbose_detail("package name", package_name)
    out.verbose_detail("module name", module_name)
    out.verbose_detail("destination", dest_dir)

    if alloconda_path is None:
        zig_dependency = resolve_default_alloconda_zig_dependency()
        alloconda_path = zig_dependency.url
        if zig_dependency.warning:
            out.warning(zig_dependency.warning)
        elif zig_dependency.label:
            out.info(f"Pinned alloconda Zig dependency to {zig_dependency.label}")
    out.verbose_detail("alloconda path", alloconda_path)

    build_requirement = resolve_alloconda_requirement(
        use_zig_extra=shutil.which("zig") is None,
        alloconda_path=alloconda_path,
    )
    if build_requirement.warning:
        out.warning(build_requirement.warning)
    elif build_requirement.local_path is not None:
        out.info(
            "Using local alloconda build requirement: "
            f"{out.path_style(build_requirement.local_path)}"
        )
    elif build_requirement.pinned_revision:
        out.info(
            "Pinned alloconda build requirement to source revision "
            f"{build_requirement.pinned_revision[:12]}"
        )
    out.verbose_detail("build requirement", build_requirement.requirement)

    alloconda_dep = ""
    needs_fetch = False
    if is_url(alloconda_path):
        needs_fetch = True
    else:
        alloconda_path_obj = Path(alloconda_path).expanduser()
        if not alloconda_path_obj.exists():
            raise click.ClickException(
                f"alloconda checkout not found: {alloconda_path_obj}. Pass "
                "--alloconda-path pointing to a local alloconda checkout or a "
                "git+https URL."
            )
        rel_alloconda = os.path.relpath(alloconda_path_obj, dest_dir)
        alloconda_dep = f'.alloconda = .{{\n    .path = "{rel_alloconda}",\n}},'
    fingerprint_hex = "0x0000000000000000"

    template_context = {
        "package_name": package_name,
        "module_name": module_name,
        "fingerprint_hex": fingerprint_hex,
        "alloconda_dep_block": alloconda_dep,
        "zon_version": ZON_VERSION,
        "minimum_zig_version": MINIMUM_ZIG_VERSION,
    }
    build_zig = render_template("build.zig.j2", template_context)
    build_zig_zon = render_template("build.zig.zon.j2", template_context)
    root_zig = render_template("root.zig.j2", template_context)

    zig_cache = dest_dir / ".zig-cache"
    zig_out = dest_dir / "zig-out"
    had_zig_cache = zig_cache.exists()
    had_zig_out = zig_out.exists()

    transaction = _ScaffoldTransaction()
    try:
        build_zig_path = dest_dir / "build.zig"
        transaction.record(build_zig_path)
        write_file(build_zig_path, build_zig, force)

        build_zon_path = dest_dir / "build.zig.zon"
        transaction.record(build_zon_path)
        write_file(build_zon_path, build_zig_zon, force)

        root_zig_path = dest_dir / "src" / "root.zig"
        transaction.record(root_zig_path)
        write_file(root_zig_path, root_zig, force)

        ensure_package_dir(dest_dir, package_name, transaction)

        fingerprint = resolve_fingerprint(dest_dir, use_pypi_zig)
        if fingerprint:
            update_fingerprint(build_zon_path, fingerprint)

        if needs_fetch:
            save_alloconda_dependency(alloconda_path, dest_dir, use_pypi_zig)

        readme_created = ensure_scaffold_readme(dest_dir, package_name, transaction)

        pyproject_path = dest_dir / "pyproject.toml"
        pyproject_existed = pyproject_path.is_file()
        transaction.record(pyproject_path)
        updated_pyproject = update_pyproject(
            pyproject_path,
            f"python/{package_name}",
            build_requires=[build_requirement.requirement],
        )
    except BaseException:
        transaction.rollback()
        if not had_zig_cache:
            shutil.rmtree(zig_cache, ignore_errors=True)
        if not had_zig_out:
            shutil.rmtree(zig_out, ignore_errors=True)
        raise

    if updated_pyproject:
        verb = "Updated" if pyproject_existed else "Created"
        out.success(f"{verb} {out.path_style('pyproject.toml')}")
    if readme_created:
        out.success(f"Wrote {out.path_style(README_FILENAME)}")

    out.success(f"Wrote {out.path_style('build.zig')}")
    out.success(f"Wrote {out.path_style('build.zig.zon')}")
    out.success(f"Wrote {out.path_style('src/root.zig')}")
    out.success(f"Wrote {out.path_style(f'python/{package_name}/__init__.py')}")

    out.dim("\nNext steps:")
    out.bullet(
        f"Run {out._style('alloconda develop', 'cyan')} to build and install in editable mode",
        indent=1,
    )
    out.bullet(
        f"Or run {out._style('alloconda build', 'cyan')} to build the extension",
        indent=1,
    )


@click.command("init")
@click.option("--name", "project_name", help="Project name (default: directory name)")
@click.option(
    "--module-name",
    help="Python extension module name (default: _<name>)",
)
@click.option(
    "--dir",
    "dest_dir",
    type=click.Path(path_type=Path, file_okay=False),
    default=Path.cwd(),
    help="Directory to scaffold (default: current working directory)",
)
@click.option(
    "--alloconda-path",
    default=None,
    help=(
        "Local alloconda checkout or git+https URL for build.zig.zon "
        "(default: release tag for the running alloconda)"
    ),
)
@click.option("--force", is_flag=True, help="Overwrite existing files")
@click.option(
    "--use-pypi-zig",
    is_flag=True,
    help="Use ziglang PyPI package instead of system zig",
)
def init(
    project_name: str | None,
    module_name: str | None,
    dest_dir: Path,
    alloconda_path: str | None,
    force: bool,
    use_pypi_zig: bool,
) -> None:
    """Scaffold build.zig, build.zig.zon, src/root.zig, and a Python package."""
    scaffold_project(
        dest_dir,
        project_name=project_name,
        module_name=module_name,
        alloconda_path=alloconda_path,
        force=force,
        use_pypi_zig=use_pypi_zig,
    )


@click.command("new")
@click.argument("path", required=False, type=click.Path(path_type=Path))
@click.option("--name", "project_name", help="Project name (default: directory name)")
@click.option(
    "--module-name",
    help="Python extension module name (default: _<name>)",
)
@click.option(
    "--alloconda-path",
    default=None,
    help=(
        "Local alloconda checkout or git+https URL for build.zig.zon "
        "(default: release tag for the running alloconda)"
    ),
)
@click.option("--force", is_flag=True, help="Overwrite existing files")
@click.option(
    "--use-pypi-zig",
    is_flag=True,
    help="Use ziglang PyPI package instead of system zig",
)
def new(
    path: Path | None,
    project_name: str | None,
    module_name: str | None,
    alloconda_path: str | None,
    force: bool,
    use_pypi_zig: bool,
) -> None:
    """Create a project directory and scaffold an alloconda project in it."""
    dest_dir = path.expanduser() if path is not None else Path.cwd()
    dest_existed = dest_dir.exists()
    created_parents: list[Path] = []
    if dest_existed:
        if not dest_dir.is_dir():
            raise click.ClickException(f"Destination is not a directory: {dest_dir}")
        if any(dest_dir.iterdir()) and not force:
            raise click.ClickException(
                f"Refusing to scaffold into non-empty directory: {dest_dir}. "
                "Pass --force to overwrite existing files."
            )
    else:
        parent = dest_dir.parent
        while not parent.exists():
            created_parents.append(parent)
            if parent == parent.parent:
                break
            parent = parent.parent
        try:
            dest_dir.mkdir(parents=True)
        except OSError as exc:
            raise click.ClickException(
                f"Could not create project directory {dest_dir}: {exc}"
            ) from exc
    try:
        scaffold_project(
            dest_dir,
            project_name=project_name,
            module_name=module_name,
            alloconda_path=alloconda_path,
            force=force,
            use_pypi_zig=use_pypi_zig,
        )
    except BaseException:
        if not dest_existed:
            shutil.rmtree(dest_dir, ignore_errors=True)
            for directory in created_parents:
                try:
                    directory.rmdir()
                except OSError:
                    break
        raise
