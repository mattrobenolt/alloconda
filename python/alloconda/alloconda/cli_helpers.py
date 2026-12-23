import fnmatch
import importlib.machinery
import importlib.util
import os
import platform
import re
import shutil
import subprocess
import sys
import sysconfig
import tomllib
from dataclasses import dataclass, field
from email.headerregistry import Address
from pathlib import Path, PurePosixPath, PureWindowsPath
from typing import Any

import click

from . import cli_output as out

OPTIMIZE_CHOICES = ("debug", "safe", "fast", "small")
LEGACY_ALIASES = {
    "Debug": "debug",
    "ReleaseSafe": "safe",
    "ReleaseFast": "fast",
    "ReleaseSmall": "small",
}
CLICK_OPTIMIZE_CHOICES = (*OPTIMIZE_CHOICES, *LEGACY_ALIASES)

DEFAULT_ABI3_MIN_VERSION = "3.11"
ABI3_EXTENSION_SUFFIX = ".abi3.so"


def normalize_optimize_mode(value: str) -> str:
    """Return the canonical Zig 0.17 optimize mode for ``value``.

    Accepts the canonical lowercase modes (``debug``, ``safe``, ``fast``,
    ``small``) and the legacy ``Debug``/``Release*`` aliases.
    """
    if value in OPTIMIZE_CHOICES:
        return value
    alias = LEGACY_ALIASES.get(value)
    if alias is not None:
        return alias
    raise ValueError(
        f"Unsupported optimize mode: {value}. Use one of: {', '.join(OPTIMIZE_CHOICES)}"
    )


def _is_windows_target(target: str | None) -> bool:
    normalized = (target or "").lower()
    return (
        normalized.startswith(("win", "mingw"))
        or "windows" in normalized
        or "msvc" in normalized
    )


def resolve_zig_command(use_pypi_zig: bool = False) -> list[str]:
    """Resolve the zig command prefix based on configuration.

    Resolution order:
    1. If use_pypi_zig=True, use ziglang PyPI package (error if not installed)
    2. If system zig is available (shutil.which), use it
    3. If ziglang PyPI package is importable, use it as fallback
    4. If uvx is available, use `uvx --from ziglang python-zig`
    5. Otherwise, raise an error with installation instructions

    Args:
        use_pypi_zig: If True, force use of the ziglang PyPI package.

    Returns:
        Command prefix list, e.g. ["zig"] or [sys.executable, "-m", "ziglang"].

    Raises:
        click.ClickException: If no zig installation is available.
    """
    if use_pypi_zig:
        if importlib.util.find_spec("ziglang") is None:
            raise click.ClickException(
                "The ziglang package is not installed. Install it with: pip install ziglang"
            )
        out.verbose("Zig resolution: using ziglang PyPI package (explicit)")
        return [sys.executable, "-m", "ziglang"]

    if shutil.which("zig"):
        out.verbose("Zig resolution: using system zig")
        return ["zig"]

    if importlib.util.find_spec("ziglang") is not None:
        out.verbose("Zig resolution: using ziglang PyPI package (fallback)")
        return [sys.executable, "-m", "ziglang"]

    uvx_path = shutil.which("uvx")
    if uvx_path:
        out.verbose("Zig resolution: using ziglang via uvx")
        return [uvx_path, "--from", "ziglang", "python-zig"]

    raise click.ClickException(
        "No zig installation found. Install zig system-wide, run `pip install ziglang`, "
        "or install uv for automatic ziglang fetching."
    )


@dataclass(frozen=True)
class ProjectMetadata:
    name: str
    version: str
    summary: str | None
    license: str | None
    classifiers: list[str]
    requires_python: str | None
    dependencies: list[str]
    license_expression: str | None = None
    license_files: list[str] | None = None
    project_root: Path | None = None
    authors: list[dict[str, str]] = field(default_factory=list)
    maintainers: list[dict[str, str]] = field(default_factory=list)
    keywords: list[str] = field(default_factory=list)
    urls: dict[str, str] = field(default_factory=dict)
    description: str | None = None
    description_content_type: str | None = None


def read_tool_alloconda(
    project_dir: Path | None,
    package_dir: Path | None = None,
) -> dict[str, Any]:
    root = project_dir or find_project_dir(package_dir or Path.cwd())
    if not root:
        return {}

    data = tomllib.loads((root / "pyproject.toml").read_text())
    tool = data.get("tool", {})
    config = tool.get("alloconda", {})
    if not isinstance(config, dict):
        return {}
    return {key.replace("_", "-"): value for key, value in config.items()}


def config_value(config: dict[str, Any], *keys: str) -> Any:
    for key in keys:
        if key in config:
            return config[key]
    return None


def config_path(
    config: dict[str, Any],
    root: Path | None,
    *keys: str,
) -> Path | None:
    value = config_value(config, *keys)
    if value is None:
        return None
    path = Path(value)
    if root and not path.is_absolute():
        return root / path
    return path


def config_bool(config: dict[str, Any], *keys: str) -> bool:
    value = config_value(config, *keys)
    if value is None:
        return False
    return bool(value)


def config_list(config: dict[str, Any], *keys: str) -> list[str] | None:
    value = config_value(config, *keys)
    if value is None:
        return None
    if isinstance(value, list):
        return [str(item) for item in value]
    return [str(value)]


def matches_any(path: str, patterns: list[str]) -> bool:
    return any(fnmatch.fnmatch(path, pattern) for pattern in patterns)


def should_include_path(
    rel_path: str,
    include: list[str] | None,
    exclude: list[str] | None,
) -> bool:
    if include and not matches_any(rel_path, include):
        return False
    return not (exclude and matches_any(rel_path, exclude))


def resolve_python_include(
    python_include: str | None, zig_target: str | None
) -> str | None:
    """Resolve Python include path, auto-detecting from running interpreter if needed.

    For native builds (no zig_target), we auto-detect from sysconfig to ensure
    the correct Python headers are used when running under uv or similar tools.
    """
    if python_include:
        return python_include

    if zig_target:
        return None

    include_path = sysconfig.get_path("include")
    if include_path:
        out.verbose(f"Auto-detected Python include: {include_path}")
        return include_path

    return None


