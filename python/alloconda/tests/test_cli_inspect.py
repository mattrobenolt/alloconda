"""Tests for ``alloconda inspect`` wheel validation."""

from __future__ import annotations

import base64
import hashlib
import json
import zipfile
from pathlib import Path

import pytest
from click.testing import CliRunner

from alloconda.cli_inspect import (
    inspect,
    inspect_wheel,
    parse_wheel_filename,
)

DIST_INFO = "demo-1.0.dist-info"
WHEEL_FILENAME = "demo-1.0-cp314-cp314-manylinux_2_28_aarch64.whl"
TAG = "cp314-cp314-manylinux_2_28_aarch64"
METADATA = "Metadata-Version: 2.1\nName: demo\nVersion: 1.0\n\n"
WHEEL = f"Wheel-Version: 1.0\nGenerator: test\nRoot-Is-Purelib: false\nTag: {TAG}\n"

BACKWARD_COMPATIBLE_KEYS = {
    "extension_suffix",
    "wheel",
    "dist_info_dir",
    "dist_info_files",
    "extension_files",
    "metadata",
    "wheel_tags",
    "filename_tags",
    "valid",
    "errors",
}


def _record_hash(data: bytes) -> str:
    digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest())
    return "sha256=" + digest.rstrip(b"=").decode("ascii")


def _default_files() -> dict[str, bytes]:
    return {
        "demo/__init__.py": b"",
        "demo/_demo.cpython-314-aarch64-linux-gnu.so": b"\x7fELF",
        f"{DIST_INFO}/METADATA": METADATA.encode(),
        f"{DIST_INFO}/WHEEL": WHEEL.encode(),
    }


def _write_wheel(
    directory: Path,
    files: dict[str, bytes] | None = None,
    *,
    extra_archive: dict[str, bytes] | None = None,
    record_rows: list[tuple[str, str, str]] | None = None,
    record_text: str | None = None,
    wheel_name: str = WHEEL_FILENAME,
    include_record: bool = True,
) -> Path:
    wheel_files = dict(files if files is not None else _default_files())
    if record_rows is None and record_text is None:
        record_rows = [
            (name, _record_hash(data), str(len(data)))
            for name, data in wheel_files.items()
        ]
        record_rows.append((f"{DIST_INFO}/RECORD", "", ""))

    archive_entries = dict(wheel_files)
    if extra_archive:
        archive_entries.update(extra_archive)
    if include_record:
        if record_text is not None:
            record_data = record_text.encode()
        else:
            rows = record_rows or []
            record_data = ("\n".join(",".join(row) for row in rows) + "\n").encode()
        archive_entries[f"{DIST_INFO}/RECORD"] = record_data

    wheel_path = directory / wheel_name
    with zipfile.ZipFile(wheel_path, "w", zipfile.ZIP_DEFLATED) as zf:
        for name, data in archive_entries.items():
            zf.writestr(name, data)
    return wheel_path


def test_valid_wheel_passes_validation(tmp_path: Path) -> None:
    wheel = _write_wheel(tmp_path)

    result = inspect_wheel(wheel, verify=True)

    assert result["valid"] is True
    assert result["errors"] == []
    assert result["warnings"] == []
    assert result["record_verified"] is True
    assert result["record_entries"] == 5
    assert result["dist_info_dir"] == DIST_INFO
    metadata = result["metadata"]
    assert metadata is not None
    assert metadata["Name"] == "demo"
    assert result["wheel_tags"] == [TAG]
    assert result["filename_tags"]["distribution"] == "demo"
    assert result["extension_files"] == ["demo/_demo.cpython-314-aarch64-linux-gnu.so"]
    assert result["extension_suffix"] == ".cpython-314-aarch64-linux-gnu.so"


def test_valid_wheel_cli_human_and_json_output(tmp_path: Path) -> None:
    wheel = _write_wheel(tmp_path)
    runner = CliRunner()

    human = runner.invoke(inspect, [str(wheel)])
    assert human.exit_code == 0, human.output
    assert "Wheel is valid" in human.output
    assert "Name: demo" in human.output
    assert "Version: 1.0" in human.output
    assert "RECORD verified: yes" in human.output

    json_result = runner.invoke(inspect, [str(wheel), "--json"])
    assert json_result.exit_code == 0, json_result.output
    payload = json.loads(json_result.output)
    assert isinstance(payload, dict)
    assert BACKWARD_COMPATIBLE_KEYS <= set(payload)
    assert {"warnings", "record_entries", "record_verified"} <= set(payload)
    assert payload["valid"] is True
    assert payload["metadata"]["Name"] == "demo"
    assert payload["record_verified"] is True


