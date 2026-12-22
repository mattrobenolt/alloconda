from __future__ import annotations

import tempfile
import zipfile
from pathlib import Path
from typing import Any

from .cli_helpers import (
    build_extension,
    config_list,
    find_project_dir,
    normalize_dist_name,
    normalize_optimize_mode,
    parse_abi3_setting,
    read_project_metadata,
    read_tool_alloconda,
    resolve_abi3_min_version,
    resolve_package_dir,
    resolve_python_version_value,
)
from .sdist_builder import build_sdist as build_sdist_archive
from .wheel_builder import (
    build_wheel as build_wheel_impl,
)
from .wheel_builder import (
    copy_license_files,
    format_metadata,
    format_wheel_tags,
    resolve_wheel_tags,
    write_record,
)


def build_wheel(
    wheel_directory: str,
    config_settings: dict[str, Any] | None = None,
    metadata_directory: str | None = None,
) -> str:
    settings = _normalize_config_settings(config_settings)
    project_dir = _resolve_project_dir(settings.get("project-dir"))
    tool_config = read_tool_alloconda(project_dir)
    settings = _merge_config(tool_config, settings)
    release = _resolve_release(settings, default_release=True)
    python_version = resolve_python_version_value(settings.get("python-version"))
    abi3, abi3_setting_version = parse_abi3_setting(settings.get("abi3"))
    abi3_min_version = None
    if abi3:
        abi3_min_version = resolve_abi3_min_version(
            _string_setting(settings, "abi3-version") or abi3_setting_version,
            python_version,
        )
    wheel_path = build_wheel_impl(
        release=release,
        optimize=_resolve_optimize(settings, release),
        zig_target=settings.get("zig-target"),
        lib_path=_path_setting(settings, "lib"),
        module_name=settings.get("module-name"),
        package_dir=_path_setting(settings, "package-dir"),
        python_version=python_version,
        pbs_target=settings.get("pbs-target"),
        python_cache=_path_setting(settings, "python-cache"),
        ext_suffix=settings.get("ext-suffix"),
        out_dir=Path(wheel_directory),
        project_dir=project_dir,
        python_tag=settings.get("python-tag"),
        abi_tag=settings.get("abi-tag"),
        platform_tag=settings.get("platform-tag"),
        manylinux=settings.get("manylinux"),
        musllinux=settings.get("musllinux"),
        arch=settings.get("arch"),
        build_step=_string_setting(settings, "build-step"),
        no_init=_bool_setting(settings, "no-init", False),
        force_init=_bool_setting(settings, "force-init", False),
        skip_build=_bool_setting(settings, "skip-build", False),
        include=config_list(settings, "include"),
        exclude=config_list(settings, "exclude"),
        fetch=_bool_setting(settings, "fetch", True),
        use_pypi_zig=_bool_setting(settings, "use-pypi-zig", False),
        abi3=abi3,
        abi3_version=abi3_min_version,
    )
    return wheel_path.name