def run_zig_build(
    release: bool,
    zig_target: str | None,
    python_include: str | None,
    build_step: str | None = None,
    optimize: str | None = None,
    workdir: Path | None = None,
    use_pypi_zig: bool = False,
    abi3: bool = False,
    abi3_version: str | None = None,
) -> None:
    if zig_target and _is_windows_target(zig_target):
        raise click.ClickException("Windows targets are not supported")

    cmd = [*resolve_zig_command(use_pypi_zig), "build"]
    if build_step:
        cmd.append(build_step)
    if optimize:
        try:
            optimize = normalize_optimize_mode(optimize)
        except ValueError as exc:
            raise click.ClickException(str(exc)) from exc
        cmd.append(f"-Doptimize={optimize}")
    elif release:
        cmd.append("-Doptimize=fast")
    if zig_target:
        cmd.append(f"-Dtarget={zig_target}")
    if abi3:
        if abi3_version is None:
            abi3_min_version = DEFAULT_ABI3_MIN_VERSION
        else:
            try:
                abi3_min_version = resolve_abi3_min_version(abi3_version, None)
            except ValueError as exc:
                raise click.ClickException(str(exc)) from exc
        cmd.append("-Dabi3=true")
        cmd.append(f"-Dabi3-min-version={abi3_min_version}")

    resolved_include = resolve_python_include(python_include, zig_target)
    env = None
    if resolved_include:
        cmd.append(f"-Dpython-include={resolved_include}")
        env = os.environ.copy()
        env["ALLOCONDA_PYTHON_INCLUDE"] = resolved_include

    out.step("Compiling extension")
    out.verbose_cmd(cmd)
    if workdir:
        out.verbose_detail("workdir", workdir)
    if env and "ALLOCONDA_PYTHON_INCLUDE" in env:
        out.verbose_detail("ALLOCONDA_PYTHON_INCLUDE", env["ALLOCONDA_PYTHON_INCLUDE"])

    try:
        subprocess.run(cmd, check=True, cwd=workdir, env=env)
    except subprocess.CalledProcessError as exc:
        raise click.ClickException(
            f"zig build failed (exit code {exc.returncode})"
        ) from exc


def resolve_python_version_value(value: Any) -> str | None:
    """Normalize a ``python-version`` setting to a single version string.

    ``[tool.alloconda] python-version`` is a list for ``wheel-all``; a single
    wheel accepts a string or a one-element list.
    """
    if value is None:
        return None
    if isinstance(value, str):
        return value
    if isinstance(value, list) and len(value) == 1 and isinstance(value[0], str):
        return value[0]
    if isinstance(value, list):
        raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
            "[tool.alloconda] python-version is a list. Pass --python-version "
            "to `alloconda wheel` to build a single wheel, or use "
            "`alloconda wheel-all` to build multiple versions."
        )
    raise ValueError(
        "[tool.alloconda] python-version must be a string. Pass "
        "--python-version to `alloconda wheel` to build a single wheel, or use "
        "`alloconda wheel-all` to build multiple versions."
    )


def parse_python_version(value: str) -> tuple[int, int]:
    """Parse a Python version string such as ``3.11`` or ``3.11.18``."""
    text = value.strip()
    parts = text.split(".")
    if len(parts) < 2:
        raise ValueError(
            f"Invalid Python version: {value!r}. Expected a version like '3.11'."
        )
    try:
        major = int(parts[0])
        minor = int(parts[1])
    except ValueError as exc:
        raise ValueError(
            f"Invalid Python version: {value!r}. Expected a version like '3.11'."
        ) from exc
    if major != 3 or minor < 11:
        raise ValueError(
            f"Unsupported Python version: {value!r}. "
            "Alloconda supports Python 3.11 and newer."
        )
    return major, minor


def normalize_python_version(value: str) -> str:
    """Return the ``major.minor`` form of a Python version string."""
    major, minor = parse_python_version(value)
    return f"{major}.{minor}"


def python_tag_for_version(value: str) -> str:
    """Return the CPython wheel tag for a Python version string."""
    major, minor = parse_python_version(value)
    return f"cp{major}{minor}"


def resolve_abi3_version_value(value: Any) -> str | None:
    """Validate and normalize an ``abi3-version`` setting."""
    if value is None:
        return None
    if not isinstance(value, str):
        raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
            "[tool.alloconda] abi3-version must be a string such as '3.11'"
        )
    return normalize_python_version(value)


def parse_abi3_setting(value: Any) -> tuple[bool, str | None]:
    """Parse an ``abi3`` setting that may be a bool or a minimum version."""
    if value is None:
        return False, None
    if isinstance(value, bool):
        return value, None
    if isinstance(value, str):
        text = value.strip()
        lowered = text.lower()
        if lowered in {"1", "true", "yes", "on"}:
            return True, None
        if lowered in {"", "0", "false", "no", "off"}:
            return False, None
        return True, normalize_python_version(text)
    return bool(value), None


def resolve_abi3_min_version(
    abi3_version: str | None, python_version: str | None
) -> str:
    """Resolve the minimum Python version for an ABI3 build.

    An explicit ``abi3-version`` wins; otherwise ``python-version`` selects
    the minimum; otherwise the default is Python 3.11.
    """
    if abi3_version is not None:
        return normalize_python_version(abi3_version)
    if python_version is not None:
        return normalize_python_version(python_version)
    return DEFAULT_ABI3_MIN_VERSION


def min_python_version(versions: list[str] | tuple[str, ...]) -> str:
    """Return the lowest ``major.minor`` version from a list of versions."""
    normalized = [normalize_python_version(version) for version in versions]
    if not normalized:
        return DEFAULT_ABI3_MIN_VERSION
    return min(normalized, key=parse_python_version)


def resolve_abi3_cli_settings(
    *,
    abi3_flag: bool,
    abi3_version_flag: str | None,
    config: dict[str, Any],
    python_version: str | None = None,
) -> tuple[bool, str | None]:
    """Resolve ABI3 enablement and minimum version for build/develop commands."""
    try:
        config_enabled, config_version = parse_abi3_setting(
            config_value(config, "abi3")
        )
        abi3 = abi3_flag or config_enabled
        if not abi3:
            return False, None
        raw_version = (
            abi3_version_flag or config_value(config, "abi3-version") or config_version
        )
        if python_version is None:
            config_python_version = config_value(config, "python-version")
            if isinstance(config_python_version, str):
                python_version = config_python_version
            elif (
                isinstance(config_python_version, list)
                and len(config_python_version) == 1
                and isinstance(config_python_version[0], str)
            ):
                python_version = config_python_version[0]
        min_version = resolve_abi3_min_version(
            resolve_abi3_version_value(raw_version), python_version
        )
    except ValueError as exc:
        raise click.ClickException(str(exc)) from exc
    return True, min_version


def resolve_release_mode(
    *,
    release_flag: bool,
    debug_flag: bool,
    config: dict[str, Any],
    default_release: bool,
) -> bool:
    if release_flag and debug_flag:
        raise click.ClickException("Use only one of --release or --debug")
    if debug_flag:
        return False
    if release_flag:
        return True
    config_release = config_value(config, "release")
    if config_release is None:
        return default_release
    return bool(config_release)


