"""Tests for PEP 639 license metadata support."""

from __future__ import annotations

import json
import tarfile
import zipfile
from pathlib import Path

import pytest

from alloconda.build_backend import (
    build_editable,
    build_sdist,
    prepare_metadata_for_build_wheel,
)
from alloconda.cli_helpers import ProjectMetadata, read_project_metadata
from alloconda.wheel_builder import (
    WheelOptions,
    assemble_wheel,
    copy_license_files,
    format_metadata,
)


def write_pyproject(
    root: Path,
    project_lines: list[str],
    tool_config: str = "",
) -> None:
    root.mkdir(parents=True, exist_ok=True)
    text = '[project]\nname = "demo"\nversion = "1.0.0"\n'
    text += "".join(line + "\n" for line in project_lines)
    if tool_config:
        text += "\n[tool.alloconda]\n" + tool_config
    (root / "pyproject.toml").write_text(text)


def write_files(root: Path, files: dict[str, str | bytes]) -> None:
    for rel_path, content in files.items():
        path = root / rel_path
        path.parent.mkdir(parents=True, exist_ok=True)
        if isinstance(content, bytes):
            path.write_bytes(content)
        else:
            path.write_text(content)


def assemble_demo_wheel(
    root: Path,
    out_dir: Path,
    tmp_path: Path,
) -> Path:
    metadata = read_project_metadata(root, root / "demo")
    lib_path = tmp_path / "libdemo.so"
    lib_path.write_bytes(b"fake library")
    out_dir.mkdir(parents=True, exist_ok=True)
    return assemble_wheel(
        lib_path=lib_path,
        module_name="demo",
        package_dir=root / "demo",
        metadata=metadata,
        opts=WheelOptions(
            python_tag="cp315",
            abi_tag="cp315",
            platform_tag="manylinux_2_28_x86_64",
            ext_suffix=".so",
            out_dir=out_dir,
            no_init=True,
            force_init=False,
            include=None,
            exclude=None,
        ),
    )


