"""Tests for cli_helpers module."""

import pytest

from alloconda.cli_helpers import (
    default_platform_tag,
    lib_suffix_for_target,
    resolve_arch,
    resolve_pbs_target,
    resolve_platform_tag,
    resolve_python_version_value,
    resolve_zig_target,
)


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