def resolve_optimize_mode(
    *,
    release: bool,
    optimize_flag: str | None,
    config: dict[str, Any],
) -> str | None:
    if not release:
        return "debug"
    value = optimize_flag or config_value(config, "optimize")
    if value is None:
        return None
    try:
        return normalize_optimize_mode(str(value))
    except ValueError as exc:
        raise click.ClickException(str(exc)) from exc


def get_so_suffix() -> str:
    match p := platform.system():
        case "Darwin":
            return "dylib"
        case "Linux":
            return "so"
        case _:
            raise click.ClickException(f"Unsupported platform: {p}")


def get_extension_suffix() -> str:
    suffixes = importlib.machinery.EXTENSION_SUFFIXES
    if not suffixes:
        raise click.ClickException("Could not determine extension suffixes")
    return suffixes[0]


def resolve_extension_suffix(ext_suffix: str | None, *, abi3: bool = False) -> str:
    if ext_suffix:
        return ext_suffix
    if abi3:
        return ABI3_EXTENSION_SUFFIX
    return get_extension_suffix()


def resolve_library_path(
    lib_path: Path | None,
    base_dir: Path | None = None,
    lib_suffix: str | None = None,
) -> Path:
    base_dir = base_dir or Path.cwd()
    if lib_path:
        out.verbose_detail("using explicit library path", lib_path)
        if not lib_path.exists():
            raise click.ClickException(f"Library not found: {lib_path}")
        return lib_path

    lib_dir = base_dir / "zig-out" / "lib"
    out.verbose(f"Searching for library in {lib_dir}")
    if not lib_dir.is_dir():
        raise click.ClickException(f"Missing build output directory: {lib_dir}")

    suffix = normalize_lib_suffix(lib_suffix) if lib_suffix else f".{get_so_suffix()}"
    out.verbose_detail("library suffix", suffix)
    libs = sorted(p for p in lib_dir.iterdir() if p.is_file() and p.suffix == suffix)
    out.verbose(f"Found {len(libs)} candidate library(ies)")
    if not libs:
        raise click.ClickException(
            f"No libraries with suffix {suffix} found in {lib_dir}"
        )
    if len(libs) > 1:
        names = ", ".join(p.name for p in libs)
        raise click.ClickException(f"Multiple libraries found in {lib_dir}: {names}")
    out.verbose_detail("selected library", libs[0].name)
    return libs[0]


def normalize_lib_suffix(suffix: str) -> str:
    return suffix if suffix.startswith(".") else f".{suffix}"


def lib_suffix_for_target(
    zig_target: str | None, platform_tag: str | None
) -> str | None:
    target = (zig_target or "").lower()
    if "macos" in target or "darwin" in target:
        return ".dylib"
    if "linux" in target:
        return ".so"

    platform = (platform_tag or "").lower()
    if platform.startswith(("manylinux", "musllinux", "linux")):
        return ".so"
    if platform.startswith("macosx"):
        return ".dylib"
    return None


_PYINIT_SYMBOL_RE = re.compile(r"_*PyInit_[A-Za-z0-9_]+")
_LIBRARY_SUFFIXES = (".so", ".dylib")


def _is_pyinit_symbol(name: str) -> bool:
    return _PYINIT_SYMBOL_RE.fullmatch(name) is not None


def infer_module_name_from_filename(lib_path: Path) -> str | None:
    """Infer a module name from a Zig-produced shared-library filename.

    Zig builds libraries as ``lib<name>.so`` or ``lib<name>.dylib``. Strip a
    leading ``lib`` prefix and the shared-library suffix, for example
    ``lib_pgz.so`` -> ``_pgz`` and ``libfastproto.so`` -> ``fastproto``.
    Returns ``None`` when no name can be inferred.
    """
    name = lib_path.name
    for suffix in _LIBRARY_SUFFIXES:
        if name.endswith(suffix):
            stem = name[: -len(suffix)]
            break
    else:
        return None
    stem = stem.removeprefix("lib")
    if not stem:
        return None
    return stem


def detect_module_name(lib_path: Path) -> str:
    out.verbose(f"Detecting module name from {lib_path.name}")
    symbol_names = load_symbol_names(lib_path)
    out.verbose(f"Loaded {len(symbol_names)} symbols from library")
    matches = sorted(
        {name.lstrip("_") for name in symbol_names if _is_pyinit_symbol(name)}
    )
    out.verbose(f"Found {len(matches)} PyInit_* symbol(s)")
    for match in matches:
        out.verbose_detail("PyInit symbol", match)
    if len(matches) > 1:
        names = ", ".join(matches)
        raise click.ClickException(
            f"Multiple PyInit_* symbols found in {lib_path}: {names}"
        )
    if matches:
        module_name = matches[0].removeprefix("PyInit_")
        out.verbose_detail("detected module name", module_name)
        return module_name

    inferred = infer_module_name_from_filename(lib_path)
    if inferred is not None:
        out.verbose(
            f"No PyInit_* symbols found; falling back to library filename "
            f"{lib_path.name}"
        )
        out.verbose_detail("inferred module name", inferred)
        return inferred

    raise click.ClickException(f"No PyInit_* symbols found in {lib_path}")


def _load_symbol_names_with_lief(lib_path: Path) -> list[str]:
    import lief

    lief_logging = getattr(lief, "logging", None)
    logging_level = getattr(lief_logging, "LEVEL", None)
    if lief_logging is not None and logging_level is not None:
        lief_logging.set_level(logging_level.ERROR)
    binary = lief.parse(str(lib_path))
    if binary is None:
        raise RuntimeError(f"lief could not parse {lib_path}")

    names: list[str] = []
    for attr in ("exported_symbols", "dynamic_symbols", "symbols"):
        symbols = getattr(binary, attr, None)
        if not symbols:
            continue
        for symbol in symbols:
            name = getattr(symbol, "name", "")
            if not name:
                continue
            if isinstance(name, bytes):
                name = name.decode("utf-8", "replace")
            names.append(name)
    return names


def _clean_symbol_name(name: str) -> str:
    # Strip ELF symbol-version suffixes such as ``PyInit__foo@@VERS``.
    return name.split("@", 1)[0]