def test_consumer_license_expression_and_files_in_wheel(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(
        root,
        [
            'description = "Demo"',
            'license = "BSD-3-Clause AND Apache-2.0"',
            'license-files = ["LICENSE", "LICENSE.Apache", "NOTICE"]',
        ],
    )
    write_files(
        root,
        {
            "LICENSE": "BSD 3-Clause License\n",
            "LICENSE.Apache": "Apache License 2.0\n",
            "NOTICE": "Demo NOTICE\n",
            "demo/__init__.py": '"""Demo."""\n',
        },
    )

    metadata = read_project_metadata(root, root / "demo")
    assert metadata.license is None
    assert metadata.license_expression == "BSD-3-Clause AND Apache-2.0"
    assert metadata.license_files == ["LICENSE", "LICENSE.Apache", "NOTICE"]
    assert metadata.project_root == root.resolve()

    wheel_path = assemble_demo_wheel(root, tmp_path / "dist", tmp_path)
    dist_info = "demo-1.0.0.dist-info"

    with zipfile.ZipFile(wheel_path) as zf:
        names = set(zf.namelist())
        metadata_text = zf.read(f"{dist_info}/METADATA").decode()
        record_text = zf.read(f"{dist_info}/RECORD").decode()
        for rel_path in ("LICENSE", "LICENSE.Apache", "NOTICE"):
            wheel_rel = f"{dist_info}/licenses/{rel_path}"
            assert wheel_rel in names
            assert zf.read(wheel_rel).decode() == (root / rel_path).read_text()
            assert f"{wheel_rel}," in record_text

    lines = metadata_text.splitlines()
    assert lines[0] == "Metadata-Version: 2.4"
    assert "License-Expression: BSD-3-Clause AND Apache-2.0" in lines
    assert [line for line in lines if line.startswith("License:")] == []
    assert [line for line in lines if line.startswith("License-File:")] == [
        "License-File: LICENSE",
        "License-File: LICENSE.Apache",
        "License-File: NOTICE",
    ]


def test_nested_glob_and_subdirectory_preservation(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(
        root,
        [
            'license = "MIT"',
            'license-files = ["licenses/LICENSE.MIT", "LICEN[CS]E*", "LICENSE", "**/COPYING.txt"]',
        ],
    )
    write_files(
        root,
        {
            "LICENSE": "root license",
            "LICENSE.Apache": "apache license",
            "licenses/LICENSE.MIT": "mit license",
            "licenses/sub/COPYING.txt": "copying notice",
            "demo/__init__.py": "",
        },
    )

    metadata = read_project_metadata(root, root / "demo")
    assert metadata.license_files == [
        "LICENSE",
        "LICENSE.Apache",
        "licenses/LICENSE.MIT",
        "licenses/sub/COPYING.txt",
    ]

    wheel_path = assemble_demo_wheel(root, tmp_path / "dist", tmp_path)
    dist_info = "demo-1.0.0.dist-info"
    with zipfile.ZipFile(wheel_path) as zf:
        names = set(zf.namelist())
        assert f"{dist_info}/licenses/licenses/LICENSE.MIT" in names
        assert (
            zf.read(f"{dist_info}/licenses/licenses/LICENSE.MIT").decode()
            == "mit license"
        )
        assert f"{dist_info}/licenses/licenses/sub/COPYING.txt" in names
        assert (
            zf.read(f"{dist_info}/licenses/licenses/sub/COPYING.txt").decode()
            == "copying notice"
        )
        metadata_text = zf.read(f"{dist_info}/METADATA").decode()
    assert "License-File: licenses/LICENSE.MIT" in metadata_text
    assert "License-File: licenses/sub/COPYING.txt" in metadata_text


def test_license_glob_question_and_recursive_wildcards(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['license-files = ["LICENSE.?IT", "**/NOTICE*"]'])
    write_files(
        root,
        {
            "LICENSE.MIT": "mit",
            "LICENSE.XIT": "other",
            "sub/NOTICE": "notice",
            "sub/deep/NOTICE.txt": "nested notice",
            "sub/OTHER.txt": "not a license",
        },
    )

    metadata = read_project_metadata(root, None)
    assert metadata.license_files == [
        "LICENSE.MIT",
        "LICENSE.XIT",
        "sub/NOTICE",
        "sub/deep/NOTICE.txt",
    ]


@pytest.mark.parametrize(
    ("project_lines", "has_expression"),
    [
        (['license = "MIT"', "license-files = []"], True),
        (["license-files = []"], False),
    ],
)
def test_empty_license_files_yields_metadata_2_4_without_license_files(
    tmp_path: Path, project_lines: list[str], has_expression: bool
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, project_lines)
    write_files(root, {"demo/__init__.py": ""})

    metadata = read_project_metadata(root, root / "demo")
    assert metadata.license_files == []
    metadata_text = format_metadata(metadata)
    lines = metadata_text.splitlines()
    assert lines[0] == "Metadata-Version: 2.4"
    assert [line for line in lines if line.startswith("License-File:")] == []
    if has_expression:
        assert "License-Expression: MIT" in lines
    else:
        assert not any(
            line.startswith(("License:", "License-Expression:")) for line in lines
        )

    wheel_path = assemble_demo_wheel(root, tmp_path / "dist", tmp_path)
    with zipfile.ZipFile(wheel_path) as zf:
        assert not any(
            name.startswith("demo-1.0.0.dist-info/licenses/") for name in zf.namelist()
        )


@pytest.mark.parametrize(
    "pattern",
    [
        "../LICENSE",
        "/LICENSE",
        "licenses\\LICENSE",
        "C:/LICENSE",
        "LICEN[SE",
        "LICEN{CSE*",
        "",
        "a//b",
    ],
)
def test_invalid_license_files_patterns_raise(tmp_path: Path, pattern: str) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [f"license-files = [{json.dumps(pattern)}]"])
    write_files(root, {"LICENSE": "MIT"})

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    assert "license-files" in str(exc_info.value)


@pytest.mark.parametrize(
    "raw_value",
    ['"LICENSE"', "[123]", '["LICENSE", 42]', "{ a = 1 }"],
)
def test_license_files_must_be_array_of_strings(tmp_path: Path, raw_value: str) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [f"license-files = {raw_value}"])
    write_files(root, {"LICENSE": "MIT"})

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    assert "license-files" in str(exc_info.value)


def test_unmatched_license_files_pattern_raises(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['license-files = ["MISSING*"]'])
    write_files(root, {"LICENSE": "MIT"})

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    message = str(exc_info.value)
    assert "license-files" in message
    assert "MISSING*" in message
    assert "did not match" in message