def test_cross_target_wheel_reports_wheel_extension_suffix(
    tmp_path: Path, monkeypatch: pytest.MonkeyPatch
) -> None:
    # Simulate inspecting an x86_64 wheel on an aarch64 host.
    monkeypatch.setattr(
        "alloconda.cli_inspect.get_extension_suffix",
        lambda: ".cpython-315-aarch64-linux-gnu.so",
    )
    x86_tag = "cp315-cp315-manylinux_2_28_x86_64"
    x86_extension = "demo/_demo.cpython-315-x86_64-linux-gnu.so"
    files = {
        "demo/__init__.py": b"",
        x86_extension: b"\x7fELF",
        f"{DIST_INFO}/METADATA": METADATA.encode(),
        f"{DIST_INFO}/WHEEL": (
            "Wheel-Version: 1.0\n"
            "Generator: test\n"
            "Root-Is-Purelib: false\n"
            f"Tag: {x86_tag}\n"
        ).encode(),
    }
    wheel = _write_wheel(
        tmp_path,
        files,
        wheel_name="demo-1.0-cp315-cp315-manylinux_2_28_x86_64.whl",
    )

    result = inspect_wheel(wheel, verify=True)

    assert result["valid"] is True
    assert result["extension_files"] == [x86_extension]
    assert result["extension_suffix"] == ".cpython-315-x86_64-linux-gnu.so"

    human = CliRunner().invoke(inspect, [str(wheel)])
    assert human.exit_code == 0, human.output
    assert "Extension suffix: .cpython-315-x86_64-linux-gnu.so" in human.output
    assert "aarch64" not in human.output

    as_json = CliRunner().invoke(inspect, [str(wheel), "--json"])
    assert as_json.exit_code == 0, as_json.output
    payload = json.loads(as_json.output)
    assert payload["extension_suffix"] == ".cpython-315-x86_64-linux-gnu.so"


def test_multiple_wheels_json_remains_a_list(tmp_path: Path) -> None:
    wheel_a = _write_wheel(tmp_path)
    second = tmp_path / "second"
    second.mkdir()
    wheel_b = _write_wheel(
        second,
        wheel_name="demo-1.0-cp313-cp313-manylinux_2_28_aarch64.whl",
    )

    result = CliRunner().invoke(inspect, [str(wheel_a), str(wheel_b), "--json"])

    assert result.exit_code == 0, result.output
    payload = json.loads(result.output)
    assert isinstance(payload, list)
    assert len(payload) == 2
    assert all(BACKWARD_COMPATIBLE_KEYS <= set(item) for item in payload)
    assert payload[0]["valid"] is True
    assert payload[1]["valid"] is False
    assert "filename tag missing from WHEEL tags" in payload[1]["errors"]


def test_record_hash_mismatch_is_reported(tmp_path: Path) -> None:
    files = _default_files()
    files["demo/data.txt"] = b"abc"
    rows = [(name, _record_hash(data), str(len(data))) for name, data in files.items()]
    rows.append((f"{DIST_INFO}/RECORD", "", ""))
    files["demo/data.txt"] = b"abd"

    wheel = _write_wheel(tmp_path, files, record_rows=rows)
    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert result["record_verified"] is False
    assert any("RECORD hash mismatch for demo/data.txt" in e for e in result["errors"])
    assert not any("size mismatch" in e for e in result["errors"])


def test_record_size_mismatch_is_reported(tmp_path: Path) -> None:
    files = _default_files()
    rows = []
    for name, data in files.items():
        size = "999" if name == "demo/__init__.py" else str(len(data))
        rows.append((name, _record_hash(data), size))
    rows.append((f"{DIST_INFO}/RECORD", "", ""))

    wheel = _write_wheel(tmp_path, record_rows=rows)
    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert any(
        "RECORD size mismatch for demo/__init__.py" in e for e in result["errors"]
    )


def test_record_detects_unlisted_archive_file(tmp_path: Path) -> None:
    wheel = _write_wheel(tmp_path, extra_archive={"demo/extra.py": b"x"})

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert any(
        "RECORD is missing entries for: demo/extra.py" in e for e in result["errors"]
    )