def _parse_symbol_tool_output(output: str) -> list[str]:
    """Parse ``nm`` or ``readelf --dyn-syms --wide`` output for symbol names."""
    names: list[str] = []
    for line in output.splitlines():
        stripped = line.strip()
        if not stripped or stripped.startswith(("Symbol table", "Num:")):
            continue
        parts = stripped.split()
        if len(parts) == 1:
            name = _clean_symbol_name(parts[0])
            if _is_pyinit_symbol(name):
                names.append(name)
            continue
        if parts[0].endswith(":") and parts[0][:-1].isdigit():
            # readelf symbol table rows need the Name column and Ndx.
            if len(parts) < 8 or parts[6] == "UND":
                continue
        elif parts[-2] == "U":
            # nm marks undefined symbols with type U.
            continue
        name = _clean_symbol_name(parts[-1])
        if name and name not in {"Name", "Ndx"}:
            names.append(name)
    return names


def _load_symbol_names_with_external_tools(lib_path: Path) -> list[str]:
    system = platform.system()
    tools: list[tuple[str, list[str]]] = []
    if system == "Darwin":
        if shutil.which("nm"):
            tools.append(("nm", ["nm", "-gU", str(lib_path)]))
    elif system == "Linux":
        if shutil.which("nm"):
            tools.append(("nm", ["nm", "-D", "--defined-only", str(lib_path)]))
        if shutil.which("readelf"):
            tools.append(
                ("readelf", ["readelf", "--dyn-syms", "--wide", str(lib_path)])
            )
    else:
        return []

    first_names: list[str] = []
    for tool, cmd in tools:
        out.verbose_cmd(cmd)
        try:
            result = subprocess.run(
                cmd,
                capture_output=True,
                text=True,
                check=False,
            )
        except (OSError, subprocess.SubprocessError) as exc:
            out.verbose(f"Could not run {tool}: {exc}")
            continue
        if result.returncode != 0:
            out.verbose(f"{tool} exited with status {result.returncode}")
            continue
        stdout = result.stdout
        if isinstance(stdout, bytes):
            stdout = stdout.decode("utf-8", "replace")
        names = _parse_symbol_tool_output(stdout or "")
        if not names:
            out.verbose(f"{tool} returned no symbols")
            continue
        if any(_is_pyinit_symbol(name) for name in names):
            out.verbose(f"Loaded {len(names)} symbols from {tool}")
            return names
        out.verbose(f"{tool} returned no PyInit_* symbols")
        if not first_names:
            first_names = names
    return first_names


def load_symbol_names(lib_path: Path) -> list[str]:
    try:
        return _load_symbol_names_with_lief(lib_path)
    except Exception as exc:  # noqa: BLE001 - lief errors vary by platform
        out.verbose(
            f"Could not load symbols with lief ({exc}); "
            "falling back to external symbol tools"
        )

    names = _load_symbol_names_with_external_tools(lib_path)
    if names:
        out.verbose(f"Loaded {len(names)} symbols from external tools")
    else:
        out.verbose(
            "No symbols found from lief or external symbol tools; "
            "falling back to library filename if possible"
        )
    return names


def resolve_package_dir(package_dir: Path | None, base_dir: Path | None = None) -> Path:
    base_dir = base_dir or Path.cwd()
    if package_dir:
        if not package_dir.is_dir():
            raise click.ClickException(f"Package directory not found: {package_dir}")
        return package_dir

    project_name = read_project_name(base_dir)
    candidates: list[Path] = []
    for base in (
        base_dir,
        base_dir / "src",
        base_dir / "python",
        base_dir / "python" / "src",
    ):
        if project_name:
            candidate = base / project_name
            if candidate.is_dir():
                candidates.append(candidate)

        if base.is_dir():
            for child in base.iterdir():
                if not child.is_dir():
                    continue
                if child.name in {".zig-cache", "zig-out", "src", "python", ".git"}:
                    continue
                if (child / "__init__.py").is_file():
                    candidates.append(child)

    unique = []
    for candidate in candidates:
        if candidate not in unique:
            unique.append(candidate)

    if not unique:
        raise click.ClickException(
            "Could not determine package directory; use --package-dir"
        )
    if len(unique) > 1:
        names = ", ".join(str(p) for p in unique)
        raise click.ClickException(
            f"Multiple package dirs found; use --package-dir: {names}"
        )
    return unique[0]


def read_project_name(root: Path) -> str | None:
    pyproject = root / "pyproject.toml"
    if not pyproject.is_file():
        return None
    data = tomllib.loads(pyproject.read_text())
    return data.get("project", {}).get("name")


def find_project_dir(start: Path) -> Path | None:
    for path in [start, *start.parents]:
        if (path / "pyproject.toml").is_file():
            return path
    return None


_LICENSE_GLOB_LITERAL_CHARS = frozenset("_-.")


def _is_within_root(path: Path, root: Path) -> bool:
    try:
        path.relative_to(root)
        return True
    except ValueError:
        return False


def resolve_license_file(project_root: Path, rel_path: str) -> Path:
    """Resolve a license file relative to the project root.

    Raises a clear ``ValueError`` when the file is missing, resolves outside the
    project root, or is not a regular file.
    """
    root = project_root.resolve()
    candidate = root / rel_path
    try:
        resolved = candidate.resolve(strict=True)
    except FileNotFoundError as exc:
        raise ValueError(
            f"License file {rel_path!r} matched by project.license-files is "
            f"missing: {candidate}"
        ) from exc
    except (OSError, RuntimeError) as exc:
        raise ValueError(
            f"Could not resolve license file {rel_path!r} matched by "
            f"project.license-files: {candidate}: {exc}"
        ) from exc
    if not _is_within_root(resolved, root):
        raise ValueError(
            f"License file {rel_path!r} resolves outside the project root: {resolved}"
        )
    if not resolved.is_file():
        raise ValueError(
            f"License file {rel_path!r} matched by project.license-files is not "
            f"a regular file: {candidate}"
        )
    return resolved


def _find_license_glob_class_end(component: str, start: int, pattern: str) -> int:
    index = start + 1
    if index < len(component) and component[index] == "!":
        index += 1
    content_start = index
    while index < len(component) and component[index] != "]":
        char = component[index]
        if char == "[":
            raise ValueError(
                f"Invalid project.license-files pattern {pattern!r}: "
                "nested '[' in character class"
            )
        if not (char.isalnum() or char in _LICENSE_GLOB_LITERAL_CHARS):
            raise ValueError(
                f"Invalid project.license-files pattern {pattern!r}: "
                f"unsupported character {char!r} in character class"
            )
        index += 1
    if index >= len(component):
        raise ValueError(
            f"Invalid project.license-files pattern {pattern!r}: unclosed '['"
        )
    if index == content_start:
        raise ValueError(
            f"Invalid project.license-files pattern {pattern!r}: empty character class"
        )
    return index