def test_license_file_symlink_escape_is_rejected(tmp_path: Path) -> None:
    outside = tmp_path / "outside.txt"
    outside.write_text("outside the project\n")
    root = tmp_path / "project"
    write_pyproject(root, ['license-files = ["LICENSE"]'])
    root.mkdir(parents=True, exist_ok=True)
    (root / "LICENSE").symlink_to(outside)

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    message = str(exc_info.value)
    assert "license-files" in message
    assert "outside the project root" in message


def test_license_file_non_utf8_content_raises(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['license-files = ["LICENSE"]'])
    write_files(root, {"LICENSE": b"\xff\xfe\x00"})

    with pytest.raises(ValueError) as exc_info:
        read_project_metadata(root, None)
    message = str(exc_info.value)
    assert "LICENSE" in message
    assert "UTF-8" in message


@pytest.mark.parametrize(
    ("license_toml", "expected_license"),
    [
        ('license = { text = "MIT License" }', "MIT License"),
        ('license = { file = "LICENSE" }', "See LICENSE"),
    ],
)
def test_legacy_license_table_keeps_metadata_2_1(
    tmp_path: Path, license_toml: str, expected_license: str
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [license_toml])

    metadata = read_project_metadata(root, None)
    assert metadata.license == expected_license
    assert metadata.license_expression is None
    assert metadata.license_files is None

    metadata_text = format_metadata(metadata)
    lines = metadata_text.splitlines()
    assert lines[0] == "Metadata-Version: 2.1"
    assert f"License: {expected_license}" in lines
    assert not any(
        line.startswith(("License-Expression:", "License-File:")) for line in lines
    )


def test_legacy_license_table_with_license_files_uses_metadata_2_4(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_pyproject(
        root,
        ['license = { text = "MIT License" }', 'license-files = ["LICENSE"]'],
    )
    write_files(root, {"LICENSE": "MIT"})

    metadata = read_project_metadata(root, None)
    assert metadata.license == "MIT License"
    assert metadata.license_expression is None
    assert metadata.license_files == ["LICENSE"]

    lines = format_metadata(metadata).splitlines()
    assert lines[0] == "Metadata-Version: 2.4"
    assert "License: MIT License" in lines
    assert "License-File: LICENSE" in lines
    assert not any(line.startswith("License-Expression:") for line in lines)


def test_license_expression_without_license_files_uses_metadata_2_4(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['license = "MIT"'])

    metadata = read_project_metadata(root, None)
    assert metadata.license_expression == "MIT"
    assert metadata.license_files is None
    lines = format_metadata(metadata).splitlines()
    assert lines[0] == "Metadata-Version: 2.4"
    assert "License-Expression: MIT" in lines
    assert not any(line.startswith("License-File:") for line in lines)


def test_project_without_license_keeps_metadata_2_1(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, [])

    metadata = read_project_metadata(root, None)
    lines = format_metadata(metadata).splitlines()
    assert lines[0] == "Metadata-Version: 2.1"
    assert not any(line.startswith("License") for line in lines)


def test_format_metadata_never_emits_legacy_license_with_expression() -> None:
    metadata = ProjectMetadata(
        name="demo",
        version="1.0.0",
        summary=None,
        license="Legacy text",
        classifiers=[],
        requires_python=None,
        dependencies=[],
        license_expression="MIT",
        license_files=["LICENSE"],
        project_root=Path("/tmp/project"),
    )

    lines = format_metadata(metadata).splitlines()
    assert lines[0] == "Metadata-Version: 2.4"
    assert "License-Expression: MIT" in lines
    assert "License-File: LICENSE" in lines
    assert not any(line.startswith("License:") for line in lines)


def test_no_pyproject_fallback_keeps_new_fields_none(tmp_path: Path) -> None:
    package_dir = tmp_path / "package"
    package_dir.mkdir()

    metadata = read_project_metadata(None, package_dir)
    assert metadata.name == "package"
    assert metadata.license_expression is None
    assert metadata.license_files is None
    assert metadata.project_root is None


def test_missing_license_file_at_copy_time_raises(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['license-files = ["LICENSE"]'])
    write_files(root, {"LICENSE": "MIT"})
    metadata = read_project_metadata(root, None)
    dist_info = tmp_path / "demo-1.0.0.dist-info"
    dist_info.mkdir()
    (root / "LICENSE").unlink()

    with pytest.raises(ValueError) as exc_info:
        copy_license_files(metadata, dist_info)
    message = str(exc_info.value)
    assert "LICENSE" in message
    assert "missing" in message


def test_prepare_metadata_includes_license_files(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(
        root,
        ['license = "MIT"', 'license-files = ["LICENSE", "licenses/LICENSE.MIT"]'],
    )
    write_files(
        root,
        {
            "LICENSE": "root license\n",
            "licenses/LICENSE.MIT": "mit license\n",
            "demo/__init__.py": "",
        },
    )
    metadata_dir = tmp_path / "metadata"
    metadata_dir.mkdir()

    dist_info = prepare_metadata_for_build_wheel(
        str(metadata_dir),
        {"project-dir": str(root), "package-dir": str(root / "demo")},
    )

    assert dist_info == "demo-1.0.0.dist-info"
    out_dir = metadata_dir / dist_info
    metadata_text = (out_dir / "METADATA").read_text()
    assert metadata_text.startswith("Metadata-Version: 2.4\n")
    assert "License-Expression: MIT\n" in metadata_text
    assert "License-File: LICENSE\n" in metadata_text
    assert "License-File: licenses/LICENSE.MIT\n" in metadata_text
    assert (out_dir / "licenses" / "LICENSE").read_text() == "root license\n"
    assert (
        out_dir / "licenses" / "licenses" / "LICENSE.MIT"
    ).read_text() == "mit license\n"


def test_editable_wheel_includes_license_files(tmp_path: Path) -> None:
    root = tmp_path / "project"
    write_pyproject(root, ['license = "MIT"', 'license-files = ["LICENSE"]'])
    write_files(root, {"LICENSE": "root license\n", "demo/__init__.py": ""})
    lib_path = tmp_path / "libdemo.bin"
    lib_path.write_bytes(b"fake library")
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
        },
    )

    dist_info = "demo-1.0.0.dist-info"
    with zipfile.ZipFile(out_dir / wheel_name) as zf:
        names = set(zf.namelist())
        assert f"{dist_info}/licenses/LICENSE" in names
        assert zf.read(f"{dist_info}/licenses/LICENSE").decode() == "root license\n"
        metadata_text = zf.read(f"{dist_info}/METADATA").decode()
        record_text = zf.read(f"{dist_info}/RECORD").decode()
    assert metadata_text.startswith("Metadata-Version: 2.4\n")
    assert "License-Expression: MIT\n" in metadata_text
    assert "License-File: LICENSE\n" in metadata_text
    assert f"{dist_info}/licenses/LICENSE," in record_text