def build_editable(
    wheel_directory: str,
    config_settings: dict[str, Any] | None = None,
    metadata_directory: str | None = None,
) -> str:
    settings = _normalize_config_settings(config_settings)
    project_dir = _resolve_project_dir(settings.get("project-dir"))
    tool_config = read_tool_alloconda(project_dir)
    settings = _merge_config(tool_config, settings)
    package_dir = _resolve_package_dir(settings.get("package-dir"), project_dir)
    abi3, abi3_min_version = _resolve_abi3(settings)

    release = _resolve_release(settings, default_release=True)
    build_extension(
        release=release,
        optimize=_resolve_optimize(settings, release),
        module_name=settings.get("module-name"),
        lib_path=_path_setting(settings, "lib"),
        package_dir=package_dir,
        ext_suffix=settings.get("ext-suffix"),
        zig_target=settings.get("zig-target"),
        python_include=settings.get("python-include"),
        build_step=_string_setting(settings, "build-step"),
        no_init=_bool_setting(settings, "no-init", False),
        force_init=_bool_setting(settings, "force-init", False),
        skip_build=_bool_setting(settings, "skip-build", False),
        workdir=project_dir,
        use_pypi_zig=_bool_setting(settings, "use-pypi-zig", False),
        abi3=abi3,
        abi3_version=abi3_min_version,
    )

    metadata = read_project_metadata(project_dir, package_dir)
    tags = resolve_wheel_tags(
        python_tag=settings.get("python-tag"),
        abi_tag=settings.get("abi-tag"),
        platform_tag=settings.get("platform-tag"),
        manylinux=settings.get("manylinux"),
        musllinux=settings.get("musllinux"),
        arch=settings.get("arch"),
        abi3=abi3,
        abi3_min_version=abi3_min_version,
    )

    dist_name = normalize_dist_name(metadata.name)
    wheel_name = f"{dist_name}-{metadata.version}-{tags.python_tag}-{tags.abi_tag}-{tags.platform_tag}.whl"
    wheel_path = Path(wheel_directory) / wheel_name

    _write_editable_wheel(
        wheel_path, metadata, dist_name, tags, project_dir, package_dir
    )
    return wheel_path.name


def prepare_metadata_for_build_wheel(
    metadata_directory: str,
    config_settings: dict[str, Any] | None = None,
) -> str:
    settings = _normalize_config_settings(config_settings)
    project_dir = _resolve_project_dir(settings.get("project-dir"))
    tool_config = read_tool_alloconda(project_dir)
    settings = _merge_config(tool_config, settings)
    package_dir = _resolve_package_dir(settings.get("package-dir"), project_dir)
    abi3, abi3_min_version = _resolve_abi3(settings)
    tags = resolve_wheel_tags(
        python_tag=settings.get("python-tag"),
        abi_tag=settings.get("abi-tag"),
        platform_tag=settings.get("platform-tag"),
        manylinux=settings.get("manylinux"),
        musllinux=settings.get("musllinux"),
        arch=settings.get("arch"),
        abi3=abi3,
        abi3_min_version=abi3_min_version,
    )
    metadata = read_project_metadata(project_dir, package_dir)
    dist_name = normalize_dist_name(metadata.name)
    dist_info = f"{dist_name}-{metadata.version}.dist-info"
    out_dir = Path(metadata_directory) / dist_info
    out_dir.mkdir(parents=True, exist_ok=True)
    (out_dir / "METADATA").write_text(format_metadata(metadata))
    (out_dir / "WHEEL").write_text(
        format_wheel_tags(
            tags.python_tag,
            tags.abi_tag,
            tags.platform_tag,
            root_is_purelib=False,
        )
    )
    copy_license_files(metadata, out_dir)
    return dist_info


prepare_metadata_for_build_editable = prepare_metadata_for_build_wheel


def build_sdist(
    sdist_directory: str,
    config_settings: dict[str, Any] | None = None,
) -> str:
    settings = _normalize_config_settings(config_settings)
    project_dir = _resolve_project_dir(settings.get("project-dir"))
    if not (project_dir / "pyproject.toml").is_file():
        raise ValueError(
            f"pyproject.toml not found in project directory: {project_dir}"
        )
    tool_config = read_tool_alloconda(project_dir)
    settings = _merge_config(tool_config, settings)
    archive_path = build_sdist_archive(
        out_dir=Path(sdist_directory),
        project_dir=project_dir,
        package_dir=_path_setting(settings, "package-dir"),
        include=config_list(settings, "include"),
        exclude=config_list(settings, "exclude"),
    )
    return archive_path.name


def get_requires_for_build_wheel(
    config_settings: dict[str, Any] | None = None,
) -> list[str]:
    return []


def get_requires_for_build_editable(
    config_settings: dict[str, Any] | None = None,
) -> list[str]:
    return []