def _validate_license_glob_component(component: str, pattern: str) -> None:
    index = 0
    while index < len(component):
        char = component[index]
        if char == "[":
            index = _find_license_glob_class_end(component, index, pattern) + 1
            continue
        if char in "*?":
            index += 1
            continue
        if char == "]":
            raise ValueError(
                f"Invalid project.license-files pattern {pattern!r}: unmatched ']'"
            )
        if char.isalnum() or char in _LICENSE_GLOB_LITERAL_CHARS:
            index += 1
            continue
        raise ValueError(
            f"Invalid project.license-files pattern {pattern!r}: "
            f"unsupported character {char!r}"
        )


def _parse_license_glob(pattern: str) -> list[str]:
    if not pattern:
        raise ValueError(
            "Invalid project.license-files pattern '': pattern must not be empty"
        )
    if "\\" in pattern:
        raise ValueError(
            f"Invalid project.license-files pattern {pattern!r}: "
            "use forward slashes ('/') as path separators, not backslashes"
        )
    if (
        pattern.startswith("/")
        or PurePosixPath(pattern).is_absolute()
        or PureWindowsPath(pattern).is_absolute()
    ):
        raise ValueError(
            f"Invalid project.license-files pattern {pattern!r}: "
            "patterns must be relative to the project root"
        )
    components: list[str] = []
    for part in pattern.split("/"):
        if not part:
            raise ValueError(
                f"Invalid project.license-files pattern {pattern!r}: "
                "empty path segments are not allowed"
            )
        if part == "..":
            raise ValueError(
                f"Invalid project.license-files pattern {pattern!r}: "
                "'..' path segments are not allowed"
            )
        if part == ".":
            continue
        _validate_license_glob_component(part, pattern)
        if part == "**" and components and components[-1] == "**":
            continue
        components.append(part)
    if not components:
        raise ValueError(
            f"Invalid project.license-files pattern {pattern!r}: "
            "pattern must name at least one path component"
        )
    return components


def _scandir_entries(path: Path) -> list[os.DirEntry[str]]:
    try:
        with os.scandir(path) as entries:
            return list(entries)
    except OSError:
        return []


def _safe_resolve(path: Path) -> Path | None:
    try:
        return path.resolve(strict=True)
    except OSError, RuntimeError:
        return None


def _match_license_pattern(
    root: Path, components: list[str]
) -> tuple[set[str], set[str]]:
    root_resolved = root.resolve()
    matches: set[str] = set()
    escaped: set[str] = set()

    def record_file(path: Path, rel: str) -> None:
        resolved = _safe_resolve(path)
        if resolved is None:
            return
        if not _is_within_root(resolved, root_resolved):
            escaped.add(rel)
            return
        if resolved.is_file():
            matches.add(rel)

    def collect_files(
        dir_path: Path, prefix: tuple[str, ...], active: frozenset[Path]
    ) -> None:
        for entry in _scandir_entries(dir_path):
            rel_parts = (*prefix, entry.name)
            rel = "/".join(rel_parts)
            child = Path(entry.path)
            if entry.is_file(follow_symlinks=False):
                record_file(child, rel)
            elif entry.is_symlink():
                resolved = _safe_resolve(child)
                if resolved is None:
                    continue
                if not _is_within_root(resolved, root_resolved):
                    escaped.add(rel)
                    continue
                if resolved.is_file():
                    matches.add(rel)
                elif resolved.is_dir():
                    if resolved in active:
                        continue
                    collect_files(child, rel_parts, active | {resolved})
            elif entry.is_dir(follow_symlinks=False):
                resolved = child.resolve()
                if resolved in active:
                    continue
                collect_files(child, rel_parts, active | {resolved})

    def walk(
        dir_path: Path,
        prefix: tuple[str, ...],
        index: int,
        active: frozenset[Path],
    ) -> None:
        if index >= len(components):
            return
        component = components[index]
        is_last = index == len(components) - 1
        if component == "**":
            if is_last:
                collect_files(dir_path, prefix, active)
                return
            walk(dir_path, prefix, index + 1, active)
            for entry in _scandir_entries(dir_path):
                child = Path(entry.path)
                rel_parts = (*prefix, entry.name)
                if entry.is_dir(follow_symlinks=False):
                    resolved = child.resolve()
                    if resolved in active:
                        continue
                    walk(child, rel_parts, index, active | {resolved})
                elif entry.is_symlink():
                    resolved = _safe_resolve(child)
                    if resolved is None or not resolved.is_dir():
                        continue
                    if not _is_within_root(resolved, root_resolved):
                        escaped.add("/".join(rel_parts))
                        continue
                    if resolved in active:
                        continue
                    walk(child, rel_parts, index, active | {resolved})
            return

        for entry in _scandir_entries(dir_path):
            if not fnmatch.fnmatchcase(entry.name, component):
                continue
            child = Path(entry.path)
            rel_parts = (*prefix, entry.name)
            if is_last:
                record_file(child, "/".join(rel_parts))
                continue
            if entry.is_dir(follow_symlinks=False):
                resolved = child.resolve()
                if resolved in active:
                    continue
                walk(child, rel_parts, index + 1, active | {resolved})
            elif entry.is_symlink():
                resolved = _safe_resolve(child)
                if resolved is None or not resolved.is_dir():
                    continue
                if not _is_within_root(resolved, root_resolved):
                    escaped.add("/".join(rel_parts))
                    continue
                if resolved in active:
                    continue
                walk(child, rel_parts, index + 1, active | {resolved})

    walk(root, (), 0, frozenset({root_resolved}))
    return matches, escaped


def _read_license_files(
    project: dict[str, Any], project_root: Path
) -> list[str] | None:
    if "license-files" not in project:
        return None
    raw = project["license-files"]
    if not isinstance(raw, list):
        raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
            "project.license-files must be an array of strings"
        )
    matched: set[str] = set()
    for index, pattern in enumerate(raw):
        if not isinstance(pattern, str):
            raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
                f"project.license-files entry {index} must be a string, "
                f"got {type(pattern).__name__}"
            )
        components = _parse_license_glob(pattern)
        pattern_matches, escaped = _match_license_pattern(project_root, components)
        if not pattern_matches:
            if escaped:
                escaped_paths = ", ".join(sorted(escaped))
                raise ValueError(
                    f"project.license-files pattern {pattern!r} matches only "
                    "paths outside the project root via symbolic links: "
                    f"{escaped_paths}"
                )
            raise ValueError(
                f"project.license-files pattern {pattern!r} did not match any "
                f"regular files in {project_root}"
            )
        matched.update(pattern_matches)

    matched_sorted = sorted(matched)
    for rel_path in matched_sorted:
        source = resolve_license_file(project_root, rel_path)
        try:
            source.read_bytes().decode("utf-8")
        except UnicodeDecodeError as exc:
            raise ValueError(
                f"License file {rel_path!r} matched by project.license-files is "
                f"not valid UTF-8: {exc}"
            ) from exc
        except OSError as exc:
            raise ValueError(
                f"Could not read license file {rel_path!r} matched by "
                f"project.license-files: {exc}"
            ) from exc
    return matched_sorted