def test_record_detects_entry_missing_from_archive(tmp_path: Path) -> None:
    files = _default_files()
    rows = [(name, _record_hash(data), str(len(data))) for name, data in files.items()]
    rows.append(("demo/ghost.py", "sha256=abc", "1"))
    rows.append((f"{DIST_INFO}/RECORD", "", ""))

    wheel = _write_wheel(tmp_path, record_rows=rows)
    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert any(
        "RECORD references missing files: demo/ghost.py" in e for e in result["errors"]
    )


@pytest.mark.parametrize(
    ("member", "expected"),
    [
        ("../evil.py", "path traversal"),
        ("/tmp/evil.py", "absolute path"),
        ("demo\\evil.py", "backslash"),
    ],
)
def test_unsafe_archive_paths_are_rejected(
    tmp_path: Path, member: str, expected: str
) -> None:
    wheel = _write_wheel(tmp_path, extra_archive={member: b"x"})

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert any("unsafe archive paths" in e for e in result["errors"])
    assert any(expected in e for e in result["errors"] if "unsafe archive paths" in e)


def test_record_with_unsafe_path_is_rejected(tmp_path: Path) -> None:
    files = _default_files()
    rows = [(name, _record_hash(data), str(len(data))) for name, data in files.items()]
    rows.append(("../escape.py", "sha256=abc", "1"))
    rows.append((f"{DIST_INFO}/RECORD", "", ""))

    wheel = _write_wheel(tmp_path, record_rows=rows)
    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert any("RECORD contains unsafe path" in e for e in result["errors"])


def test_record_malformed_rows_and_hashes(tmp_path: Path) -> None:
    record_text = (
        "demo/__init__.py,sha256=bad,0\n"
        "demo/only-two,cols\n"
        "demo/_demo.cpython-314-aarch64-linux-gnu.so,sha256=abc,not-a-size\n"
        f"{DIST_INFO}/METADATA,sha256=abc,0\n"
        f"{DIST_INFO}/WHEEL,sha256=abc,0\n"
        f"{DIST_INFO}/RECORD,,\n"
    )
    wheel = _write_wheel(tmp_path, record_text=record_text)

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    errors = "\n".join(result["errors"])
    assert "RECORD line 2 has 2 columns; expected 3" in errors
    assert "RECORD hash mismatch for demo/__init__.py" in errors
    assert "invalid RECORD size for demo/_demo" in errors


def test_record_missing_hash_is_a_warning(tmp_path: Path) -> None:
    files = _default_files()
    rows = []
    for name, data in files.items():
        hash_value = "" if name == "demo/__init__.py" else _record_hash(data)
        rows.append((name, hash_value, str(len(data))))
    rows.append((f"{DIST_INFO}/RECORD", "", ""))

    wheel = _write_wheel(tmp_path, record_rows=rows)
    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is True
    assert any("has no hash" in w for w in result["warnings"])


def test_record_missing_self_entry_is_reported(tmp_path: Path) -> None:
    files = _default_files()
    rows = [
        (name, _record_hash(data), str(len(data))) for name, data in files.items()
    ]

    wheel = _write_wheel(tmp_path, record_rows=rows)
    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert result["record_verified"] is False
    assert f"RECORD is missing its own entry: {DIST_INFO}/RECORD" in result["errors"]


def test_record_missing_file_is_reported(tmp_path: Path) -> None:
    wheel = _write_wheel(tmp_path, include_record=False)

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert any("missing files: .dist-info/RECORD" in e for e in result["errors"])
    assert result["record_verified"] is False
    assert result["record_entries"] == 0


def test_filename_tags_must_match_wheel_tags(tmp_path: Path) -> None:
    wheel = _write_wheel(
        tmp_path,
        wheel_name="demo-1.0-cp313-cp313-manylinux_2_28_aarch64.whl",
    )

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    errors = "\n".join(result["errors"])
    assert "filename tag missing from WHEEL tags" in errors
    assert "WHEEL tags missing from filename" in errors


def test_wheel_with_multiple_tags_matches_compressed_filename(tmp_path: Path) -> None:
    wheel_text = (
        "Wheel-Version: 1.0\n"
        "Root-Is-Purelib: false\n"
        "Tag: cp313-cp313-manylinux_2_28_aarch64\n"
        "Tag: cp314-cp313-manylinux_2_28_aarch64\n"
    )
    files = _default_files()
    files[f"{DIST_INFO}/WHEEL"] = wheel_text.encode()
    wheel = _write_wheel(
        tmp_path,
        files,
        wheel_name="demo-1.0-cp313.cp314-cp313-manylinux_2_28_aarch64.whl",
    )

    result = inspect_wheel(wheel, verify=True)

    assert result["valid"] is True
    assert result["errors"] == []