def test_sdist_includes_matched_license_files_even_when_excluded(
    tmp_path: Path,
) -> None:
    root = tmp_path / "project"
    write_pyproject(
        root,
        [
            'license = "MIT"',
            'license-files = ["LICENSE", "licenses/LICENSE.MIT", ".direnv/LEGAL"]',
        ],
        tool_config='exclude = ["LICENSE", "licenses/*", "ignore.txt"]\n',
    )
    write_files(
        root,
        {
            "LICENSE": "root license\n",
            "licenses/LICENSE.MIT": "mit license\n",
            ".direnv/LEGAL": "direnv legal\n",
            "ignore.txt": "ignored\n",
            "demo/__init__.py": "",
        },
    )
    sdist_dir = tmp_path / "dist"
    sdist_dir.mkdir()

    archive_name = build_sdist(str(sdist_dir), {"project-dir": str(root)})

    with tarfile.open(sdist_dir / archive_name, "r:gz") as tf:
        members = {member.name: member for member in tf.getmembers()}

        def read_member(name: str) -> str:
            member = members[name]
            fileobj = tf.extractfile(member)
            assert fileobj is not None
            return fileobj.read().decode()

        prefix = "demo-1.0.0"
        assert f"{prefix}/LICENSE" in members
        assert read_member(f"{prefix}/LICENSE") == "root license\n"
        assert f"{prefix}/licenses/LICENSE.MIT" in members
        assert read_member(f"{prefix}/licenses/LICENSE.MIT") == "mit license\n"
        assert f"{prefix}/.direnv/LEGAL" in members
        assert read_member(f"{prefix}/.direnv/LEGAL") == "direnv legal\n"
        assert f"{prefix}/pyproject.toml" in members
        assert f"{prefix}/demo/__init__.py" in members
        assert f"{prefix}/ignore.txt" not in members