def format_contact_address(name: str, email: str) -> str:
    """Format a contact as ``[quoted] name <email>`` for Core Metadata."""
    try:
        return str(Address(display_name=name, addr_spec=email))
    except Exception as exc:
        raise ValueError(
            f"Invalid contact address {name!r} <{email!r}>: {exc}"
        ) from exc


def _read_contacts(project: dict[str, Any], key: str) -> list[dict[str, str]]:
    if key not in project:
        return []
    raw = project[key]
    if not isinstance(raw, list):
        raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
            f"project.{key} must be an array of tables with 'name' and/or 'email'"
        )
    contacts: list[dict[str, str]] = []
    for index, item in enumerate(raw):
        if not isinstance(item, dict):
            raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
                f"project.{key} entry {index} must be a table with 'name' and/or "
                f"'email', got {type(item).__name__}"
            )
        unsupported = sorted(
            str(item_key) for item_key in item if item_key not in {"name", "email"}
        )
        if unsupported:
            raise ValueError(
                f"project.{key} entry {index} has unsupported key(s): "
                f"{', '.join(unsupported)}"
            )
        name_value = item.get("name")
        email_value = item.get("email")
        if name_value is not None:
            if not isinstance(name_value, str):
                raise ValueError(f"project.{key} entry {index} 'name' must be a string")
            name_value = name_value.strip()
            if not name_value:
                raise ValueError(
                    f"project.{key} entry {index} 'name' must not be empty"
                )
            if "," in name_value or "\n" in name_value or "\r" in name_value:
                raise ValueError(
                    f"project.{key} entry {index} 'name' must not contain commas "
                    "or newlines"
                )
        if email_value is not None:
            if not isinstance(email_value, str):
                raise ValueError(
                    f"project.{key} entry {index} 'email' must be a string"
                )
            email_value = email_value.strip()
            if not email_value:
                raise ValueError(
                    f"project.{key} entry {index} 'email' must not be empty"
                )
        if name_value is None and email_value is None:
            raise ValueError(
                f"project.{key} entry {index} must specify at least one of "
                "'name' or 'email'"
            )
        if email_value is not None:
            try:
                format_contact_address(name_value or "", email_value)
            except ValueError as exc:
                raise ValueError(
                    f"project.{key} entry {index} has an invalid 'email' address: "
                    f"{email_value!r}"
                ) from exc
        contact: dict[str, str] = {}
        if name_value is not None:
            contact["name"] = name_value
        if email_value is not None:
            contact["email"] = email_value
        contacts.append(contact)
    return contacts


def _read_keywords(project: dict[str, Any]) -> list[str]:
    if "keywords" not in project:
        return []
    raw = project["keywords"]
    if not isinstance(raw, list):
        raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
            "project.keywords must be an array of strings"
        )
    keywords: list[str] = []
    for index, item in enumerate(raw):
        if not isinstance(item, str):
            raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
                f"project.keywords entry {index} must be a string, "
                f"got {type(item).__name__}"
            )
        keyword = item.strip()
        if not keyword:
            raise ValueError(f"project.keywords entry {index} must not be empty")
        keywords.append(keyword)
    return keywords


def _read_project_urls(project: dict[str, Any]) -> dict[str, str]:
    if "urls" not in project:
        return {}
    raw = project["urls"]
    if not isinstance(raw, dict):
        raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
            "project.urls must be a table of label to URL strings"
        )
    urls: dict[str, str] = {}
    for label, value in raw.items():
        if not isinstance(label, str):
            raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
                "project.urls labels must be strings"
            )
        if not isinstance(value, str):
            raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
                f"project.urls[{label!r}] must be a string"
            )
        label_text = label.strip()
        if not label_text:
            raise ValueError("project.urls labels must not be empty")
        url_text = value.strip()
        if not url_text:
            raise ValueError(f"project.urls[{label!r}] must not be empty")
        urls[label_text] = url_text
    return urls


def _infer_readme_content_type(path: str | Path) -> str:
    suffix = Path(path).suffix.lower()
    if suffix in {".md", ".markdown"}:
        return "text/markdown"
    if suffix == ".rst":
        return "text/x-rst"
    return "text/plain"


def resolve_readme_file(project_root: Path, rel_path: str) -> Path:
    """Resolve a README path relative to the project root.

    Raises a clear ``ValueError`` when the path is empty or absolute, the file
    is missing, resolves outside the project root, or is not a regular file.
    """
    if not rel_path:
        raise ValueError("project.readme file path must not be empty")
    if Path(rel_path).is_absolute() or PureWindowsPath(rel_path).is_absolute():
        raise ValueError(
            f"README file {rel_path!r} specified by project.readme must be "
            "relative to the project root"
        )
    root = project_root.resolve()
    candidate = root / rel_path
    try:
        resolved = candidate.resolve(strict=True)
    except FileNotFoundError as exc:
        raise ValueError(
            f"README file {rel_path!r} specified by project.readme is missing: "
            f"{candidate}"
        ) from exc
    except (OSError, RuntimeError) as exc:
        raise ValueError(
            f"Could not resolve README file {rel_path!r} specified by "
            f"project.readme: {candidate}: {exc}"
        ) from exc
    if not _is_within_root(resolved, root):
        raise ValueError(
            f"README file {rel_path!r} specified by project.readme resolves "
            f"outside the project root: {resolved}"
        )
    if not resolved.is_file():
        raise ValueError(
            f"README file {rel_path!r} specified by project.readme is not a "
            f"regular file: {candidate}"
        )
    return resolved


def _read_readme_file(project_root: Path, rel_path: str) -> str:
    resolved = resolve_readme_file(project_root, rel_path)
    try:
        return resolved.read_text(encoding="utf-8")
    except UnicodeDecodeError as exc:
        raise ValueError(
            f"README file {rel_path!r} specified by project.readme is not valid "
            f"UTF-8: {exc}"
        ) from exc
    except OSError as exc:
        raise ValueError(
            f"Could not read README file {rel_path!r} specified by project.readme: "
            f"{exc}"
        ) from exc