def test_filename_metadata_mismatch_is_reported(tmp_path: Path) -> None:
    files = _default_files()
    files[f"{DIST_INFO}/METADATA"] = (
        b"Metadata-Version: 2.1\nName: other\nVersion: 2.0\n\n"
    )
    wheel = _write_wheel(tmp_path, files)

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    errors = "\n".join(result["errors"])
    assert "filename distribution does not match metadata" in errors
    assert "filename version does not match metadata" in errors
    assert "dist-info directory does not match metadata" in errors


def test_metadata_name_and_version_are_required(tmp_path: Path) -> None:
    files = _default_files()
    files[f"{DIST_INFO}/METADATA"] = b"Metadata-Version: 2.1\n\n"
    wheel = _write_wheel(tmp_path, files)

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    errors = "\n".join(result["errors"])
    assert "METADATA is missing Name" in errors
    assert "METADATA is missing Version" in errors


def test_invalid_wheel_tag_and_missing_wheel_headers(tmp_path: Path) -> None:
    files = _default_files()
    files[f"{DIST_INFO}/WHEEL"] = b"Tag: not-a-valid-tag\n"
    wheel = _write_wheel(tmp_path, files)

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    errors = "\n".join(result["errors"])
    assert "invalid WHEEL Tag: not-a-valid-tag" in errors
    assert "WHEEL file is missing Wheel-Version" in errors
    assert "WHEEL file is missing Root-Is-Purelib" in errors


def test_malformed_wheel_filename_is_reported(tmp_path: Path) -> None:
    wheel = _write_wheel(tmp_path, wheel_name="bad.whl")

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert any("could not parse wheel filename" in e for e in result["errors"])


def test_invalid_zip_archive_is_reported(tmp_path: Path) -> None:
    wheel = tmp_path / WHEEL_FILENAME
    wheel.write_bytes(b"not a zip archive")

    result = inspect_wheel(wheel, verify=False)

    assert result["valid"] is False
    assert any("invalid wheel archive" in e for e in result["errors"])

    verify_result = CliRunner().invoke(inspect, [str(wheel), "--verify"])
    assert verify_result.exit_code == 1
    assert "Wheel validation failed" in verify_result.output


def test_verify_fails_for_invalid_wheel_but_json_reports_errors(
    tmp_path: Path,
) -> None:
    wheel = _write_wheel(tmp_path, extra_archive={"demo/extra.py": b"x"})
    runner = CliRunner()

    failed = runner.invoke(inspect, [str(wheel), "--verify"])
    assert failed.exit_code == 1
    assert "Wheel validation failed" in failed.output
    assert "RECORD is missing entries" in failed.output

    human = runner.invoke(inspect, [str(wheel)])
    assert human.exit_code == 0, human.output
    assert "Validation errors" in human.output
    assert "RECORD is missing entries" in human.output

    as_json = runner.invoke(inspect, [str(wheel), "--json"])
    assert as_json.exit_code == 0, as_json.output
    payload = json.loads(as_json.output)
    assert payload["valid"] is False
    assert payload["errors"]


@pytest.mark.parametrize(
    ("filename", "expected"),
    [
        (
            "demo-1.0-cp314-cp314-manylinux_2_28_aarch64.whl",
            {
                "distribution": "demo",
                "version": "1.0",
                "python_tag": "cp314",
                "abi_tag": "cp314",
                "platform_tag": "manylinux_2_28_aarch64",
            },
        ),
        (
            "demo-1.0-1-cp314-cp314-manylinux_2_28_aarch64.whl",
            {
                "distribution": "demo",
                "version": "1.0",
                "build_tag": "1",
                "python_tag": "cp314",
                "abi_tag": "cp314",
                "platform_tag": "manylinux_2_28_aarch64",
            },
        ),
        (
            "demo-1.0-py2.py3-none-any.whl",
            {
                "distribution": "demo",
                "version": "1.0",
                "python_tag": "py2.py3",
                "abi_tag": "none",
                "platform_tag": "any",
            },
        ),
    ],
)
def test_parse_wheel_filename(filename: str, expected: dict[str, str]) -> None:
    assert parse_wheel_filename(filename) == expected


@pytest.mark.parametrize(
    "filename",
    ["bad.whl", "demo-1.0-cp314-cp314.whl", "demo-1.0--cp314-any.whl"],
)
def test_parse_wheel_filename_rejects_invalid(filename: str) -> None:
    assert parse_wheel_filename(filename) == {}