def get_requires_for_build_sdist(
    config_settings: dict[str, Any] | None = None,
) -> list[str]:
    return []


def _write_editable_wheel(
    wheel_path: Path,
    metadata,
    dist_name: str,
    tags,
    project_dir: Path,
    package_dir: Path,
) -> None:
    dist_info = f"{dist_name}-{metadata.version}.dist-info"
    pth_root = project_dir if package_dir == project_dir else package_dir.parent
    with tempfile.TemporaryDirectory() as tmp:
        staging = Path(tmp)
        dist_info_dir = staging / dist_info
        dist_info_dir.mkdir()

        (dist_info_dir / "METADATA").write_text(format_metadata(metadata))
        (dist_info_dir / "WHEEL").write_text(
            format_wheel_tags(
                tags.python_tag,
                tags.abi_tag,
                tags.platform_tag,
                root_is_purelib=True,
            )
        )

        (staging / f"{dist_name}.pth").write_text(str(pth_root.resolve()) + "\n")
        copy_license_files(metadata, dist_info_dir)

        write_record(staging, dist_info_dir)

        with zipfile.ZipFile(wheel_path, "w", compression=zipfile.ZIP_DEFLATED) as zf:
            for path in sorted(staging.rglob("*")):
                if path.is_file():
                    zf.write(path, path.relative_to(staging).as_posix())


def _resolve_project_dir(setting: str | None) -> Path:
    if setting:
        return Path(setting).resolve()
    return find_project_dir(Path.cwd()) or Path.cwd()


def _resolve_package_dir(setting: str | None, project_dir: Path) -> Path:
    if setting:
        return Path(setting)
    return resolve_package_dir(None, base_dir=project_dir)


def _normalize_config_settings(
    config_settings: dict[str, Any] | None,
) -> dict[str, Any]:
    if not config_settings:
        return {}
    normalized = {}
    for key, value in config_settings.items():
        normalized[key.lstrip("-").replace("_", "-")] = value
    return normalized


def _merge_config(base: dict[str, Any], overrides: dict[str, Any]) -> dict[str, Any]:
    merged = dict(base)
    merged.update(overrides)
    return merged


def _bool_setting(settings: dict[str, Any], key: str, default: bool) -> bool:
    value = settings.get(key, default)
    if isinstance(value, list):
        if not value:
            return default
        value = value[-1]
    if isinstance(value, str):
        if value == "":
            return True
        return value.lower() in {"1", "true", "yes", "on"}
    return bool(value)


def _path_setting(settings: dict[str, Any], key: str) -> Path | None:
    value = settings.get(key)
    if isinstance(value, list):
        if not value:
            return None
        value = value[-1]
    if value:
        return Path(value)
    return None


def _string_setting(settings: dict[str, Any], key: str) -> str | None:
    value = settings.get(key)
    if isinstance(value, list):
        if not value:
            return None
        value = value[-1]
    if value is None:
        return None
    return str(value)


def _resolve_abi3(settings: dict[str, Any]) -> tuple[bool, str | None]:
    abi3, abi3_setting_version = parse_abi3_setting(settings.get("abi3"))
    if not abi3:
        return False, None
    abi3_version = _string_setting(settings, "abi3-version") or abi3_setting_version
    python_version = settings.get("python-version")
    if isinstance(python_version, list):
        python_version = python_version[0] if len(python_version) == 1 else None
    elif not isinstance(python_version, str):
        python_version = None
    return True, resolve_abi3_min_version(abi3_version, python_version)


def _resolve_release(settings: dict[str, Any], default_release: bool) -> bool:
    debug = _bool_setting(settings, "debug", False)
    if debug:
        return False
    return _bool_setting(settings, "release", default_release)


def _resolve_optimize(settings: dict[str, Any], release: bool) -> str | None:
    if not release:
        return "debug"
    value = _string_setting(settings, "optimize")
    if value is None:
        return None
    return normalize_optimize_mode(value)