def _read_readme(
    project: dict[str, Any], project_root: Path
) -> tuple[str | None, str | None]:
    if "readme" not in project:
        return None, None
    raw = project["readme"]
    if isinstance(raw, str):
        if not raw:
            raise ValueError("project.readme file path must not be empty")
        return _read_readme_file(project_root, raw), _infer_readme_content_type(raw)
    if not isinstance(raw, dict):
        raise ValueError(  # noqa: TRY004 - backend callers expect ValueError
            "project.readme must be a file path string or a table with 'file' or 'text'"
        )
    unsupported = sorted(
        str(key) for key in raw if key not in {"file", "text", "content-type"}
    )
    if unsupported:
        raise ValueError(
            f"project.readme has unsupported key(s): {', '.join(unsupported)}"
        )
    has_file = "file" in raw
    has_text = "text" in raw
    if has_file and has_text:
        raise ValueError(
            "project.readme must specify either 'file' or 'text', not both"
        )
    if not has_file and not has_text:
        raise ValueError("project.readme table must specify 'file' or 'text'")
    content_type_value = raw.get("content-type")
    content_type: str | None = None
    if content_type_value is not None:
        if not isinstance(content_type_value, str):
            raise ValueError("project.readme 'content-type' must be a string")
        content_type = content_type_value.strip()
        if not content_type:
            raise ValueError("project.readme 'content-type' must not be empty")
    if has_file:
        file_value = raw["file"]
        if not isinstance(file_value, str):
            raise ValueError("project.readme 'file' must be a string")
        if not file_value:
            raise ValueError("project.readme 'file' must not be empty")
        content = _read_readme_file(project_root, file_value)
        inferred = _infer_readme_content_type(file_value)
    else:
        text_value = raw["text"]
        if not isinstance(text_value, str):
            raise ValueError("project.readme 'text' must be a string")
        content = text_value
        inferred = "text/plain"
    return content, content_type or inferred


def read_project_metadata(
    project_dir: Path | None, package_dir: Path | None
) -> ProjectMetadata:
    root = project_dir or (find_project_dir(package_dir or Path.cwd()))
    if not root:
        name = package_dir.name if package_dir else "alloconda-extension"
        return ProjectMetadata(
            name=name,
            version="0.0.0",
            summary=None,
            license=None,
            classifiers=[],
            requires_python=None,
            dependencies=[],
        )

    project_root = Path(root).resolve()
    data = tomllib.loads((project_root / "pyproject.toml").read_text())
    project = data.get("project", {})
    name = project.get("name") or (
        package_dir.name if package_dir else "alloconda-extension"
    )
    version = project.get("version", "0.0.0")
    summary = project.get("description")
    license_value = project.get("license")
    license_text = None
    license_expression = None
    if isinstance(license_value, str):
        expression = license_value.strip()
        if not expression:
            raise ValueError(
                "project.license must not be empty; provide a valid SPDX license expression"
            )
        license_expression = expression
    elif isinstance(license_value, dict):
        text = license_value.get("text")
        file = license_value.get("file")
        if isinstance(text, str):
            license_text = text
        elif isinstance(file, str):
            license_text = f"See {file}"
    elif license_value is not None:
        raise ValueError(
            "project.license must be a string (SPDX expression) or a table with "
            "'text' or 'file'"
        )
    license_files = _read_license_files(project, project_root)
    authors = _read_contacts(project, "authors")
    maintainers = _read_contacts(project, "maintainers")
    keywords = _read_keywords(project)
    urls = _read_project_urls(project)
    description, description_content_type = _read_readme(project, project_root)
    requires_python = project.get("requires-python")
    dependencies = list(project.get("dependencies", []))
    classifiers = project.get("classifiers", [])
    if isinstance(classifiers, str):
        classifiers = [classifiers]
    classifiers = [str(item) for item in classifiers]
    return ProjectMetadata(
        name=name,
        version=version,
        summary=summary,
        license=license_text,
        classifiers=classifiers,
        requires_python=requires_python,
        dependencies=dependencies,
        license_expression=license_expression,
        license_files=license_files,
        project_root=project_root,
        authors=authors,
        maintainers=maintainers,
        keywords=keywords,
        urls=urls,
        description=description,
        description_content_type=description_content_type,
    )


def normalize_dist_name(name: str) -> str:
    return re.sub(r"[-.]+", "_", name)


def default_platform_tag() -> str:
    tag = sysconfig.get_platform()
    tag = tag.replace("-", "_").replace(".", "_")
    if tag.startswith("win"):
        raise click.ClickException("Windows is not supported")
    # Default to manylinux_2_28 on Linux (generic linux_* tags are rejected by PyPI)
    if tag.startswith("linux_"):
        arch = tag.split("_", 1)[1]
        return f"manylinux_2_28_{arch}"
    return tag


def resolve_arch(arch: str | None) -> str:
    machine = arch.lower() if arch else platform.machine().lower()
    return {
        "amd64": "x86_64",
        "x86_64": "x86_64",
        "aarch64": "aarch64",
        "arm64": "aarch64",
        "armv7l": "armv7l",
    }.get(machine, machine)


def resolve_platform_tag(
    platform_tag: str | None,
    manylinux: str | None,
    musllinux: str | None,
    arch: str | None,
) -> str:
    if platform_tag and (manylinux or musllinux):
        raise click.ClickException(
            "Use either --platform-tag or --manylinux/--musllinux"
        )
    if platform_tag and platform_tag.startswith("linux_"):
        raise click.ClickException(
            "Generic linux_* platform tags are not accepted by PyPI. "
            "Use --manylinux or --musllinux instead."
        )
    if platform_tag and _is_windows_target(platform_tag):
        raise click.ClickException("Windows targets are not supported")
    if manylinux:
        return f"{normalize_manylinux(manylinux)}_{resolve_arch(arch)}"
    if musllinux:
        return f"{normalize_musllinux(musllinux)}_{resolve_arch(arch)}"
    return platform_tag or default_platform_tag()


def resolve_pbs_target(
    pbs_target: str | None,
    platform_tag: str | None,
    manylinux: str | None,
    musllinux: str | None,
    arch: str | None,
) -> str:
    if pbs_target:
        if _is_windows_target(pbs_target):
            raise click.ClickException("Windows targets are not supported")
        return pbs_target

    resolved_arch = resolve_arch(arch)
    plat = platform_tag or ""

    if _is_windows_target(plat):
        raise click.ClickException("Windows targets are not supported")
    if manylinux or plat.startswith(("manylinux", "linux")):
        return f"{resolved_arch}-unknown-linux-gnu"
    if musllinux or plat.startswith("musllinux"):
        return f"{resolved_arch}-unknown-linux-musl"
    if plat.startswith("macosx") or platform.system() == "Darwin":
        return f"{resolved_arch}-apple-darwin"

    raise click.ClickException(
        "Unable to infer PBS target; use --pbs-target (macOS and Linux are supported)"
    )


def resolve_zig_target(
    zig_target: str | None,
    manylinux: str | None,
    musllinux: str | None,
    arch: str | None,
) -> str | None:
    if zig_target:
        if _is_windows_target(zig_target):
            raise click.ClickException("Windows targets are not supported")
        return zig_target
    resolved_arch = resolve_arch(arch)
    if manylinux:
        glibc = manylinux_glibc_version(manylinux)
        if not glibc:
            raise click.ClickException(f"Unsupported manylinux value: {manylinux}")
        return f"{resolved_arch}-linux-gnu.{glibc}"
    if musllinux:
        return f"{resolved_arch}-linux-musl"
    return None


def manylinux_glibc_version(value: str) -> str | None:
    normalized = normalize_manylinux(value)
    if normalized.startswith("manylinux_"):
        return normalized.split("_", 1)[1].replace("_", ".")
    if normalized == "manylinux2014":
        return "2.17"
    if normalized == "manylinux2010":
        return "2.12"
    if normalized == "manylinux1":
        return "2.5"
    return None


def normalize_manylinux(value: str) -> str:
    value = value.strip()
    if value.startswith("manylinux"):
        return value
    if value.isdigit():
        return f"manylinux{value}"
    if value.startswith("2_"):
        return f"manylinux_{value}"
    raise click.ClickException(f"Unrecognized manylinux value: {value}")


def normalize_musllinux(value: str) -> str:
    value = value.strip()
    if value.startswith("musllinux"):
        return value
    if value.startswith("1_"):
        return f"musllinux_{value}"
    raise click.ClickException(f"Unrecognized musllinux value: {value}")


GENERATED_STUB_MARKER = "# Generated by alloconda"


def is_generated_stub(path: Path) -> bool:
    """Return true when *path* is a stub written by alloconda."""
    try:
        with path.open("r", encoding="utf-8", errors="ignore") as handle:
            return handle.readline().startswith(GENERATED_STUB_MARKER)
    except OSError:
        return False


def find_generated_stub(lib_path: Path, module_name: str) -> Path | None:
    """Return the generated `.pyi` next to the built library, if present."""
    candidate = lib_path.parent / f"{module_name}.pyi"
    if candidate.is_file():
        return candidate
    return None


def write_py_typed(package_dir: Path) -> None:
    """Create the PEP 561 marker in *package_dir* when it is missing."""
    marker = package_dir / "py.typed"
    if not marker.exists():
        marker.write_text("")


def copy_generated_stub(
    stub_source: Path,
    package_dir: Path,
    module_name: str,
    *,
    force: bool = False,
) -> Path | None:
    """Install a generated stub into a package directory.

    Hand-written stubs (without alloconda's generated header) are preserved
    unless *force* is true. Installing a generated stub also adds the PEP 561
    ``py.typed`` marker when the package does not already have one.
    """
    if not stub_source.is_file():
        return None
    destination = package_dir / f"{module_name}.pyi"
    if destination.exists() and not force and not is_generated_stub(destination):
        out.verbose(f"Preserving existing stub: {destination}")
        return None
    destination.parent.mkdir(parents=True, exist_ok=True)
    shutil.copy2(stub_source, destination)
    write_py_typed(package_dir)
    return destination


def write_init_py(package_dir: Path, module_name: str, force: bool) -> None:
    init_path = package_dir / "__init__.py"
    content = init_path.read_text() if init_path.exists() else ""

    if content.strip() and "Generated by alloconda" not in content and not force:
        out.dim("Skipping existing __init__.py (use --force-init to overwrite)")
        out.verbose_detail("path", init_path)
        return

    out.verbose(f"Writing __init__.py to {init_path}")
    init_body = f"""# Generated by alloconda
from . import {module_name} as _mod
from .{module_name} import *

__doc__ = _mod.__doc__

if hasattr(_mod, "__all__"):
    __all__ = _mod.__all__
"""
    init_path.write_text(init_body)


def build_extension(
    *,
    release: bool,
    optimize: str | None,
    module_name: str | None,
    lib_path: Path | None,
    package_dir: Path | None,
    ext_suffix: str | None,
    zig_target: str | None,
    python_include: str | None,
    build_step: str | None,
    no_init: bool,
    force_init: bool,
    skip_build: bool = False,
    workdir: Path | None = None,
    use_pypi_zig: bool = False,
    abi3: bool = False,
    abi3_version: str | None = None,
) -> Path:
    build_root = workdir or Path.cwd()

    with out.verbose_section("Building extension"):
        if out.is_verbose():
            config_items = [
                ("release", release),
                ("optimize", optimize or "default"),
                ("zig_target", zig_target or "host"),
                ("python_include", python_include or "default"),
                ("build_step", build_step or "default"),
                ("workdir", build_root),
                ("abi3", abi3),
                ("abi3_version", abi3_version or DEFAULT_ABI3_MIN_VERSION),
            ]
            for key, value in config_items:
                out.verbose_detail(key, value)

        if not skip_build:
            run_zig_build(
                release,
                zig_target,
                python_include,
                build_step=build_step,
                optimize=optimize,
                workdir=build_root,
                use_pypi_zig=use_pypi_zig,
                abi3=abi3,
                abi3_version=abi3_version,
            )
        else:
            out.verbose("Skipping build (--skip-build)")

        lib_suffix = lib_suffix_for_target(zig_target, None)
        lib_path = resolve_library_path(
            lib_path,
            base_dir=build_root,
            lib_suffix=lib_suffix,
        )
        if module_name is None:
            module_name = detect_module_name(lib_path)

        package_dir = resolve_package_dir(package_dir, base_dir=build_root)
        suffix = resolve_extension_suffix(ext_suffix, abi3=abi3)
        dst = package_dir / f"{module_name}{suffix}"

        out.step(f"Installing {lib_path.name} → {out.path_style(dst)}")
        out.verbose_detail("source", lib_path)
        out.verbose_detail("destination", dst)
        shutil.copy2(lib_path, dst)

        stub_source = find_generated_stub(lib_path, module_name)
        if stub_source is not None:
            installed_stub = copy_generated_stub(stub_source, package_dir, module_name)
            if installed_stub is not None:
                out.verbose(f"Installed type stub: {installed_stub}")

        if not no_init:
            write_init_py(package_dir, module_name, force_init)

    return dst
