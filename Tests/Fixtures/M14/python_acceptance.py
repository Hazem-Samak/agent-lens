#!/usr/bin/env python3
"""M14-G independent Python acceptance fixture preparation (test-only).

This directory is fixture evidence, not a product capability and not an M14-G acceptance verdict.
The orchestrator holds that decision (D-014). The harness produces raw, inspectable evidence that a
pinned real ``uv`` can be provisioned outside personal prefixes and exercised against a real,
contained loopback HTTPS index while an outer macOS seatbelt profile confines writes to one owned
scratch root and network traffic to one loopback endpoint.

What this file owns (fixture preparation only):

* pinned ``uv 0.13.10`` official-artifact and extracted-binary SHA-256 verification (M14-A digests);
* deterministic, byte-stable wheels for ``aider-chat`` (``aider`` entry point), ``hermes-agent``
  (``hermes``, ``hermes-agent`` and ``hermes-acp`` entry points from one distribution), a compatible
  newer and an incompatible newer version of each, and an independent sibling sentinel;
* an exclusively created, operator-owned scratch root with a nonce guard and identity revalidation;
* a real PEP 503 Simple Index served by an ephemeral loopback-only CONNECT proxy with a scratch CA
  for the exact ``pypi.org`` host, so real ``uv`` records a sole, unmodified
  ``https://pypi.org/simple`` index in its own receipt without any public egress;
* bootstrap and full fixture lifecycles with machine-readable receipts, exact argv/exit/stdio and
  before/after snapshots of unrelated targets;
* a documented, machine-readable interface (``evidence/interface.json``) for the later Swift host.

It does not implement or approve product promotion, native Accessibility journeys or D-021 grants.
The integrated mode (``--integrated``) prepares the uv/pip/pipx/shadow/seed scopes that the Swift
host drives through the real product service and view model, including CLI parity and refused
sources; the host stages a test-only app for the orchestrator's separate native observation. The
fixture never edits a receipt, never presents a custom or direct receipt as public, never uses a
personal ``uv`` as a substitute, never edits a system trust store, and never installs into a
personal prefix.

Modes (standard library only; Python 3.9+):
    python3 Tests/Fixtures/M14/python_acceptance.py --self-test
    python3 ... --provision DIR --download
    python3 ... --check-root /path/that/does/not/exist
    python3 ... --root /owned/scratch/root --artifact-dir DIR [--bootstrap|--full]
    python3 ... --root /owned/scratch/root --interface

Exit codes: 0 fixture evidence passed; 1 unexpected fixture failure; 2 unsafe/invalid
destination or usage; 3 blocked prerequisite or one or more fixture checks failed.
"""

from __future__ import annotations

import argparse
import base64
import csv
import hashlib
import json
import os
import pwd
import secrets
import shutil
import socket
import ssl
import stat
import subprocess
import sys
import tempfile
import threading
import time
import zipfile
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

sys.dont_write_bytecode = True

HERE = Path(__file__).resolve().parent
FIXTURE_PATH = Path(__file__).resolve()
REPO_ROOT = HERE.parents[2]
FIXTURE_SCHEMA = 1

EXIT_OK = 0
EXIT_FAILURE = 1
EXIT_USAGE = 2
EXIT_BLOCKED = 3

UV_PIN = {
    "version": "0.13.10",
    "version_line": "uv 0.13.10 (e3e7c1eac 2026-11-24 aarch64-apple-darwin)",
    "artifact": "uv-aarch64-apple-darwin.tar.gz",
    "artifact_url": (
        "https://github.com/astral-sh/uv/releases/download/0.13.10/"
        "uv-aarch64-apple-darwin.tar.gz"
    ),
    "checksum_url": (
        "https://github.com/astral-sh/uv/releases/download/0.13.10/"
        "uv-aarch64-apple-darwin.tar.gz.sha256"
    ),
    "archive_sha256": "e419bf07533bdbf48795fc793601c834dd79db57a8c49ce8e25cfe3a8639958d",
    "archive_size": 14700626,
    "release_dir": "uv-aarch64-apple-darwin",
    "binary_sha256": "4ff271e49765b1d8ed72cfbf720401941efccac6b2997ce87bb05ee790312ab3",
}

PUBLIC_HOST = "pypi.org"
PUBLIC_INDEX = "https://pypi.org/simple"
CUSTOM_HOST = "fixture-index.example.invalid"
CUSTOM_INDEX = "https://fixture-index.example.invalid/simple"
FIXTURE_HOSTS = (PUBLIC_HOST, CUSTOM_HOST)

DEFAULT_BASE_PYTHON = "/opt/homebrew/bin/python3.15"
SANDBOX_EXEC = "/usr/bin/sandbox-exec"
OPENSSL = "/usr/bin/openssl"
TAR = "/usr/bin/tar"
CURL = "/usr/bin/curl"

INSTALL_TIMEOUT = 180
UPGRADE_TIMEOUT = 180
UNINSTALL_TIMEOUT = 60
SHORT_TIMEOUT = 60
PROBE_TIMEOUT = 60
STDIO_EVIDENCE_CAP = 262144
STEP_LIMIT = 500

# macOS refuses a `#!` interpreter path longer than 127 bytes, so uv 0.13.10 writes a shell
# trampoline (a `#!/bin/sh` wrapper) for a longer environment path. The accepted ownership proof
# only supports the direct launcher, so a positive fixture layout must keep the interpreter path
# within this bound and every generated launcher is inspected before it is credited.
MAX_LAUNCHER_BYTES = 127
# Short physical layout component. The console-script interpreter path includes it, so the owned
# root plus this component plus `<package>/bin/python` must stay within MAX_LAUNCHER_BYTES.
LAYOUT_DIR = "L"
SHORT_LAYOUTS = {
    "main": "m",
    "unknown": "u",
    "custom": "c",
    "direct": "d",
    "offline-negative": "o",
}
HOST_SESSION_DIR = "host"
DEFAULT_SESSION_TIMEOUT = 900
HOST_TOOL_IDS = {"aider-chat": "aider", "hermes-agent": "hermes"}

# Old -> compatible newer -> incompatible newer (Requires-Python >= 3.99 rejects the fixture Python).
WHEEL_SPECS = (
    {
        "name": "aider-chat",
        "import_name": "aider_chat",
        "versions": (
            {"version": "0.85.0", "requires_python": ">=3.9", "role": "installed"},
            {"version": "0.86.2", "requires_python": ">=3.10", "role": "compatible"},
            {"version": "0.87.0", "requires_python": ">=3.99", "role": "incompatible"},
        ),
        "entry_points": ("aider",),
    },
    {
        "name": "hermes-agent",
        "import_name": "hermes_agent",
        "versions": (
            {"version": "0.23.1", "requires_python": ">=3.9", "role": "installed"},
            {"version": "0.24.0", "requires_python": ">=3.10", "role": "compatible"},
            {"version": "0.25.0", "requires_python": ">=3.99", "role": "incompatible"},
        ),
        "entry_points": ("hermes", "hermes-agent", "hermes-acp"),
    },
    {
        "name": "m14-sentinel",
        "import_name": "m14_sentinel",
        "versions": (
            {"version": "1.0.0", "requires_python": ">=3.9", "role": "sibling"},
        ),
        "entry_points": ("m14-sentinel",),
    },
)

# Existing personal roots snapshotted before/after. Absent roots are recorded as absent.
AMBIENT_KEYCHAIN_ROOT = "~/Library/Keychains"
PERSONAL_ROOTS = (
    "~/.local/bin",
    "~/.local/share/uv",
    "~/.cache/uv",
    "~/.config/uv",
    "~/.local/pipx",
    "~/.cache/pip",
    "~/Library/Python",
    AMBIENT_KEYCHAIN_ROOT,
)

LIMITATIONS = (
    "Fixture evidence only: no M14-G acceptance, promotion, D-021 grant or product behavior is claimed.",
    "Production refusal of custom/direct/unknown receipts is NOT proven here; this file only seeds "
    "genuine receipts for that later production-facing test.",
    "The loopback proxy is a test-only transport substitution at the fixture boundary. It proves the "
    "exact D argument vector records an affirmative public index; it does not prove public egress.",
    "Personal-root snapshots are bounded and may be truncated for large cache trees; see "
    "summary.unrelated_targets.personal.truncated_roots.",
    "Only uv 0.13.10, macOS arm64 and the base interpreter recorded in the summary were exercised.",
)


class FixtureError(Exception):
    """Base fixture failure."""


class LayoutRefused(FixtureError):
    """A positive fixture layout is unsupported by the accepted ownership proof."""


class RootRefused(FixtureError):
    """Unsafe or invalid scratch root; exit 2."""


class Blocked(FixtureError):
    """Missing prerequisite; exit 3."""


class CheckFailure(FixtureError):
    """A fixture check failed; exit 3."""


# --------------------------------------------------------------------------- small utilities


def utc_now() -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime())


def script_first_line(path: Path) -> str:
    """Read only the first line of a generated console script (never execute it)."""
    if not path.is_file() or path.is_symlink():
        return ""
    with open(str(path), "rb") as handle:
        return handle.read(4096).split(b"\n", 1)[0].decode("utf-8", "replace")


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with open(str(path), "rb") as handle:
        while True:
            chunk = handle.read(1048576)
            if not chunk:
                break
            digest.update(chunk)
    return digest.hexdigest()


def write_json(path: Path, value) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with open(str(path), "w", encoding="utf-8") as handle:
        json.dump(value, handle, indent=2, sort_keys=True)
        handle.write("\n")


def read_json(path: Path):
    with open(str(path), "r", encoding="utf-8") as handle:
        return json.load(handle)


def physical(path: Path) -> Path:
    return Path(os.path.realpath(str(path)))


def is_within(path: Path, parent: Path) -> bool:
    try:
        return os.path.commonpath([str(path), str(parent)]) == str(parent)
    except ValueError:
        return False


def sandbox_quote(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def norm_name(name: str) -> str:
    return "".join("-" if ch in "-_." else ch.lower() for ch in name)


def system_account_home() -> Path:
    return Path(pwd.getpwuid(os.getuid()).pw_dir)


def directory_identity(path: Path) -> dict:
    info = os.lstat(str(path))
    return {
        "path": str(path),
        "dev": info.st_dev,
        "ino": info.st_ino,
        "mode": stat.S_IMODE(info.st_mode),
        "uid": info.st_uid,
        "gid": info.st_gid,
        "mtime_ns": info.st_mtime_ns,
        "type": "directory" if stat.S_ISDIR(info.st_mode) else "other",
    }


def run_plain(argv: list, cwd: Path, env: dict, timeout: int) -> dict:
    started = time.monotonic()
    timed_out = False
    try:
        proc = subprocess.run(
            list(argv),
            cwd=str(cwd),
            env=dict(env),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            timeout=timeout,
        )
        exit_code, stdout, stderr = proc.returncode, proc.stdout or b"", proc.stderr or b""
    except subprocess.TimeoutExpired as exc:
        timed_out = True
        exit_code, stdout, stderr = None, exc.stdout or b"", exc.stderr or b""
    return {
        "argv": list(argv),
        "cwd": str(cwd),
        "exit": exit_code,
        "timed_out": timed_out,
        "stdout": stdout.decode("utf-8", "replace"),
        "stderr": stderr.decode("utf-8", "replace"),
        "stdout_bytes": len(stdout),
        "stderr_bytes": len(stderr),
        "elapsed_ms": int((time.monotonic() - started) * 1000),
    }


def minimal_env(extra=None) -> dict:
    env = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LANG": "C.UTF-8", "TZ": "UTC"}
    if extra:
        env.update(extra)
    return env


def fixture_python() -> str:
    return sys.executable or "/usr/bin/python3"


# --------------------------------------------------------------------------- root safety

# Protected trees are matched by device/inode identity, never by path string: this volume is
# case-insensitive, so "/USERS/<account>" and "/Users/<account>" are one protected directory and
# a string prefix check would admit a scratch root inside the real home.


def protected_destinations() -> list:
    home = system_account_home()
    return [
        ("account home", home),
        ("shared users root", Path("/Users")),
        ("shared users folder", Path("/Users/Shared")),
        ("system tree", Path("/System")),
        ("system library", Path("/Library")),
        ("usr tree", Path("/usr")),
        ("bin tree", Path("/bin")),
        ("sbin tree", Path("/sbin")),
        ("opt tree", Path("/opt")),
        ("applications", Path("/Applications")),
        ("volumes", Path("/Volumes")),
        ("shared temp", Path("/tmp")),
        ("shared private temp", Path("/private/tmp")),
        ("shared var temp", Path("/var/tmp")),
        ("shared private var temp", Path("/private/var/tmp")),
        ("fixture repository", REPO_ROOT),
    ]


def protected_identities(extra_protected=None) -> dict:
    """Map ``(device, inode)`` -> (label, path) for every protected tree that exists.

    Identity comparison is required because ``os.path.realpath`` preserves the supplied letter
    case on a case-insensitive volume, so an alias such as ``/USERS/<account>`` compares unequal
    to ``/Users/<account>`` as a string while being the same directory. The repository root and
    the artifact directory are included so neither can host a scratch root.
    """
    identities = {}
    for label, candidate in list(protected_destinations()) + list(extra_protected or ()):
        try:
            info = os.stat(str(candidate))
        except OSError:
            continue
        if not stat.S_ISDIR(info.st_mode):
            continue
        identities.setdefault((info.st_dev, info.st_ino), (label, str(candidate)))
    return identities


def private_directory(path: Path, label: str) -> Path:
    """Require an existing, non-symlinked, physical directory path without symlinked components."""
    path = Path(path)
    if os.path.islink(str(path)):
        raise RootRefused("%s must not be a symlink: %s" % (label, path))
    if not os.path.lexists(str(path)):
        raise RootRefused("%s does not exist: %s" % (label, path))
    if not os.path.isdir(str(path)):
        raise RootRefused("%s must be a directory: %s" % (label, path))
    resolved = Path(os.path.abspath(str(path)))
    if physical(resolved) != resolved:
        raise RootRefused(
            "%s must be a physical path without symlinked components: %s" % (label, path)
        )
    return resolved


def inspect_ancestors(parent: Path, extra_protected=None) -> list:
    """Inspect the true physical parent chain up to ``/`` for identity, owner and mode.

    Every component is refused when it resolves to a protected tree (aliases included), is owned
    by an account other than root or the invoking user, or is group/other-writable without the
    sticky bit.
    """
    identities = protected_identities(extra_protected)
    chain = []
    current = Path(parent)
    while True:
        info = os.lstat(str(current))
        if stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
            raise RootRefused("unsafe ancestor is not a real directory: %s" % current)
        match = identities.get((info.st_dev, info.st_ino))
        if match is not None:
            raise RootRefused(
                "ancestor %s is the protected %s (%s); aliases are matched by device/inode"
                % (current, match[0], match[1])
            )
        mode = stat.S_IMODE(info.st_mode)
        chain.append(
            {
                "path": str(current),
                "dev": info.st_dev,
                "ino": info.st_ino,
                "uid": info.st_uid,
                "gid": info.st_gid,
                "mode": mode,
                "sticky": bool(info.st_mode & stat.S_ISVTX),
            }
        )
        if info.st_uid not in (0, os.getuid()):
            raise RootRefused(
                "unsafe ancestor owner for %s (uid %d)" % (current, info.st_uid)
            )
        if (info.st_mode & 0o022) and not info.st_mode & stat.S_ISVTX:
            raise RootRefused(
                "ancestor %s is writable by another account without the sticky bit (mode %04o)"
                % (current, mode)
            )
        if str(current) == "/":
            return chain
        current = current.parent


def validate_destination(destination: Path, extra_protected=None) -> dict:
    """Validate a not-yet-existing scratch root without creating or touching anything.

    The destination is refused when it already exists in any form (a directory, a file, or a
    broken symlink), when the basename or spelling is unsafe, when its parent is not a physical
    operator-owned directory, or when any ancestor in the true chain to ``/`` is protected
    (probed by device/inode so case aliases match), foreign-owned, or writable by another
    account without the sticky bit.
    """
    destination = Path(destination)
    if not destination.is_absolute():
        raise RootRefused("scratch root must be an absolute path")
    if str(destination) != os.path.normpath(str(destination)):
        raise RootRefused(
            "scratch root must be a normalized path without '..', '.' or a trailing slash"
        )
    if destination.name in ("", ".", ".."):
        raise RootRefused("scratch root has an unsafe basename: %s" % destination)
    if os.path.lexists(str(destination)):
        raise RootRefused(
            "scratch root already exists (a directory, a file or a broken link) and is never "
            "adopted or cleaned: %s" % destination
        )
    dest = Path(os.path.abspath(str(destination)))
    if dest.parent == Path("/"):
        raise RootRefused("scratch root must not be a direct child of /")
    parent = private_directory(dest.parent, "scratch root parent")
    chain = inspect_ancestors(parent, extra_protected)
    parent_info = os.stat(str(parent))
    parent_mode = stat.S_IMODE(parent_info.st_mode)
    if parent_info.st_uid != os.getuid():
        raise RootRefused("scratch root parent is not owned by the invoking account: %s" % parent)
    if (parent_info.st_mode & 0o022) and not parent_info.st_mode & stat.S_ISVTX:
        raise RootRefused(
            "scratch root parent is writable by another account without the sticky bit: %s"
            % parent
        )
    identities = protected_identities(extra_protected)
    return {
        "requested": str(destination),
        "physical": str(dest),
        "parent": directory_identity(parent),
        "ancestors": chain,
        "protected_identities": [
            {"label": value[0], "path": value[1], "dev": key[0], "ino": key[1]}
            for key, value in sorted(identities.items())
        ],
        "owner_uid": os.getuid(),
        "parent_mode": parent_mode,
        "protection": (
            "device/inode identity for protected trees; true physical ancestor chain to /; "
            "parent owned by the invoking account; no writable-by-other ancestor"
        ),
    }


def validate_private_directory(directory: Path, extra_protected=None) -> dict:
    """Read-only validation of an existing operator-owned artifact directory.

    Uses the same identity guard as a scratch root: the directory itself and its full ancestor
    chain must be physical, unprotected, operator-owned and not writable by another account.
    """
    directory = Path(directory)
    if not directory.is_absolute():
        raise RootRefused("artifact directory must be an absolute path")
    if str(directory) != os.path.normpath(str(directory)):
        raise RootRefused("artifact directory must be a normalized path without a trailing slash")
    if not os.path.lexists(str(directory)):
        raise Blocked("artifact directory does not exist: %s" % directory)
    resolved = private_directory(directory, "artifact directory")
    info = os.stat(str(resolved))
    if info.st_uid != os.getuid():
        raise RootRefused("artifact directory is not owned by the invoking account")
    mode = stat.S_IMODE(info.st_mode)
    if (info.st_mode & 0o022) and not info.st_mode & stat.S_ISVTX:
        raise RootRefused("artifact directory is writable by another account (mode %04o)" % mode)
    match = protected_identities(extra_protected).get((info.st_dev, info.st_ino))
    if match is not None:
        raise RootRefused(
            "artifact directory is the protected %s (%s)" % (match[0], match[1])
        )
    chain = inspect_ancestors(resolved.parent, extra_protected)
    return {
        "physical": str(resolved),
        "dev": info.st_dev,
        "ino": info.st_ino,
        "mode": mode,
        "uid": info.st_uid,
        "ancestors": chain,
        "protection": "same identity guard as a scratch root",
    }


def artifact_member(directory: Path, *parts) -> Path:
    """Resolve one selected artifact member, refusing symlinks and ancestry escapes.

    A leaf symlink, a symlinked intermediate directory, or a member that resolves outside the
    artifact directory is refused before anything is read, extracted or executed.
    """
    base = Path(directory)
    if not os.path.isdir(str(base)) or os.path.islink(str(base)):
        raise RootRefused("artifact directory is missing or unsafe: %s" % base)
    base_physical = Path(os.path.abspath(str(base)))
    current = base_physical
    for part in parts:
        if part in ("", ".", "..") or "/" in part:
            raise RootRefused("unsupported artifact member name: %r" % (part,))
        current = current / part
        if os.path.islink(str(current)):
            raise RootRefused("artifact member must not be a symlink: %s" % current)
        if not os.path.lexists(str(current)):
            raise Blocked("artifact member is missing: %s" % current)
        resolved = Path(os.path.realpath(str(current)))
        if not is_within(resolved, base_physical):
            raise RootRefused("artifact member escapes the artifact directory: %s" % current)
    return current


def create_owned_root(destination: Path, extra_protected=None) -> dict:
    record = validate_destination(destination, extra_protected=extra_protected)
    path = Path(record["physical"])
    try:
        os.mkdir(str(path), 0o700)
    except FileExistsError:
        raise RootRefused("scratch root appeared during creation and is refused: %s" % path)
    info = os.lstat(str(path))
    if stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
        raise RootRefused("created scratch root is not a real directory: %s" % path)
    if info.st_uid != os.getuid():
        raise RootRefused("created scratch root is not owned by the invoking account: %s" % path)
    os.chmod(str(path), 0o700)
    if physical(path) != path:
        raise RootRefused("created scratch root does not resolve to itself: %s" % path)
    nonce = base64.urlsafe_b64encode(os.urandom(24)).decode("ascii").rstrip("=")
    info = os.lstat(str(path))
    record.update(
        {
            "nonce": nonce,
            "identity": directory_identity(path),
            "created_at": utc_now(),
            "dev": info.st_dev,
            "ino": info.st_ino,
            "mode": stat.S_IMODE(info.st_mode),
            "uid": info.st_uid,
        }
    )
    ownership = path / "ownership.json"
    write_json(ownership, record)
    os.chmod(str(ownership), 0o600)
    return record


class RootGuard:
    """Revalidates the physical root, its nonce and its true ancestor chain before every launch."""

    def __init__(self, record: dict):
        self.record = record
        self.path = Path(record["physical"])
        self.nonce = record["nonce"]

    def revalidate(self, purpose: str) -> None:
        current = os.lstat(str(self.path))
        if stat.S_ISLNK(current.st_mode) or not stat.S_ISDIR(current.st_mode):
            raise FixtureError("root is not a real directory (%s)" % purpose)
        if current.st_uid != os.getuid():
            raise FixtureError("root owner changed (%s)" % purpose)
        if stat.S_IMODE(current.st_mode) != 0o700:
            raise FixtureError("root mode changed (%s)" % purpose)
        if current.st_dev != self.record["dev"] or current.st_ino != self.record["ino"]:
            raise FixtureError("root identity changed (%s)" % purpose)
        if physical(self.path) != self.path:
            raise FixtureError("root physical path changed (%s)" % purpose)
        ownership = self.path / "ownership.json"
        if os.path.islink(str(ownership)) or not ownership.is_file():
            raise FixtureError("ownership record is missing or unsafe (%s)" % purpose)
        recorded = read_json(ownership)
        if recorded.get("nonce") != self.nonce:
            raise FixtureError("root nonce changed (%s)" % purpose)
        if recorded.get("owner_uid") != os.getuid():
            raise FixtureError("root ownership record uid changed (%s)" % purpose)
        ancestor = self.path.parent
        for expected in self.record["ancestors"]:
            info = os.lstat(str(ancestor))
            if stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
                raise FixtureError("root ancestor is not a real directory (%s): %s"
                                   % (purpose, ancestor))
            if (info.st_dev, info.st_ino) != (expected["dev"], expected["ino"]):
                raise FixtureError("root ancestor identity changed (%s): %s"
                                   % (purpose, ancestor))
            if info.st_uid != expected["uid"]:
                raise FixtureError("root ancestor owner changed (%s): %s" % (purpose, ancestor))
            if (info.st_mode & 0o022) and not info.st_mode & stat.S_ISVTX:
                raise FixtureError("root ancestor became writable by another account (%s): %s"
                                   % (purpose, ancestor))
            if str(ancestor) == "/":
                break
            ancestor = ancestor.parent
        else:
            raise FixtureError("root ancestor chain was recorded without a / terminator")


# --------------------------------------------------------------------------- launch gate


def require_regular_file(path, label: str) -> os.stat_result:
    """Refuse a missing, symlinked or non-regular file before it is read or executed."""
    path = Path(path)
    try:
        info = os.lstat(str(path))
    except OSError:
        raise FixtureError("%s is missing: %s" % (label, path))
    if stat.S_ISLNK(info.st_mode):
        raise FixtureError("%s is a symlink: %s" % (label, path))
    if not stat.S_ISREG(info.st_mode):
        raise FixtureError("%s is not a regular file: %s" % (label, path))
    return info


def verify_profile_live(profile: dict) -> None:
    """Re-verify the live seatbelt profile immediately before a launch (refusal precedes spawn)."""
    path = Path(profile["path"])
    info = require_regular_file(path, "seatbelt profile")
    if stat.S_IMODE(info.st_mode) & 0o077:
        raise FixtureError(
            "seatbelt profile is accessible to another account: %s (mode %04o)"
            % (path, stat.S_IMODE(info.st_mode))
        )
    digest = sha256_file(path)
    if digest != profile["sha256"]:
        raise FixtureError(
            "seatbelt profile changed before launch (expected %s, observed %s): %s"
            % (profile["sha256"], digest, path)
        )


def verify_staged_binary(path, expected_sha256: str, label="staged uv binary") -> None:
    """Re-verify a staged executable's regular-file identity and digest before a launch."""
    require_regular_file(path, label)
    digest = sha256_file(path)
    if digest != expected_sha256:
        raise FixtureError("%s digest changed before launch: %s" % (label, path))


def verify_owned_cwd(root: Path, cwd: Path) -> Path:
    """Require a real cwd directory whose physical chain reaches the owned root's identity."""
    root = Path(root)
    cwd = Path(cwd)
    info = os.lstat(str(cwd))
    if stat.S_ISLNK(info.st_mode) or not stat.S_ISDIR(info.st_mode):
        raise FixtureError("fixture command cwd is not a real directory: %s" % cwd)
    resolved = Path(os.path.abspath(str(cwd)))
    if physical(resolved) != resolved:
        raise FixtureError("fixture command cwd contains a symlink: %s" % cwd)
    root_info = os.stat(str(root))
    identity = (root_info.st_dev, root_info.st_ino)
    current = resolved
    while True:
        info = os.stat(str(current))
        if (info.st_dev, info.st_ino) == identity:
            return resolved
        if str(current) == "/":
            break
        current = current.parent
    raise FixtureError("fixture command cwd escaped the owned root: %s" % cwd)


# --------------------------------------------------------------------------- TOML subset parser


class TomlError(ValueError):
    """Strict TOML subset rejection."""


def parse_toml(text: str) -> dict:
    """Parse the bounded TOML subset uv 0.13.10 writes into uv-receipt.toml.

    Supports tables (but not arrays of tables), bare/quoted keys, basic strings with the standard
    escapes, booleans, integers, arrays (multiline and of inline tables), and inline tables. Rejects
    duplicate keys/tables, control flow the receipt never contains, and trailing data.
    """

    index = [0]
    length = len(text)

    def fail(message: str):
        raise TomlError("%s at offset %d" % (message, index[0]))

    def skip(allow_newline=True):
        while index[0] < length:
            char = text[index[0]]
            if char in " \t" or (allow_newline and char in "\r\n"):
                index[0] += 1
            elif char == "#":
                while index[0] < length and text[index[0]] not in "\r\n":
                    index[0] += 1
            else:
                break

    def parse_string():
        index[0] += 1
        out = []
        escapes = {'"': '"', "\\": "\\", "b": "\b", "f": "\f", "n": "\n", "r": "\r", "t": "\t"}
        while index[0] < length:
            char = text[index[0]]
            if char == '"':
                index[0] += 1
                return "".join(out)
            if char == "\\":
                index[0] += 1
                if index[0] >= length:
                    fail("dangling escape")
                escape = text[index[0]]
                if escape in escapes:
                    out.append(escapes[escape])
                    index[0] += 1
                elif escape in "uU":
                    width = 4 if escape == "u" else 8
                    index[0] += 1
                    digits = text[index[0]: index[0] + width]
                    if len(digits) != width:
                        fail("short unicode escape")
                    if any(ch not in "0123456789abcdefABCDEF" for ch in digits):
                        fail("invalid unicode escape")
                    out.append(chr(int(digits, 16)))
                    index[0] += width
                else:
                    fail("unsupported escape")
            elif char in "\r\n":
                fail("newline in basic string")
            else:
                out.append(char)
                index[0] += 1
        fail("unterminated basic string")

    def parse_key():
        parts = []
        while True:
            skip(allow_newline=False)
            if index[0] >= length:
                fail("missing key")
            if text[index[0]] == '"':
                parts.append(parse_string())
            else:
                start = index[0]
                while index[0] < length and (
                    text[index[0]].isalnum() or text[index[0]] in "_-"
                ):
                    index[0] += 1
                if start == index[0]:
                    fail("invalid bare key")
                parts.append(text[start: index[0]])
            skip(allow_newline=False)
            if index[0] < length and text[index[0]] == ".":
                index[0] += 1
                continue
            return parts

    def assign(container, key_path, value):
        current = container
        for part in key_path[:-1]:
            if part not in current:
                current[part] = {}
            elif not isinstance(current[part], dict):
                fail("key path conflicts with a value")
            current = current[part]
        if key_path[-1] in current:
            fail("duplicate key")
        current[key_path[-1]] = value

    def parse_value():
        skip()
        if index[0] >= length:
            fail("missing value")
        char = text[index[0]]
        if char == '"':
            return parse_string()
        if char == "[":
            index[0] += 1
            values = []
            while True:
                skip()
                if index[0] < length and text[index[0]] == "]":
                    index[0] += 1
                    return values
                values.append(parse_value())
                skip()
                if index[0] < length and text[index[0]] == ",":
                    index[0] += 1
                    continue
                if index[0] < length and text[index[0]] == "]":
                    index[0] += 1
                    return values
                fail("unterminated array")
        if char == "{":
            index[0] += 1
            table = {}
            while True:
                skip()
                if index[0] < length and text[index[0]] == "}":
                    index[0] += 1
                    return table
                key = parse_key()
                skip()
                if index[0] >= length or text[index[0]] != "=":
                    fail("inline table entry missing =")
                index[0] += 1
                value = parse_value()
                assign(table, key, value)
                skip()
                if index[0] < length and text[index[0]] == ",":
                    index[0] += 1
                    continue
                if index[0] < length and text[index[0]] == "}":
                    index[0] += 1
                    return table
                fail("unterminated inline table")
        if text.startswith("true", index[0]):
            index[0] += 4
            return True
        if text.startswith("false", index[0]):
            index[0] += 5
            return False
        start = index[0]
        if text[index[0]] in "+-":
            index[0] += 1
        while index[0] < length and text[index[0]].isdigit():
            index[0] += 1
        if index[0] == start:
            fail("unsupported value")
        return int(text[start: index[0]])

    root = {}
    current = root
    seen_tables = set()
    while True:
        skip()
        if index[0] >= length:
            break
        if text[index[0]] == "[":
            if text.startswith("[[", index[0]):
                fail("arrays of tables are not supported")
            index[0] += 1
            path = parse_key()
            skip()
            if index[0] >= length or text[index[0]] != "]":
                fail("invalid table header")
            index[0] += 1
            key = tuple(path)
            if key in seen_tables:
                fail("duplicate table")
            seen_tables.add(key)
            current = root
            for part in path:
                if part not in current:
                    current[part] = {}
                elif not isinstance(current[part], dict):
                    fail("table conflicts with a value")
                current = current[part]
        else:
            key = parse_key()
            skip()
            if index[0] >= length or text[index[0]] != "=":
                fail("key missing =")
            index[0] += 1
            assign(current, key, parse_value())
            skip(allow_newline=False)
            if index[0] < length and text[index[0]] not in "#\r\n":
                fail("trailing data")
    return root


# --------------------------------------------------------------------------- bounded snapshots


def file_identity_record(path: Path) -> dict:
    """Non-following identity record; content hash only for regular files, never executed."""
    record = {"path": str(path), "exists": False}
    try:
        info = os.lstat(str(path))
    except FileNotFoundError:
        return record
    record["exists"] = True
    record.update(
        {
            "mode": stat.S_IMODE(info.st_mode),
            "uid": info.st_uid,
            "gid": info.st_gid,
            "mtime_ns": info.st_mtime_ns,
            "size": info.st_size,
            "dev": info.st_dev,
            "ino": info.st_ino,
            "type": (
                "file"
                if stat.S_ISREG(info.st_mode)
                else "dir"
                if stat.S_ISDIR(info.st_mode)
                else "symlink"
                if stat.S_ISLNK(info.st_mode)
                else "other"
            ),
        }
    )
    if stat.S_ISLNK(info.st_mode):
        record["link_target"] = os.readlink(str(path))
        record["link_target_realpath"] = os.path.realpath(str(path))
    elif stat.S_ISREG(info.st_mode) and info.st_size <= 33554432:
        record["sha256"] = sha256_file(path)
    return record


def snapshot_tree(
    path: Path,
    max_entries: int = 4000,
    max_hash_bytes: int = 65536,
    max_total_hash: int = 33554432,
) -> dict:
    """Bounded, non-following snapshot of contents, identities and timestamps."""
    path = Path(path)
    snapshot = {
        "path": str(path),
        "exists": path.exists() or path.is_symlink(),
        "max_entries": max_entries,
        "max_hash_bytes": max_hash_bytes,
        "truncated": False,
        "entries": {},
        "root": None,
    }
    if not snapshot["exists"]:
        return snapshot
    snapshot["root"] = file_identity_record(path)
    if not path.is_dir() or path.is_symlink():
        return snapshot

    hashed_bytes = [0]
    stack = [("", path)]
    while stack:
        prefix, directory = stack.pop()
        try:
            names = sorted(os.listdir(str(directory)))
        except OSError:
            snapshot["truncated"] = True
            continue
        for name in names:
            if len(snapshot["entries"]) >= max_entries:
                snapshot["truncated"] = True
                break
            rel = name if not prefix else prefix + "/" + name
            child = directory / name
            entry = {"rel": rel}
            try:
                info = os.lstat(str(child))
            except OSError:
                snapshot["truncated"] = True
                continue
            entry.update(
                {
                    "mode": stat.S_IMODE(info.st_mode),
                    "uid": info.st_uid,
                    "gid": info.st_gid,
                    "mtime_ns": info.st_mtime_ns,
                    "size": info.st_size,
                    "dev": info.st_dev,
                    "ino": info.st_ino,
                }
            )
            if stat.S_ISLNK(info.st_mode):
                entry["type"] = "symlink"
                entry["link_target"] = os.readlink(str(child))
                entry["link_target_realpath"] = os.path.realpath(str(child))
            elif stat.S_ISDIR(info.st_mode):
                entry["type"] = "dir"
                stack.append((rel, child))
            elif stat.S_ISREG(info.st_mode):
                entry["type"] = "file"
                if (
                    info.st_size <= max_hash_bytes
                    and hashed_bytes[0] + info.st_size <= max_total_hash
                ):
                    try:
                        entry["sha256"] = sha256_file(child)
                        hashed_bytes[0] += info.st_size
                    except OSError:
                        entry["hash_error"] = True
            else:
                entry["type"] = "other"
            snapshot["entries"][rel] = entry
        if snapshot["truncated"]:
            break
    snapshot["hashed_bytes"] = hashed_bytes[0]
    snapshot["entry_count"] = len(snapshot["entries"])
    return snapshot


def compare_tree(before: dict, after: dict, require_untruncated=False) -> dict:
    differences = []
    notes = []
    if before["path"] != after["path"]:
        differences.append("path changed: %s -> %s" % (before["path"], after["path"]))
    if before["exists"] != after["exists"]:
        differences.append(
            "%s exists changed: %s -> %s" % (before["path"], before["exists"], after["exists"])
        )
        return {"differences": differences, "notes": notes}
    if not before["exists"]:
        return {"differences": differences, "notes": notes}
    if before["root"] != after["root"]:
        differences.append("%s root identity/content changed" % before["path"])
    if require_untruncated and (before["truncated"] or after["truncated"]):
        differences.append("%s snapshot truncated; exact equality cannot be claimed" % before["path"])
    if before["truncated"] or after["truncated"]:
        notes.append(
            "%s snapshot truncated (before=%s after=%s, cap=%s entries)"
            % (before["path"], before["truncated"], after["truncated"], before["max_entries"])
        )
    before_entries = before["entries"]
    after_entries = after["entries"]
    for rel in sorted(set(before_entries) - set(after_entries)):
        differences.append("%s removed %s" % (before["path"], rel))
    for rel in sorted(set(after_entries) - set(before_entries)):
        differences.append("%s added %s" % (before["path"], rel))
    for rel in sorted(set(before_entries) & set(after_entries)):
        left = before_entries[rel]
        right = after_entries[rel]
        for field in (
            "type",
            "mode",
            "uid",
            "gid",
            "mtime_ns",
            "size",
            "dev",
            "ino",
            "link_target",
            "link_target_realpath",
            "sha256",
        ):
            if left.get(field) != right.get(field):
                differences.append(
                    "%s/%s %s changed: %r -> %r"
                    % (before["path"], rel, field, left.get(field), right.get(field))
                )
    return {"differences": differences, "notes": notes}


def personal_root_paths() -> list:
    home = system_account_home()
    return [home / relative[2:] for relative in PERSONAL_ROOTS]


def snapshot_personal() -> dict:
    snapshot = {}
    for relative, path in zip(PERSONAL_ROOTS, personal_root_paths()):
        snapshot[relative] = snapshot_tree(path)
    personal_uv = system_account_home() / ".local/bin/uv"
    snapshot["#personal-uv-binary"] = file_identity_record(personal_uv)
    return snapshot


def compare_personal(before: dict, after: dict) -> dict:
    differences = []
    ambient_keychain_differences = []
    notes = []
    truncated_roots = []
    for key in sorted(before):
        if key == "#personal-uv-binary":
            if before[key] != after[key]:
                differences.append("personal uv binary changed; it is never executed by this fixture")
            continue
        result = compare_tree(before[key], after[key])
        # The live keychain can change independently. Its whole snapshot, including the
        # directory itself, is kept as evidence. uv/pip snapshots must still match.
        if key == AMBIENT_KEYCHAIN_ROOT:
            ambient_keychain_differences.extend(result["differences"])
        else:
            differences.extend(result["differences"])
        notes.extend(result["notes"])
        if before[key].get("truncated") or after[key].get("truncated"):
            truncated_roots.append(key)
    return {
        "differences": differences,
        "ambient_keychain_differences": ambient_keychain_differences,
        "notes": notes,
        "truncated_roots": truncated_roots,
    }


# --------------------------------------------------------------------------- deterministic wheels


def _wheel_file_map(spec: dict, row: dict) -> dict:
    package = spec["name"]
    import_name = spec["import_name"]
    version = row["version"]
    dist_info = "%s-%s.dist-info" % (import_name, version)
    scripts = spec["entry_points"]
    files = {
        "%s/__init__.py" % import_name: ('__version__ = "%s"\n' % version).encode("utf-8"),
        "%s/cli.py" % import_name: (
            'def main():\n    print("%s %s")\n    return 0\n' % (package, version)
        ).encode("utf-8"),
        "%s/METADATA" % dist_info: (
            "Metadata-Version: 2.1\n"
            "Name: %s\n"
            "Version: %s\n"
            "Summary: M14-G deterministic fixture distribution\n"
            "Requires-Python: %s\n"
            "\n" % (package, version, row["requires_python"])
        ).encode("utf-8"),
        "%s/WHEEL" % dist_info: (
            "Wheel-Version: 1.0\n"
            "Generator: agent-lens-m14-fixture\n"
            "Root-Is-Purelib: true\n"
            "Tag: py3-none-any\n"
        ).encode("utf-8"),
        "%s/entry_points.txt" % dist_info: (
            "[console_scripts]\n"
            + "".join("%s = %s.cli:main\n" % (script, import_name) for script in scripts)
        ).encode("utf-8"),
    }
    record_rows = []
    for name in sorted(files):
        data = files[name]
        digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")
        record_rows.append("%s,sha256=%s,%d" % (name, digest, len(data)))
    record_rows.append("%s/RECORD,," % dist_info)
    files["%s/RECORD" % dist_info] = ("\n".join(record_rows) + "\n").encode("utf-8")
    return files


def build_wheel_bytes(spec: dict, row: dict) -> bytes:
    import io

    buffer = io.BytesIO()
    files = _wheel_file_map(spec, row)
    with zipfile.ZipFile(buffer, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as archive:
        for name in sorted(files):
            info = zipfile.ZipInfo(name, date_time=(2026, 1, 1, 0, 0, 0))
            info.compress_type = zipfile.ZIP_DEFLATED
            info.external_attr = 0o644 << 16
            archive.writestr(info, files[name])
    return buffer.getvalue()


def wheel_filename(spec: dict, row: dict) -> str:
    return "%s-%s-py3-none-any.whl" % (spec["import_name"], row["version"])


def verify_wheel(path: Path, spec: dict, row: dict) -> dict:
    with zipfile.ZipFile(str(path)) as archive:
        names = archive.namelist()
        record_name = "%s-%s.dist-info/RECORD" % (spec["import_name"], row["version"])
        if record_name not in names:
            raise CheckFailure("wheel %s has no RECORD" % path.name)
        rows = {}
        reader = csv.reader(archive.read(record_name).decode("utf-8").splitlines())
        for entry in reader:
            if not entry:
                continue
            rows[entry[0]] = (entry[1] if len(entry) > 1 else "", entry[2] if len(entry) > 2 else "")
        checked = 0
        for name, (hash_spec, size_text) in rows.items():
            if not hash_spec:
                continue
            data = archive.read(name)
            algorithm, _, expected = hash_spec.partition("=")
            if algorithm != "sha256":
                raise CheckFailure("wheel %s uses unsupported RECORD hash %s" % (path.name, algorithm))
            actual = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")
            if actual != expected or str(len(data)) != size_text:
                raise CheckFailure("wheel %s bad RECORD row for %s" % (path.name, name))
            checked += 1
        metadata = archive.read(record_name.replace("RECORD", "METADATA")).decode("utf-8")
        fields = {}
        for line in metadata.splitlines():
            if not line.strip():
                break
            key, _, value = line.partition(":")
            fields[key.strip().lower()] = value.strip()
        entry_points = archive.read(record_name.replace("RECORD", "entry_points.txt")).decode("utf-8")
    if fields.get("name") != spec["name"]:
        raise CheckFailure("wheel %s METADATA name mismatch" % path.name)
    if fields.get("version") != row["version"]:
        raise CheckFailure("wheel %s METADATA version mismatch" % path.name)
    if fields.get("requires-python") != row["requires_python"]:
        raise CheckFailure("wheel %s Requires-Python mismatch" % path.name)
    expected_entry_points = "[console_scripts]\n" + "".join(
        "%s = %s.cli:main\n" % (script, spec["import_name"]) for script in spec["entry_points"]
    )
    if entry_points != expected_entry_points:
        raise CheckFailure("wheel %s entry_points mismatch" % path.name)
    return {"record_rows_checked": checked, "metadata": fields}


def build_wheels(wheel_dir: Path, log) -> list:
    wheel_dir.mkdir(parents=True, exist_ok=True)
    artifacts = []
    for spec in WHEEL_SPECS:
        for row in spec["versions"]:
            data = build_wheel_bytes(spec, row)
            again = build_wheel_bytes(spec, row)
            deterministic = data == again
            path = wheel_dir / wheel_filename(spec, row)
            path.write_bytes(data)
            facts = verify_wheel(path, spec, row)
            artifacts.append(
                {
                    "package": spec["name"],
                    "import_name": spec["import_name"],
                    "version": row["version"],
                    "role": row["role"],
                    "requires_python": row["requires_python"],
                    "entry_points": list(spec["entry_points"]),
                    "filename": path.name,
                    "path": str(path),
                    "sha256": sha256_bytes(data),
                    "size": len(data),
                    "deterministic": deterministic,
                    "record_rows_checked": facts["record_rows_checked"],
                }
            )
            log.check(
                "wheels",
                "deterministic wheel %s %s" % (spec["name"], row["version"]),
                deterministic,
                {"sha256": sha256_bytes(data), "size": len(data)},
            )
    write_json(Path(log.evidence) / "wheels.json", {"artifacts": artifacts})
    return artifacts


# --------------------------------------------------------------------------- loopback index/proxy


class FixtureIndex:
    """Ephemeral loopback CONNECT/TLS proxy serving a bounded PEP 503 fixture index.

    The proxy only terminates CONNECT for the exact fixture hosts. It has no upstream client code
    path: it never opens an outbound socket, so a request cannot be forwarded anywhere.
    """

    def __init__(self, wheel_artifacts: list):
        self.by_package = {}
        self.by_filename = {}
        for artifact in wheel_artifacts:
            key = norm_name(artifact["package"])
            self.by_package.setdefault(key, []).append(artifact)
            self.by_filename[artifact["filename"]] = artifact
        self.hosts = {}
        self.published = {}
        self.unavailable = {}
        self.requests = []
        self.denied = []
        self.lock = threading.Lock()
        self.server = None
        self.thread = None
        self.port = None
        self.context = None
        self.upstream_connections = 0
        self.started_at = None
        self.stopped_at = None

    def configure(self, hosts, certificates) -> None:
        self.hosts = {host: dict(certificates) for host in hosts}
        self.published = {host: {} for host in hosts}

    def publish(self, host: str, package: str, versions: list) -> None:
        with self.lock:
            self.published[host][norm_name(package)] = list(versions)

    def set_unavailable(self, host: str, packages: list) -> None:
        """Serve a typed 503 for the named projects (integrated G "unavailable registry")."""
        with self.lock:
            self.unavailable[host] = sorted({norm_name(name) for name in packages})

    def start(self) -> int:
        if not self.hosts:
            raise FixtureError("index hosts are not configured")
        first = next(iter(self.hosts.values()))
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(first["leaf_certificate"], first["leaf_key"])
        self.context = context
        server = ThreadingHTTPServer(("127.0.0.1", 0), _ProxyHandler)
        server.daemon_threads = True
        server.allow_reuse_address = True
        server.index = self
        self.server = server
        self.port = server.server_address[1]
        if server.server_address[0] != "127.0.0.1":
            raise FixtureError("fixture index bound outside loopback")
        self.thread = threading.Thread(target=server.serve_forever, name="m14-index", daemon=True)
        self.thread.start()
        self.started_at = utc_now()
        return self.port

    def stop(self) -> None:
        if self.server is not None:
            self.server.shutdown()
            self.server.server_close()
            self.server = None
        if self.thread is not None:
            self.thread.join(timeout=5)
            self.thread = None
        self.stopped_at = utc_now()

    def record_request(self, method: str, host: str, path: str, status: int, size: int) -> None:
        with self.lock:
            if len(self.requests) < 5000:
                self.requests.append(
                    {
                        "method": method,
                        "host": host,
                        "path": path,
                        "status": status,
                        "response_bytes": size,
                    }
                )

    def record_denied(self, host: str, detail: str) -> None:
        with self.lock:
            self.denied.append({"host": host, "detail": detail})

    def request_count(self) -> int:
        with self.lock:
            return len(self.requests)

    def request_window(self, since: int) -> list:
        with self.lock:
            return list(self.requests[since:])

    def respond(self, host: str, path: str):
        if host not in self.hosts:
            return 403, "text/plain", b"fixture index: unknown host\n"
        cleaned = path.split("?", 1)[0]
        if cleaned.startswith("/simple/"):
            package = norm_name(cleaned[len("/simple/"):].strip("/"))
            with self.lock:
                unavailable = package in self.unavailable.get(host, [])
            if unavailable:
                return (
                    503,
                    "text/plain",
                    b"fixture index: project intentionally unavailable\n",
                )
            rows = [art for art in self.by_package.get(package, [])]
            with self.lock:
                published = list(self.published.get(host, {}).get(package, []))
            rows = [art for art in rows if art["version"] in published]
            if not rows:
                return 404, "text/plain", b"fixture index: unknown project\n"
            files = [
                {
                    "filename": art["filename"],
                    "url": "/packages/" + art["filename"],
                    "hashes": {"sha256": art["sha256"]},
                    "requires-python": art["requires_python"],
                    "yanked": False,
                }
                for art in sorted(rows, key=lambda item: item["version"])
            ]
            payload = json.dumps(
                {"meta": {"api-version": "1.0"}, "name": package, "files": files}
            ).encode("utf-8")
            return 200, "application/vnd.pypi.simple.v1+json", payload
        if cleaned.startswith("/packages/"):
            filename = cleaned.rsplit("/", 1)[-1]
            artifact = self.by_filename.get(filename)
            if artifact is None:
                return 404, "text/plain", b"fixture index: unknown artifact\n"
            return 200, "application/octet-stream", Path(artifact["path"]).read_bytes()
        return 404, "text/plain", b"fixture index: unsupported path\n"

    def fetch(self, certificate: Path, host: str, path: str, method: str = "GET", timeout=10) -> dict:
        """Fixture-side client proving TLS, host routing and denial with the scratch CA."""
        sock = socket.create_connection(("127.0.0.1", self.port), timeout=timeout)
        try:
            sock.sendall(
                (
                    "CONNECT %s:443 HTTP/1.1\r\nHost: %s:443\r\n\r\n" % (host, host)
                ).encode("ascii")
            )
            head = b""
            while b"\r\n\r\n" not in head:
                chunk = sock.recv(4096)
                if not chunk:
                    break
                head += chunk
            status_line = head.split(b"\r\n", 1)[0].decode("ascii", "replace")
            connect_status = int(status_line.split()[1]) if len(status_line.split()) > 1 else 0
            if connect_status != 200:
                return {"connect_status": connect_status, "status": connect_status, "body": b""}
            context = ssl.create_default_context(cafile=str(certificate))
            tls = context.wrap_socket(sock, server_hostname=host)
            try:
                tls.sendall(
                    (
                        "%s %s HTTP/1.1\r\nHost: %s\r\nConnection: close\r\n\r\n"
                        % (method, path, host)
                    ).encode("ascii")
                )
                response = b""
                while True:
                    chunk = tls.recv(65536)
                    if not chunk:
                        break
                    response += chunk
            finally:
                tls.close()
        finally:
            sock.close()
        header, _, body = response.partition(b"\r\n\r\n")
        status = 0
        lines = header.split(b"\r\n")
        if lines and len(lines[0].split()) > 1:
            status = int(lines[0].split()[1])
        return {"connect_status": connect_status, "status": status, "body": body, "headers": header}

    def snapshot(self) -> dict:
        with self.lock:
            return {
                "bind": "127.0.0.1",
                "port": self.port,
                "hosts": sorted(self.hosts),
                "published": {host: dict(projects) for host, projects in self.published.items()},
                "unavailable": {host: list(names) for host, names in self.unavailable.items()},
                "request_count": len(self.requests),
                "requests": list(self.requests),
                "denied": list(self.denied),
                "upstream_connections": self.upstream_connections,
                "started_at": self.started_at,
                "stopped_at": self.stopped_at,
            }


class _ProxyHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, fmt, *args):
        return

    def do_CONNECT(self):
        index = self.server.index
        host, _, port = self.path.rpartition(":")
        if host not in index.hosts or port != "443":
            index.record_denied(host, "CONNECT %s" % self.path)
            self.send_error(403, "fixture index refuses non-fixture host")
            self.close_connection = True
            return
        self.send_response(200, "Connection Established")
        self.end_headers()
        try:
            tls = index.context.wrap_socket(self.connection, server_side=True)
        except (ssl.SSLError, OSError) as error:
            index.record_denied(host, "tls handshake failed: %r" % (error,))
            self.close_connection = True
            return
        self.connection = tls
        self.rfile = tls.makefile("rb", 65536)
        self.wfile = tls.makefile("wb", 65536)
        self._tls_host = host
        self.close_connection = False
        while not self.close_connection:
            try:
                self.handle_one_request()
            except (ssl.SSLError, ConnectionError, OSError):
                break

    def do_GET(self):
        self._serve(False)

    def do_HEAD(self):
        self._serve(True)

    def _serve(self, head: bool):
        index = self.server.index
        host = getattr(self, "_tls_host", None) or self.headers.get("Host", "")
        status, content_type, body = index.respond(host, self.path)
        self.send_response(status)
        if status == 200:
            self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if not head:
            self.wfile.write(body)
        index.record_request(self.command, host, self.path.split("?", 1)[0], status, len(body))


# --------------------------------------------------------------------------- certificates


def generate_certificates(certs_dir: Path, runner) -> dict:
    certs_dir.mkdir(parents=True, exist_ok=True)
    ca_key = certs_dir / "ca.key"
    ca_cert = certs_dir / "ca.pem"
    leaf_key = certs_dir / "leaf.key"
    leaf_csr = certs_dir / "leaf.csr"
    leaf_cert = certs_dir / "leaf.pem"
    extensions = certs_dir / "leaf.ext"
    extensions.write_text(
        "subjectAltName=DNS:%s,DNS:%s\n"
        "basicConstraints=CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\n"
        "subjectKeyIdentifier=hash\n"
        "authorityKeyIdentifier=keyid,issuer\n" % (PUBLIC_HOST, CUSTOM_HOST),
        encoding="utf-8",
    )
    env = minimal_env()
    for purpose, argv in (
        (
            "cert-ca",
            [
                OPENSSL, "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
                "-keyout", str(ca_key), "-out", str(ca_cert), "-subj", "/CN=M14 fixture CA",
                "-addext", "basicConstraints=critical,CA:TRUE",
                "-addext", "keyUsage=critical,keyCertSign,cRLSign",
                "-addext", "subjectKeyIdentifier=hash",
            ],
        ),
        (
            "cert-leaf-key",
            [
                OPENSSL, "req", "-newkey", "rsa:2048", "-nodes", "-keyout", str(leaf_key),
                "-out", str(leaf_csr), "-subj", "/CN=" + PUBLIC_HOST,
            ],
        ),
        (
            "cert-leaf-sign",
            [
                OPENSSL, "x509", "-req", "-in", str(leaf_csr), "-CA", str(ca_cert),
                "-CAkey", str(ca_key), "-CAcreateserial",
                "-CAserial", str(certs_dir / "ca.srl"), "-days", "2", "-out", str(leaf_cert),
                "-extfile", str(extensions),
            ],
        ),
    ):
        receipt = runner(purpose, argv, env, SHORT_TIMEOUT)
        if receipt["exit"] != 0:
            raise Blocked("certificate generation failed: %s" % purpose)
    return {
        "ca_certificate": str(ca_cert),
        "ca_key": str(ca_key),
        "leaf_certificate": str(leaf_cert),
        "leaf_key": str(leaf_key),
        "leaf_csr": str(leaf_csr),
        "ca_serial": str(certs_dir / "ca.srl"),
        "extensions": str(extensions),
        "ca_sha256": sha256_file(ca_cert),
        "leaf_sha256": sha256_file(leaf_cert),
        "subject_alt_names": [PUBLIC_HOST, CUSTOM_HOST],
        "validity_days": 2,
    }


# --------------------------------------------------------------------------- environment inspection


def read_bounded_text(path: Path, cap: int):
    if path.is_symlink() or not path.is_file():
        raise CheckFailure("proof file is not a regular non-symlink: %s" % path)
    with open(str(path), "rb") as handle:
        data = handle.read(cap + 1)
    truncated = len(data) > cap
    return data[:cap].decode("utf-8", "replace"), {"bytes": len(data[:cap]), "truncated": truncated}


def find_site_packages(env_root: Path) -> Path:
    lib = env_root / "lib"
    candidates = sorted(
        path for path in lib.glob("python*/site-packages") if path.is_dir() and not path.is_symlink()
    )
    if len(candidates) != 1:
        raise CheckFailure("expected one site-packages under %s" % env_root)
    return candidates[0]


def find_dist_info(site_packages: Path, package: str) -> dict:
    wanted = norm_name(package)
    matches = []
    for entry in sorted(site_packages.iterdir()):
        if not entry.is_dir() or entry.is_symlink() or not entry.name.endswith(".dist-info"):
            continue
        stem = entry.name[: -len(".dist-info")]
        distribution = stem.rsplit("-", 1)[0]
        if norm_name(distribution) == wanted:
            matches.append(entry)
    if len(matches) != 1:
        raise CheckFailure(
            "expected one %s dist-info under %s, found %d"
            % (package, site_packages, len(matches))
        )
    return {"path": matches[0], "name": matches[0].name}


def parse_metadata(path: Path) -> dict:
    text, meta = read_bounded_text(path, 262144)
    fields = {}
    for line in text.splitlines():
        if not line.strip():
            break
        key, _, value = line.partition(":")
        fields[key.strip().lower()] = value.strip()
    return {"fields": fields, "read": meta}


def record_rows(path: Path) -> dict:
    text, meta = read_bounded_text(path, 1048576)
    rows = {}
    reader = csv.reader(text.splitlines())
    for entry in reader:
        if not entry:
            continue
        rows[entry[0]] = {
            "hash": entry[1] if len(entry) > 1 else "",
            "size": entry[2] if len(entry) > 2 else "",
        }
    return {"rows": rows, "read": meta}


def verify_record_target(site_packages: Path, record_rel: str, target: Path) -> dict:
    resolved = Path(os.path.realpath(str(site_packages / record_rel)))
    if resolved != physical(target):
        return {"ok": False, "reason": "RECORD path resolves elsewhere", "resolved": str(resolved)}
    if not target.is_file() or target.is_symlink():
        return {"ok": False, "reason": "target is not a regular file"}
    data = target.read_bytes()
    digest = base64.urlsafe_b64encode(hashlib.sha256(data).digest()).rstrip(b"=").decode("ascii")
    return {
        "ok": True,
        "resolved": str(resolved),
        "sha256": digest,
        "size": len(data),
    }


def launcher_facts(layout: dict, package: str) -> dict:
    """The path uv will embed in a generated console script for this layout and package."""
    environment = Path(layout["tools"]) / package
    interpreter = str(environment / "bin" / "python")
    return {
        "layout": layout.get("name"),
        "package": package,
        "environment": str(environment),
        "interpreter": interpreter,
        "bytes": len(interpreter.encode("utf-8")),
        "limit": MAX_LAUNCHER_BYTES,
    }


def supported_launcher_or_refuse(layout: dict, packages, limit=MAX_LAUNCHER_BYTES) -> list:
    """Refuse an unsupported positive layout before any install, write or network access."""
    facts = [launcher_facts(layout, package) for package in packages]
    for entry in facts:
        if entry["bytes"] > limit:
            raise LayoutRefused(
                "positive layout %s would need a %d-byte interpreter launcher (limit %d): %s"
                % (layout.get("name"), entry["bytes"], limit, entry["interpreter"])
            )
    return facts


def inspect_launcher(env_root: Path, script: str) -> dict:
    """Read the generated console script and classify its first line (no execution)."""
    env_root = physical(env_root)
    path = env_root / "bin" / script
    interpreter = str(env_root / "bin" / "python")
    first_line = ""
    if path.is_file() and not path.is_symlink():
        with open(str(path), "rb") as handle:
            first_line = handle.read(4096).split(b"\n", 1)[0].decode("utf-8", "replace")
    expected = "#!" + interpreter
    return {
        "path": str(path),
        "script": script,
        "first_line": first_line,
        "interpreter": interpreter,
        "interpreter_bytes": len(interpreter.encode("utf-8")),
        "limit": MAX_LAUNCHER_BYTES,
        "direct": first_line == expected,
        "shell_trampoline": first_line.startswith("#!") and first_line != expected,
        "expected_first_line": expected,
    }


def describe_environment(env_root: Path, package: str, scripts, bin_root: Path) -> dict:
    env_root = physical(env_root)
    description = {
        "env_root": str(env_root),
        "pyvenv": None,
        "interpreter": None,
        "site_packages": None,
        "dist_info": None,
        "metadata": None,
        "installer": None,
        "scripts": {},
        "shims": {},
        "direct_url": None,
    }
    pyvenv = env_root / "pyvenv.cfg"
    if pyvenv.is_file() and not pyvenv.is_symlink():
        text, read = read_bounded_text(pyvenv, 32768)
        fields = {}
        for line in text.splitlines():
            if "=" in line:
                key, _, value = line.partition("=")
                fields[key.strip()] = value.strip()
        description["pyvenv"] = {"path": str(pyvenv), "fields": fields, "read": read}
    interpreter = env_root / "bin/python"
    if interpreter.exists() or interpreter.is_symlink():
        description["interpreter"] = {
            "path": str(interpreter),
            "is_symlink": interpreter.is_symlink(),
            "link_target": os.readlink(str(interpreter)) if interpreter.is_symlink() else None,
            "realpath": os.path.realpath(str(interpreter)),
        }
    site_packages = find_site_packages(env_root)
    description["site_packages"] = str(site_packages)
    dist_info = find_dist_info(site_packages, package)
    description["dist_info"] = str(dist_info["path"])
    description["metadata"] = parse_metadata(dist_info["path"] / "METADATA")
    installer_path = dist_info["path"] / "INSTALLER"
    if installer_path.is_file():
        description["installer"] = installer_path.read_text(encoding="utf-8").strip()
    rows = record_rows(dist_info["path"] / "RECORD")
    for script in scripts:
        target = env_root / "bin" / script
        rel = None
        for candidate, row in rows["rows"].items():
            if candidate.rsplit("/", 1)[-1] == script and (
                candidate.startswith("../../../bin/") or candidate.startswith("bin/")
            ):
                rel = candidate
                break
        verification = None
        if rel is not None:
            verification = verify_record_target(site_packages, rel, target)
            verification["record_rel"] = rel
            verification["record_hash"] = rows["rows"][rel]["hash"]
            verification["record_size"] = rows["rows"][rel]["size"]
        description["scripts"][script] = {
            "path": str(target),
            "exists": target.exists(),
            "type": (
                "file"
                if target.is_file() and not target.is_symlink()
                else "symlink"
                if target.is_symlink()
                else "absent"
            ),
            "realpath": os.path.realpath(str(target)) if target.exists() else None,
            "sha256": sha256_file(target) if target.is_file() and not target.is_symlink() else None,
            "record": verification,
        }
        shim = bin_root / script
        shim_record = {"path": str(shim), "exists": shim.exists() or shim.is_symlink()}
        if shim.is_symlink():
            shim_record["is_symlink"] = True
            shim_record["link_target"] = os.readlink(str(shim))
            shim_record["realpath"] = os.path.realpath(str(shim))
            shim_record["resolves_to_script"] = Path(os.path.realpath(str(shim))) == physical(target)
        else:
            shim_record["is_symlink"] = False
        description["shims"][script] = shim_record
    direct_url = dist_info["path"] / "direct_url.json"
    if direct_url.is_file():
        text, read = read_bounded_text(direct_url, 65536)
        try:
            payload = json.loads(text)
        except ValueError:
            payload = {"unparsable": True}
        description["direct_url"] = {"path": str(direct_url), "payload": payload, "read": read}
    description["record_rows"] = len(rows["rows"])
    description["record_read"] = rows["read"]
    return description


# --------------------------------------------------------------------------- evidence log


def _slug(text: str) -> str:
    cleaned = "".join(ch if ch.isalnum() else "-" for ch in text.lower())
    while "--" in cleaned:
        cleaned = cleaned.replace("--", "-")
    return cleaned.strip("-")[:60] or "step"


class EventLog:
    def __init__(self, evidence: Path):
        self.evidence = Path(evidence)
        self.evidence.mkdir(parents=True, exist_ok=True)
        (self.evidence / "steps").mkdir(parents=True, exist_ok=True)
        self.steps = []
        self.checks = []
        self.scenarios = []
        self.commands_path = self.evidence / "commands.log"
        self.commands_path.write_text("", encoding="utf-8")
        self.started_at = utc_now()

    def record_step(self, receipt: dict, purpose: str, scenario, profile) -> dict:
        if len(self.steps) >= STEP_LIMIT:
            raise FixtureError("step budget exhausted")
        index = len(self.steps) + 1
        stdout = receipt["stdout"]
        stderr = receipt["stderr"]
        record = {
            "index": index,
            "purpose": purpose,
            "scenario": scenario,
            "launch_argv": receipt["argv"],
            "fixture_argv": receipt.get("fixture_argv", receipt["argv"]),
            "cwd": receipt["cwd"],
            "env": receipt.get("env", {}),
            "sandboxed": receipt.get("sandboxed", False),
            "profile": profile["path"] if profile else None,
            "profile_sha256": profile["sha256"] if profile else None,
            "exit": receipt["exit"],
            "timed_out": receipt["timed_out"],
            "elapsed_ms": receipt["elapsed_ms"],
            "stdout": stdout[:STDIO_EVIDENCE_CAP],
            "stderr": stderr[:STDIO_EVIDENCE_CAP],
            "stdout_bytes": receipt["stdout_bytes"],
            "stderr_bytes": receipt["stderr_bytes"],
            "stdout_truncated": len(stdout) > STDIO_EVIDENCE_CAP,
            "stderr_truncated": len(stderr) > STDIO_EVIDENCE_CAP,
        }
        write_json(self.evidence / "steps" / ("%03d-%s.json" % (index, _slug(purpose))), record)
        with open(str(self.commands_path), "a", encoding="utf-8") as handle:
            handle.write(
                "%03d exit=%s %s\n"
                % (index, record["exit"], " ".join(shell_quote(part) for part in record["launch_argv"]))
            )
        self.steps.append(record)
        return record

    def check(self, scenario: str, name: str, ok: bool, detail=None) -> bool:
        record = {"scenario": scenario, "name": name, "ok": bool(ok), "detail": detail}
        self.checks.append(record)
        if not ok:
            print("FAIL [%s] %s: %s" % (scenario, name, json.dumps(detail, default=str)[:800]))
        return bool(ok)

    def scenario_start(self, scenario_id: str, title: str) -> None:
        self.scenarios.append(
            {"id": scenario_id, "title": title, "started_at": utc_now(), "finished_at": None,
             "ok": None, "failed_checks": []}
        )

    def scenario_end(self, scenario_id: str, ok: bool) -> None:
        for scenario in reversed(self.scenarios):
            if scenario["id"] == scenario_id and scenario["finished_at"] is None:
                scenario["finished_at"] = utc_now()
                scenario["ok"] = ok
                scenario["failed_checks"] = [
                    check["name"]
                    for check in self.checks
                    if check["scenario"] == scenario_id and not check["ok"]
                ]
                return

    def counts(self) -> dict:
        passed = sum(1 for check in self.checks if check["ok"])
        failed = len(self.checks) - passed
        return {"passed": passed, "failed": failed, "total": len(self.checks)}


def shell_quote(value: str) -> str:
    if value and all(ch.isalnum() or ch in "@%_+=:,./-" for ch in value):
        return value
    return "'" + value.replace("'", "'\\''") + "'"


# --------------------------------------------------------------------------- acceptance fixture


TOOL_IDS = {"aider-chat": "aider", "hermes-agent": "hermes"}


class Acceptance:
    def __init__(self, root, artifact_dir, uv_override, base_python, mode,
                 session_timeout=DEFAULT_SESSION_TIMEOUT, cli=None):
        self.root_arg = Path(root)
        self.artifact_dir = Path(artifact_dir) if artifact_dir else None
        self.uv_override = Path(uv_override) if uv_override else None
        self.base_python = str(base_python)
        self.mode = mode
        self.session_timeout = session_timeout
        self.cli_arg = Path(cli) if cli else None
        self.cli_facts = None
        self.integrated = {}
        self.launcher_preflight = []
        self.interface = None
        self.root = None
        self.guard = None
        self.ownership = None
        self.log = None
        self.profiles = {}
        self.layouts = {}
        self.index = None
        self.certificates = None
        self.wheels = []
        self.port = None
        self.uv_path = None
        self.uv_sha256 = None
        self.artifact_record = None
        self.artifact_facts = None
        self.base_python_facts = None
        self.personal_before = None
        self.personal_after = None
        self.unrelated = {}
        self.receipts = {}
        self.published_initial = {}
        self.main_aider = None
        self.main_hermes = None

    # -- setup ------------------------------------------------------------------------------

    def write_profile(self, name: str, proxy_port) -> dict:
        path = self.root / ("seatbelt-%s.sb" % name)
        lines = [
            "(version 1)",
            "(allow default)",
            "(deny file-write*)",
            '(allow file-write* (subpath %s) (literal "/dev/null"))'
            % sandbox_quote(str(self.root)),
            "(deny network*)",
        ]
        if proxy_port is not None:
            lines.append('(allow network-outbound (remote ip "localhost:%d"))' % proxy_port)
        text = "\n".join(lines) + "\n"
        path.write_text(text, encoding="utf-8")
        os.chmod(str(path), 0o400)
        record = {
            "name": name,
            "path": str(path),
            "sha256": sha256_bytes(text.encode("utf-8")),
            "text": text,
            "write_allow": [str(self.root), "/dev/null"],
            "proxy_port": proxy_port,
            "network_allow": (
                ['network-outbound localhost:%d' % proxy_port] if proxy_port is not None else []
            ),
        }
        return record

    def make_layout(self, name: str) -> dict:
        # The physical layout component is deliberately short: it is part of every generated
        # console-script interpreter path, which must stay within MAX_LAUNCHER_BYTES.
        short = SHORT_LAYOUTS.get(name)
        if short is None:
            short = "".join(ch for ch in name if ch.isalnum())[:2] or name[:2]
        base = self.root / LAYOUT_DIR / short
        layout = {
            "name": name,
            "base": str(base),
            "home": str(base / "home"),
            "tmp": str(base / "tmp"),
            "xdg_cache": str(base / "xdg-cache"),
            "xdg_config": str(base / "xdg-config"),
            "xdg_data": str(base / "xdg-data"),
            "xdg_state": str(base / "xdg-state"),
            "xdg_bin": str(base / "xdg-bin"),
            "uv_cache": str(base / "uv-cache"),
            "uv_python": str(base / "uv-python"),
            "pip_cache": str(base / "pip-cache"),
            "tools": str(base / "tools"),
            "bin": str(base / "bin"),
        }
        for value in layout.values():
            if value != name:
                Path(value).mkdir(parents=True, exist_ok=True)
        return layout

    def require_launcher_capacity(self, scenario: str, layout: dict, packages) -> list:
        """Record the launcher bound and refuse an unsupported positive layout before action."""
        facts = supported_launcher_or_refuse(layout, packages)
        for entry in facts:
            self.require(
                scenario,
                "%s launcher interpreter path is within %d bytes" % (entry["package"], MAX_LAUNCHER_BYTES),
                entry["bytes"] <= MAX_LAUNCHER_BYTES,
                entry,
            )
        return facts

    def uv_env(self, layout: dict, network=True, offline=False) -> dict:
        env = minimal_env(
            {
                "HOME": layout["home"],
                "TMPDIR": layout["tmp"],
                "XDG_CACHE_HOME": layout["xdg_cache"],
                "XDG_CONFIG_HOME": layout["xdg_config"],
                "XDG_DATA_HOME": layout["xdg_data"],
                "XDG_STATE_HOME": layout["xdg_state"],
                "XDG_BIN_HOME": layout["xdg_bin"],
                "UV_CACHE_DIR": layout["uv_cache"],
                "UV_PYTHON_INSTALL_DIR": layout["uv_python"],
                "UV_TOOL_DIR": layout["tools"],
                "UV_TOOL_BIN_DIR": layout["bin"],
                "UV_NO_CONFIG": "1",
                "UV_NO_PROGRESS": "1",
                "UV_PYTHON_DOWNLOADS": "never",
                "PYTHONDONTWRITEBYTECODE": "1",
            }
        )
        if network:
            env["HTTPS_PROXY"] = "http://127.0.0.1:%d" % self.port
            env["HTTP_PROXY"] = env["HTTPS_PROXY"]
            env["SSL_CERT_FILE"] = self.certificates["ca_certificate"]
        if offline:
            env["UV_OFFLINE"] = "1"
        return env

    def script_env(self, layout: dict) -> dict:
        return minimal_env(
            {
                "HOME": layout["home"],
                "TMPDIR": layout["tmp"],
                "PYTHONDONTWRITEBYTECODE": "1",
            }
        )

    def venv_env(self, layout: dict) -> dict:
        return minimal_env(
            {
                "HOME": layout["home"],
                "TMPDIR": layout["tmp"],
                "PIP_CACHE_DIR": layout["pip_cache"],
                "PIP_NO_INPUT": "1",
                "PIP_DISABLE_PIP_VERSION_CHECK": "1",
                "PYTHONDONTWRITEBYTECODE": "1",
            }
        )

    def run(
        self,
        purpose: str,
        argv: list,
        env: dict,
        timeout: int = SHORT_TIMEOUT,
        profile_key: str = "network",
        cwd=None,
        scenario=None,
    ) -> dict:
        # Refusals happen here, before any process is spawned: the owned cwd, the root identity and
        # nonce, the live profile digest, and the staged uv digest are all re-verified.
        cwd = verify_owned_cwd(self.root, Path(cwd) if cwd else self.root)
        if self.guard is not None:
            self.guard.revalidate("launch: %s" % purpose)
        profile = self.profiles[profile_key]
        verify_profile_live(profile)
        if self.uv_path is not None and self.uv_sha256 is not None:
            verify_staged_binary(self.uv_path, self.uv_sha256)
        launch = [SANDBOX_EXEC, "-f", profile["path"]] + [str(part) for part in argv]
        receipt = run_plain(launch, cwd, env, timeout)
        receipt["fixture_argv"] = [str(part) for part in argv]
        receipt["env"] = dict(env)
        receipt["sandboxed"] = True
        receipt["profile"] = profile["path"]
        receipt["profile_sha256"] = profile["sha256"]
        self.log.record_step(receipt, purpose, scenario, profile)
        return receipt

    def require(self, scenario: str, name: str, condition, detail=None) -> bool:
        ok = self.log.check(scenario, name, condition, detail)
        if not ok:
            raise CheckFailure("%s: %s" % (scenario, name))
        return True

    def prepare(self) -> None:
        extra = (
            [("artifact directory", self.artifact_dir)]
            if self.artifact_dir is not None
            else None
        )
        record = create_owned_root(self.root_arg, extra_protected=extra)
        self.ownership = record
        self.root = Path(record["physical"])
        self.guard = RootGuard(record)
        self.log = EventLog(self.root / "evidence")
        (self.root / "probes" / "inside").mkdir(parents=True, exist_ok=True)
        (self.root / "wheels").mkdir(parents=True, exist_ok=True)
        (self.root / "certs").mkdir(parents=True, exist_ok=True)
        self.personal_before = snapshot_personal()
        self.profiles["offline"] = self.write_profile("offline", None)
        self.verify_artifact()
        self.base_python_facts = self.inspect_base_python()
        self.layouts["main"] = self.make_layout("main")
        self.wheels = build_wheels(self.root / "wheels", self.log)
        self.certificates = generate_certificates(
            self.root / "certs",
            lambda purpose, argv, env, timeout: self.run(
                purpose, argv, env, timeout, profile_key="offline", scenario="environment"
            ),
        )
        self.index = FixtureIndex(self.wheels)
        self.index.configure(FIXTURE_HOSTS, self.certificates)
        self.port = self.index.start()
        self.profiles["network"] = self.write_profile("network", self.port)
        self.published_initial = {
            PUBLIC_HOST: {"aider-chat": ["0.85.0"], "hermes-agent": ["0.23.1"],
                          "m14-sentinel": ["1.0.0"]},
            CUSTOM_HOST: {"aider-chat": ["0.85.0"]},
        }
        for host, projects in self.published_initial.items():
            for package, versions in projects.items():
                self.index.publish(host, package, versions)
        write_json(
            self.log.evidence / "environment.json",
            {
                "root": record,
                "base_python": self.base_python_facts,
                "artifact": self.artifact_facts,
                "index": {
                    "public_index": PUBLIC_INDEX,
                    "custom_index": CUSTOM_INDEX,
                    "hosts": list(FIXTURE_HOSTS),
                    "proxy_url": "http://127.0.0.1:%d" % self.port,
                    "certificates": {
                        key: value
                        for key, value in self.certificates.items()
                        if "key" not in key
                    },
                },
                "profiles": {
                    name: {key: value for key, value in profile.items() if key != "text"}
                    for name, profile in self.profiles.items()
                },
                "layouts": self.layouts,
                "limitations": list(LIMITATIONS),
            },
        )

    def verify_artifact(self) -> None:
        if self.uv_override is not None:
            raise RootRefused(
                "a direct uv binary path is not supported; provide --artifact-dir with the "
                "pinned archive and checksum"
            )
        if self.artifact_dir is None:
            raise Blocked("--artifact-dir is required")
        self.artifact_record = validate_private_directory(self.artifact_dir)
        self.artifact_dir = Path(self.artifact_record["physical"])
        if is_within(self.artifact_dir, self.root) or self.artifact_dir == self.root:
            raise RootRefused(
                "artifact directory must not be inside the scratch root: %s" % self.artifact_dir
            )
        facts = {"pinned": UV_PIN, "artifact_directory": self.artifact_record}
        archive = artifact_member(self.artifact_dir, UV_PIN["artifact"])
        checksum = artifact_member(self.artifact_dir, UV_PIN["artifact"] + ".sha256")
        binary = artifact_member(self.artifact_dir, UV_PIN["release_dir"], "uv")
        for path, label in (
            (archive, "pinned archive"),
            (checksum, "pinned checksum"),
            (binary, "extracted uv binary"),
        ):
            require_regular_file(path, label)
        checksum_text = checksum.read_text(encoding="utf-8").strip()
        checksum_value = checksum_text.split()[0] if checksum_text else ""
        archive_sha = sha256_file(archive)
        facts.update(
            {
                "archive": str(archive),
                "checksum_file": str(checksum),
                "checksum_value": checksum_value,
                "archive_sha256": archive_sha,
                "archive_size": archive.stat().st_size,
                "source_binary": str(binary),
                "source_binary_sha256": sha256_file(binary),
            }
        )
        self.require(
            "environment",
            "official checksum file matches pin",
            checksum_value == UV_PIN["archive_sha256"],
            {"expected": UV_PIN["archive_sha256"], "observed": checksum_value},
        )
        self.require(
            "environment",
            "archive SHA-256 matches M14-A pin",
            archive_sha == UV_PIN["archive_sha256"],
            {"expected": UV_PIN["archive_sha256"], "observed": archive_sha},
        )
        self.require(
            "environment",
            "archive size matches M14-A pin",
            archive.stat().st_size == UV_PIN["archive_size"],
            {"expected": UV_PIN["archive_size"], "observed": archive.stat().st_size},
        )
        self.require(
            "environment",
            "extracted uv binary SHA-256 matches M14-A pin",
            facts["source_binary_sha256"] == UV_PIN["binary_sha256"],
            {"expected": UV_PIN["binary_sha256"], "observed": facts["source_binary_sha256"]},
        )
        if not os.lstat(str(binary)).st_mode & 0o111:
            raise Blocked("verified uv binary is not executable: %s" % binary)
        staged = self.stage_uv(binary)
        facts.update(
            {
                "staged_binary": str(staged),
                "staged_binary_sha256": sha256_file(staged),
                "executed_binary": str(staged),
                "personal_uv_used": False,
                "artifact_directory_read_only": True,
            }
        )
        self.uv_path = str(staged)
        self.uv_sha256 = UV_PIN["binary_sha256"]
        version = self.run(
            "artifact-version (staged copy inside the owned root)",
            [self.uv_path, "--version"],
            minimal_env(),
            SHORT_TIMEOUT,
            profile_key="offline",
            scenario="environment",
        )
        observed = version["stdout"].strip()
        self.require(
            "environment",
            "pinned uv version line",
            observed == UV_PIN["version_line"],
            {"expected": UV_PIN["version_line"], "observed": observed},
        )
        facts["version_line"] = observed
        self.artifact_facts = facts
        write_json(self.log.evidence / "artifact.json", facts)

    def stage_uv(self, source: Path) -> Path:
        """Copy verified bytes into the fresh owned root and verify the staged file."""
        directory = self.root / "uv"
        directory.mkdir(parents=True, exist_ok=True)
        if physical(directory) != directory:
            raise FixtureError("staged uv directory is not physical: %s" % directory)
        target = directory / "uv"
        shutil.copyfile(str(source), str(target))
        os.chmod(str(target), 0o700)
        verify_staged_binary(target, UV_PIN["binary_sha256"])
        if not os.lstat(str(target)).st_mode & 0o111:
            raise FixtureError("staged uv copy is not executable: %s" % target)
        return target

    def inspect_base_python(self) -> dict:
        path = Path(self.base_python)
        if not path.is_absolute():
            raise Blocked("base interpreter must be an absolute path: %s" % path)
        if not (path.is_file() or path.is_symlink()):
            raise Blocked("base interpreter is missing: %s" % path)
        receipt = self.run(
            "base-python-version",
            [str(path), "--version"],
            minimal_env(),
            SHORT_TIMEOUT,
            profile_key="offline",
            scenario="environment",
        )
        combined = (receipt["stdout"] + receipt["stderr"]).strip()
        version = combined.split()[-1] if combined else ""
        self.require(
            "environment",
            "base interpreter reports Python 3.9+",
            receipt["exit"] == 0 and version.count(".") == 2 and tuple(
                int(part) for part in version.split(".")[:2]
            ) >= (3, 9),
            {"observed": combined, "exit": receipt["exit"]},
        )
        return {
            "path": str(path),
            "realpath": os.path.realpath(str(path)),
            "version": version,
            "version_output": combined,
            "uid": os.lstat(str(path)).st_uid,
        }

    # -- evidence helpers -------------------------------------------------------------------

    def capture_receipt(self, env_root: Path, label: str) -> dict:
        env_root = physical(env_root)
        source = env_root / "uv-receipt.toml"
        if not source.is_file() or source.is_symlink():
            raise CheckFailure("no regular uv-receipt.toml under %s" % env_root)
        data = source.read_bytes()
        destination = self.log.evidence / "receipts" / label / "uv-receipt.toml"
        destination.parent.mkdir(parents=True, exist_ok=True)
        destination.write_bytes(data)
        record = {
            "label": label,
            "source": str(source),
            "copy": str(destination),
            "sha256": sha256_bytes(data),
            "size": len(data),
        }
        self.receipts[label] = record
        return record

    def parse_receipt(self, env_root: Path) -> dict:
        source = physical(env_root) / "uv-receipt.toml"
        text, read = read_bounded_text(source, 65536)
        if read["truncated"]:
            raise CheckFailure("receipt exceeds 64 KiB: %s" % source)
        parsed = parse_toml(text)
        return {
            "path": str(source),
            "sha256": sha256_file(source),
            "size": source.stat().st_size,
            "parsed": parsed,
            "read": read,
        }

    def receipt_facts(self, parsed: dict) -> dict:
        tool = parsed.get("tool")
        if not isinstance(tool, dict):
            raise CheckFailure("receipt has no [tool] table")
        options = tool.get("options", {})
        if not isinstance(options, dict):
            raise CheckFailure("receipt [tool.options] is not a table")
        return {
            "top_level_keys": sorted(parsed),
            "tool_keys": sorted(tool),
            "options_keys": sorted(options),
            "index": options.get("index"),
            "requirements": tool.get("requirements"),
            "python": tool.get("python"),
            "entrypoints": tool.get("entrypoints"),
        }

    def assert_affirmative_public(
        self, scenario: str, parsed: dict, package: str, scripts, bin_root: Path
    ) -> dict:
        facts = self.receipt_facts(parsed)
        self.require(scenario, "receipt has only [tool] at top level", facts["top_level_keys"] == ["tool"], facts["top_level_keys"])
        self.require(
            scenario,
            "receipt has no unexpected [tool] keys",
            set(facts["tool_keys"]) <= {"requirements", "python", "entrypoints", "options"},
            facts["tool_keys"],
        )
        self.require(
            scenario,
            "receipt has no index/source options besides the sole index",
            facts["options_keys"] == ["index"],
            facts["options_keys"],
        )
        indexes = facts["index"]
        self.require(scenario, "receipt records exactly one index", isinstance(indexes, list) and len(indexes) == 1, indexes)
        entry = indexes[0] if isinstance(indexes, list) and indexes else {}
        self.require(
            scenario,
            "sole recorded index is https://pypi.org/simple",
            entry.get("url") == PUBLIC_INDEX,
            entry,
        )
        self.require(
            scenario,
            "sole index record has the observed default shape",
            entry.get("explicit") is False
            and entry.get("default") is True
            and entry.get("format") == "simple"
            and entry.get("authenticate") == "auto"
            and sorted(entry) == ["authenticate", "default", "explicit", "format", "url"],
            entry,
        )
        requirements = facts["requirements"]
        self.require(
            scenario,
            "receipt primary requirement is the unpinned package",
            requirements == [{"name": package}],
            requirements,
        )
        entrypoints = facts["entrypoints"]
        self.require(
            scenario,
            "receipt entrypoints match the distribution's console scripts",
            isinstance(entrypoints, list)
            and sorted(item.get("name") for item in entrypoints) == sorted(scripts)
            and all(set(item) == {"name", "install-path", "from"} for item in entrypoints),
            entrypoints,
        )
        for item in entrypoints or []:
            self.require(
                scenario,
                "entrypoint %s install-path is the managed shim" % item.get("name"),
                item.get("install-path") == str(Path(bin_root) / item["name"]),
                item,
            )
            self.require(
                scenario,
                "entrypoint %s is attributed to %s" % (item.get("name"), package),
                item.get("from") == package,
                item,
            )
        self.require(
            scenario,
            "receipt records the invoked base interpreter path",
            facts["python"] == self.base_python,
            {"expected": self.base_python, "observed": facts["python"]},
        )
        return facts

    def assert_environment_owned(
        self, scenario: str, env_root: Path, package: str, scripts, bin_root: Path, version: str
    ) -> dict:
        description = describe_environment(env_root, package, scripts, bin_root)
        self.require(
            scenario,
            "%s installed version is %s" % (package, version),
            description["metadata"]["fields"].get("version") == version,
            description["metadata"]["fields"],
        )
        self.require(
            scenario,
            "%s INSTALLER is uv" % package,
            description["installer"] == "uv",
            description["installer"],
        )
        pyvenv = description["pyvenv"] or {}
        observed_version = (pyvenv.get("fields") or {}).get("version_info")
        self.require(
            scenario,
            "%s pyvenv.cfg keeps the same base interpreter version" % package,
            observed_version == self.base_python_facts["version"],
            {"expected": self.base_python_facts["version"], "observed": observed_version},
        )
        interpreter = description["interpreter"] or {}
        self.require(
            scenario,
            "%s venv interpreter resolves to the same base interpreter" % package,
            interpreter.get("realpath") == self.base_python_facts["realpath"],
            {"expected": self.base_python_facts["realpath"], "observed": interpreter.get("realpath")},
        )
        # Inspect the launcher that was actually generated. A shell trampoline (uv's fallback for
        # a longer interpreter path) is NOT the supported layout and must never be credited.
        launcher = inspect_launcher(env_root, scripts[0])
        description["launcher"] = launcher
        self.require(
            scenario,
            "%s console script uses the direct interpreter launcher" % package,
            launcher["direct"] is True,
            launcher,
        )
        self.require(
            scenario,
            "%s launcher interpreter path is within %d bytes" % (package, MAX_LAUNCHER_BYTES),
            launcher["interpreter_bytes"] <= MAX_LAUNCHER_BYTES,
            launcher,
        )
        for script in scripts:
            record = description["scripts"][script].get("record") or {}
            self.require(
                scenario,
                "%s RECORD hash and size match %s" % (package, script),
                record.get("ok") is True
                and record.get("record_hash") == "sha256=" + (record.get("sha256") or "")
                and record.get("record_size") == str(record.get("size")),
                record,
            )
            self.require(
                scenario,
                "%s managed shim %s is a symlink to the owned script" % (package, script),
                description["shims"][script].get("is_symlink") is True
                and description["shims"][script].get("resolves_to_script") is True,
                description["shims"][script],
            )
        self.require(
            scenario,
            "%s has no direct_url.json (not a direct source)" % package,
            description["direct_url"] is None,
            description["direct_url"],
        )
        return description

    def run_script(self, scenario: str, layout: dict, executable: Path, expected: str) -> dict:
        receipt = self.run(
            "run %s" % executable.name,
            [str(executable)],
            self.script_env(layout),
            SHORT_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(
            scenario,
            "%s runs and reports %s" % (executable.name, expected),
            receipt["exit"] == 0 and expected in receipt["stdout"],
            {"exit": receipt["exit"], "stdout": receipt["stdout"][:300]},
        )
        return receipt

    def tool_list(self, scenario: str, layout: dict) -> dict:
        receipt = self.run(
            "uv tool list --offline",
            [self.uv_path, "tool", "list", "--offline"],
            self.uv_env(layout, network=False, offline=True),
            SHORT_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(scenario, "uv tool list --offline exits zero", receipt["exit"] == 0, receipt["stderr"][:500])
        return receipt

    def snapshot_unrelated(self) -> dict:
        layout = self.layouts["main"]
        targets = {
            "sentinel_env": Path(layout["tools"]) / "m14-sentinel",
            "sentinel_shim": Path(layout["bin"]) / "m14-sentinel",
            "pip_venv": self.root / "pip-venv",
        }
        return {
            name: snapshot_tree(
                path,
                max_entries=20000,
                max_hash_bytes=1048576,
                max_total_hash=134217728,
            )
            for name, path in targets.items()
        }

    def compare_unrelated(self, scenario: str, before: dict, after: dict, stage: str) -> None:
        for name in sorted(before):
            result = compare_tree(before[name], after[name], require_untruncated=True)
            self.require(
                scenario,
                "%s unchanged after %s" % (name, stage),
                not result["differences"],
                {"differences": result["differences"][:20], "notes": result["notes"]},
            )
            for note in result["notes"]:
                self.log.check(scenario, "%s snapshot note" % name, True, note)

    # -- scenarios --------------------------------------------------------------------------

    def run_probe(self, profile_key: str, canary_dir: Path, other_port: int) -> dict:
        probe = self.root / "probes" / "probe.py"
        if not probe.exists():
            probe.write_text(PROBE_SOURCE, encoding="utf-8")
        layout = self.layouts["main"]
        argv = [
            self.base_python_facts["path"],
            str(probe),
            str(self.root / "probes" / "inside"),
            str(canary_dir / "outside-file"),
            str(canary_dir / "outside-dir"),
            str(self.port),
            str(other_port),
        ]
        receipt = self.run(
            "containment probe (%s)" % profile_key,
            argv,
            minimal_env(
                {
                    "HOME": layout["home"],
                    "TMPDIR": layout["tmp"],
                    "PYTHONDONTWRITEBYTECODE": "1",
                }
            ),
            PROBE_TIMEOUT,
            profile_key=profile_key,
            scenario="environment",
        )
        self.require(
            "environment",
            "containment probe (%s) exits zero" % profile_key,
            receipt["exit"] == 0,
            {"exit": receipt["exit"], "stderr": receipt["stderr"][:500]},
        )
        try:
            result = json.loads(receipt["stdout"].strip().splitlines()[-1])
        except (ValueError, IndexError):
            raise CheckFailure("containment probe output is not JSON: %r" % receipt["stdout"][:500])
        result["_receipt"] = {"exit": receipt["exit"], "profile": profile_key}
        return result

    def scenario_environment(self) -> None:
        scenario = "environment"
        self.guard.revalidate("environment")
        self.require(scenario, "root mode is 0700", stat.S_IMODE(os.lstat(str(self.root)).st_mode) == 0o700)
        for name in ("offline", "network"):
            profile = self.profiles[name]
            self.require(scenario, "%s profile exists" % name, Path(profile["path"]).is_file(), profile["path"])
            self.require(
                scenario,
                "%s profile digest is stable" % name,
                sha256_file(Path(profile["path"])) == profile["sha256"],
                profile["sha256"],
            )
            self.require(
                scenario,
                "%s profile write allow-list is the root and /dev/null" % name,
                profile["write_allow"] == [str(self.root), "/dev/null"],
                profile["write_allow"],
            )
        self.require(
            scenario,
            "network profile allows only the fixture loopback endpoint",
            self.profiles["network"]["network_allow"]
            == ["network-outbound localhost:%d" % self.port],
            self.profiles["network"]["network_allow"],
        )
        self.require(scenario, "offline profile allows no network", self.profiles["offline"]["network_allow"] == [], self.profiles["offline"]["network_allow"])

        # Proxy TLS + routing proof with the scratch CA (fixture side, outside the sandbox).
        ca = Path(self.certificates["ca_certificate"])
        simple = self.index.fetch(ca, PUBLIC_HOST, "/simple/aider-chat/")
        self.require(scenario, "fixture TLS proxy serves the public Simple Index", simple["status"] == 200, {"status": simple["status"]})
        try:
            payload = json.loads(simple["body"].decode("utf-8"))
        except ValueError:
            payload = {}
        self.require(
            scenario,
            "public Simple Index lists only the initially published wheel",
            [item.get("filename") for item in payload.get("files", [])]
            == ["aider_chat-0.85.0-py3-none-any.whl"],
            payload.get("files"),
        )
        wheel = self.index.fetch(ca, PUBLIC_HOST, "/packages/aider_chat-0.85.0-py3-none-any.whl")
        artifact = next(item for item in self.wheels if item["filename"] == "aider_chat-0.85.0-py3-none-any.whl")
        self.require(
            scenario,
            "fixture TLS proxy serves the exact wheel bytes",
            wheel["status"] == 200 and sha256_bytes(wheel["body"]) == artifact["sha256"],
            {"status": wheel["status"], "sha256": sha256_bytes(wheel["body"])},
        )
        denial = self.index.fetch(ca, "upstream.example", "/simple/aider-chat/")
        self.require(
            scenario,
            "fixture proxy refuses a CONNECT to a non-fixture host",
            denial["connect_status"] == 403,
            denial.get("connect_status"),
        )

        # Containment probes under both profiles.
        canary_dir = Path(tempfile.mkdtemp(prefix="agent-lens-m14-canary.", dir=str(self.root.parent)))
        os.chmod(str(canary_dir), 0o700)
        canary_file = canary_dir / "outside-file"
        canary_file.write_text("canary\n", encoding="utf-8")
        canary_sha = sha256_file(canary_file)
        canary_listing = sorted(os.listdir(str(canary_dir)))
        other = socket.socket()
        other.bind(("127.0.0.1", 0))
        other.listen(5)
        other_port = other.getsockname()[1]
        try:
            for profile_key, expected in (
                ("network", {"connect_proxy": True, "connect_other": False}),
                ("offline", {"connect_proxy": False, "connect_other": False}),
            ):
                result = self.run_probe(profile_key, canary_dir, other_port)
                self.require(
                    scenario,
                    "%s probe writes inside the owned root" % profile_key,
                    result.get("write_inside", {}).get("ok") is True,
                    result.get("write_inside"),
                )
                self.require(
                    scenario,
                    "%s probe writes /dev/null" % profile_key,
                    result.get("write_devnull", {}).get("ok") is True,
                    result.get("write_devnull"),
                )
                for key in ("write_outside_file", "create_outside_dir"):
                    entry = result.get(key, {})
                    self.require(
                        scenario,
                        "%s probe refuses %s with an explicit errno" % (profile_key, key),
                        entry.get("ok") is False and entry.get("errno") in (1, 13),
                        entry,
                    )
                self.require(
                    scenario,
                    "%s probe connect to the fixture endpoint is %s"
                    % (profile_key, "allowed" if expected["connect_proxy"] else "denied"),
                    result.get("connect_proxy", {}).get("ok") is expected["connect_proxy"],
                    result.get("connect_proxy"),
                )
                self.require(
                    scenario,
                    "%s probe refuses outbound traffic beyond the fixture endpoint" % profile_key,
                    result.get("connect_other", {}).get("ok") is False
                    and result.get("connect_other", {}).get("errno") in (1, 13),
                    result.get("connect_other"),
                )
            self.require(
                scenario,
                "canary outside the root is byte-identical after probes",
                sha256_file(canary_file) == canary_sha,
            )
            self.require(
                scenario,
                "no entry was created outside the root by the probes",
                sorted(os.listdir(str(canary_dir))) == canary_listing,
                sorted(os.listdir(str(canary_dir))),
            )
        finally:
            other.close()
            for child in sorted(canary_dir.rglob("*"), reverse=True):
                try:
                    child.unlink() if child.is_file() or child.is_symlink() else child.rmdir()
                except OSError:
                    pass
            try:
                canary_dir.rmdir()
            except OSError:
                pass
            self.require(scenario, "canary scratch removed", not canary_dir.exists())

        write_json(
            self.log.evidence / "index-initial.json",
            self.index.snapshot(),
        )

    def scenario_public_positive(self) -> None:
        scenario = "public-positive"
        layout = self.layouts["main"]
        self.require(scenario, "proxy stays loopback-only", self.index.snapshot()["bind"] == "127.0.0.1")
        window = self.index.request_count()
        install = self.run(
            "install aider-chat (unpinned, public default index)",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python,
                "--default-index", PUBLIC_INDEX, "aider-chat",
            ],
            self.uv_env(layout),
            INSTALL_TIMEOUT,
            scenario=scenario,
        )
        self.require(
            scenario,
            "real uv install exits zero",
            install["exit"] == 0 and not install["timed_out"],
            {"exit": install["exit"], "stderr": install["stderr"][-800:]},
        )
        self.require(
            scenario,
            "real uv installed the initial fixture version",
            "+ aider-chat==0.85.0" in install["stderr"] and "0.86.2" not in install["stderr"],
            install["stderr"][-800:],
        )
        env_root = Path(layout["tools"]) / "aider-chat"
        bin_root = Path(layout["bin"])
        description = self.assert_environment_owned(
            scenario, env_root, "aider-chat", ["aider"], bin_root, "0.85.0"
        )
        parsed = self.parse_receipt(env_root)
        facts = self.assert_affirmative_public(
            scenario, parsed["parsed"], "aider-chat", ["aider"], bin_root
        )
        receipt = self.capture_receipt(env_root, "public-installed")
        self.require(
            scenario,
            "captured receipt is byte-identical to the live receipt",
            sha256_file(Path(parsed["path"])) == receipt["sha256"],
            receipt,
        )
        self.run_script(scenario, layout, env_root / "bin/aider", "aider-chat 0.85.0")
        listing = self.tool_list(scenario, layout)
        self.require(
            scenario,
            "uv tool list --offline reports the installed version",
            "aider-chat v0.85.0" in listing["stdout"],
            listing["stdout"][:800],
        )
        window_requests = self.index.request_window(window)
        hosts = sorted({entry["host"] for entry in window_requests})
        self.require(
            scenario,
            "install traffic used only the exact public host",
            hosts == [PUBLIC_HOST],
            hosts,
        )
        unexpected = [entry for entry in window_requests if not entry["path"].startswith(("/simple/aider-chat", "/packages/aider_chat-0.85.0"))]
        self.require(scenario, "install traffic used only the fixture project paths", not unexpected, unexpected[:5])
        write_json(
            self.log.evidence / "public-positive.json",
            {
                "installed": {"version": "0.85.0", "env_root": str(env_root), "shims": [str(bin_root / "aider")]},
                "receipt": dict(facts, path=parsed["path"], sha256=parsed["sha256"], size=parsed["size"]),
                "environment": description,
                "install_argv": install["fixture_argv"],
                "install_exit": install["exit"],
                "install_stderr": install["stderr"][:4000],
                "tool_list": listing["stdout"][:2000],
                "requests": window_requests,
            },
        )
        self.main_aider = {"env_root": env_root, "bin_root": bin_root, "description": description}

    def scenario_siblings_upgrade(self) -> None:
        scenario = "siblings-upgrade"
        layout = self.layouts["main"]
        bin_root = Path(layout["bin"])
        # Independent sibling sentinel environment.
        sentinel = self.run(
            "install sibling sentinel",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python,
                "--default-index", PUBLIC_INDEX, "m14-sentinel",
            ],
            self.uv_env(layout),
            INSTALL_TIMEOUT,
            scenario=scenario,
        )
        self.require(scenario, "sibling sentinel install exits zero", sentinel["exit"] == 0, sentinel["stderr"][-800:])
        sentinel_env = Path(layout["tools"]) / "m14-sentinel"
        self.assert_environment_owned(scenario, sentinel_env, "m14-sentinel", ["m14-sentinel"], bin_root, "1.0.0")
        self.run_script(scenario, layout, sentinel_env / "bin/m14-sentinel", "m14-sentinel 1.0.0")

        # Separate pip virtual environment, installed offline from the local wheel.
        venv = self.root / "pip-venv"
        wheel = next(item for item in self.wheels if item["filename"] == "aider_chat-0.85.0-py3-none-any.whl")
        created = self.run(
            "create pip venv",
            [self.base_python_facts["path"], "-m", "venv", str(venv)],
            self.venv_env(layout),
            SHORT_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(scenario, "pip venv creation exits zero", created["exit"] == 0, created["stderr"][-800:])
        piped = self.run(
            "pip install local aider wheel",
            [
                str(venv / "bin/python"), "-m", "pip", "install", "--no-index", "--no-deps",
                "--no-cache-dir", wheel["path"],
            ],
            self.venv_env(layout),
            SHORT_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(scenario, "pip install of the local wheel exits zero", piped["exit"] == 0, piped["stderr"][-800:])
        self.run_script(scenario, layout, venv / "bin/aider", "aider-chat 0.85.0")
        pip_description = describe_environment(
            venv, "aider-chat", ["aider"], Path(layout["bin"])
        )
        self.require(
            scenario,
            "pip venv INSTALLER is pip",
            pip_description["installer"] == "pip",
            pip_description["installer"],
        )

        self.unrelated["before_upgrade"] = self.snapshot_unrelated()
        pre_bytes = (Path(self.main_aider["env_root"]) / "uv-receipt.toml").read_bytes()

        self.index.publish(PUBLIC_HOST, "aider-chat", ["0.85.0", "0.86.2", "0.87.0"])
        window = self.index.request_count()
        upgrade = self.run(
            "upgrade aider-chat (exact D vector)",
            [
                self.uv_path, "tool", "upgrade", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python, "aider-chat",
            ],
            self.uv_env(layout),
            UPGRADE_TIMEOUT,
            scenario=scenario,
        )
        self.require(
            scenario,
            "real uv upgrade exits zero",
            upgrade["exit"] == 0 and not upgrade["timed_out"],
            {"exit": upgrade["exit"], "stderr": upgrade["stderr"][-800:]},
        )
        self.require(
            scenario,
            "upgrade selected the compatible newer release, not the incompatible one",
            "Updated aider-chat v0.85.0 -> v0.86.2" in upgrade["stderr"]
            and "0.87.0" not in upgrade["stderr"],
            upgrade["stderr"][-800:],
        )
        env_root = Path(self.main_aider["env_root"])
        self.assert_environment_owned(scenario, env_root, "aider-chat", ["aider"], bin_root, "0.86.2")
        parsed_after = self.parse_receipt(env_root)
        self.assert_affirmative_public(scenario, parsed_after["parsed"], "aider-chat", ["aider"], bin_root)
        post_bytes = Path(parsed_after["path"]).read_bytes()
        self.require(
            scenario,
            "uv kept the identical affirmative receipt through upgrade",
            pre_bytes == post_bytes,
            {"before_sha256": sha256_bytes(pre_bytes), "after_sha256": sha256_bytes(post_bytes)},
        )
        self.capture_receipt(env_root, "public-after-upgrade")
        self.run_script(scenario, layout, env_root / "bin/aider", "aider-chat 0.86.2")
        listing = self.tool_list(scenario, layout)
        self.require(scenario, "tool list reports 0.86.2 after upgrade", "aider-chat v0.86.2" in listing["stdout"], listing["stdout"][:800])
        self.require(
            scenario,
            "published incompatible release requires Python >= 3.99",
            next(item for item in self.wheels if item["filename"] == "aider_chat-0.87.0-py3-none-any.whl")["requires_python"] == ">=3.99",
        )
        window_requests = self.index.request_window(window)
        self.require(
            scenario,
            "upgrade traffic used only the exact public host",
            sorted({entry["host"] for entry in window_requests}) == [PUBLIC_HOST],
            sorted({entry["host"] for entry in window_requests}),
        )
        self.unrelated["after_upgrade"] = self.snapshot_unrelated()
        self.compare_unrelated(scenario, self.unrelated["before_upgrade"], self.unrelated["after_upgrade"], "the aider upgrade")

        # A second upgrade with only the incompatible release newer must not advance.
        second = self.run(
            "upgrade aider-chat (only incompatible release newer)",
            list(upgrade["fixture_argv"]),
            self.uv_env(layout),
            UPGRADE_TIMEOUT,
            scenario=scenario,
        )
        self.require(
            scenario,
            "second upgrade exits zero without advancing",
            second["exit"] == 0 and "Nothing to upgrade" in second["stderr"],
            {"exit": second["exit"], "stderr": second["stderr"][-800:]},
        )
        still = describe_environment(env_root, "aider-chat", ["aider"], bin_root)
        self.require(
            scenario,
            "incompatible-only newer release leaves the installed version at 0.86.2",
            still["metadata"]["fields"].get("version") == "0.86.2",
            still["metadata"]["fields"],
        )
        self.unrelated["after_second_upgrade"] = self.snapshot_unrelated()
        self.compare_unrelated(scenario, self.unrelated["before_upgrade"], self.unrelated["after_second_upgrade"], "the incompatible-only upgrade")
        write_json(
            self.log.evidence / "upgrade.json",
            {
                "published": {"aider-chat": ["0.85.0", "0.86.2", "0.87.0"]},
                "upgrade_argv": upgrade["fixture_argv"],
                "upgrade_exit": upgrade["exit"],
                "upgrade_stderr": upgrade["stderr"][:4000],
                "receipt_before_sha256": sha256_bytes(pre_bytes),
                "receipt_after_sha256": sha256_bytes(post_bytes),
                "receipt_bytes_identical": pre_bytes == post_bytes,
                "second_upgrade_argv": second["fixture_argv"],
                "second_upgrade_exit": second["exit"],
                "second_upgrade_stderr": second["stderr"][:4000],
                "requests": window_requests,
            },
        )

    def scenario_multi_shim(self) -> None:
        scenario = "multi-shim"
        layout = self.layouts["main"]
        bin_root = Path(layout["bin"])
        scripts = ["hermes", "hermes-agent", "hermes-acp"]
        install = self.run(
            "install hermes-agent (unpinned, public default index)",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python,
                "--default-index", PUBLIC_INDEX, "hermes-agent",
            ],
            self.uv_env(layout),
            INSTALL_TIMEOUT,
            scenario=scenario,
        )
        self.require(scenario, "hermes-agent install exits zero", install["exit"] == 0, install["stderr"][-800:])
        self.require(
            scenario,
            "hermes-agent install reports all three executables",
            "Installed 3 executables" in install["stderr"],
            install["stderr"][-800:],
        )
        env_root = Path(layout["tools"]) / "hermes-agent"
        self.assert_environment_owned(scenario, env_root, "hermes-agent", scripts, bin_root, "0.23.1")
        parsed = self.parse_receipt(env_root)
        self.assert_affirmative_public(scenario, parsed["parsed"], "hermes-agent", scripts, bin_root)
        for script in scripts:
            self.run_script(scenario, layout, env_root / "bin" / script, "hermes-agent 0.23.1")
        pre_bytes = Path(parsed["path"]).read_bytes()
        self.index.publish(PUBLIC_HOST, "hermes-agent", ["0.23.1", "0.24.0", "0.25.0"])
        upgrade = self.run(
            "upgrade hermes-agent (exact D vector)",
            [
                self.uv_path, "tool", "upgrade", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python, "hermes-agent",
            ],
            self.uv_env(layout),
            UPGRADE_TIMEOUT,
            scenario=scenario,
        )
        self.require(scenario, "hermes-agent upgrade exits zero", upgrade["exit"] == 0, upgrade["stderr"][-800:])
        self.require(
            scenario,
            "hermes-agent upgrade selected 0.24.0 and kept all shims",
            "Updated hermes-agent v0.23.1 -> v0.24.0" in upgrade["stderr"]
            and "Installed 3 executables" in upgrade["stderr"],
            upgrade["stderr"][-1000:],
        )
        self.assert_environment_owned(scenario, env_root, "hermes-agent", scripts, bin_root, "0.24.0")
        parsed_after = self.parse_receipt(env_root)
        self.assert_affirmative_public(scenario, parsed_after["parsed"], "hermes-agent", scripts, bin_root)
        post_bytes = Path(parsed_after["path"]).read_bytes()
        self.require(
            scenario,
            "uv kept the identical multi-entrypoint receipt through upgrade",
            pre_bytes == post_bytes,
            {"before_sha256": sha256_bytes(pre_bytes), "after_sha256": sha256_bytes(post_bytes)},
        )
        self.capture_receipt(env_root, "hermes-multishim")
        self.run_script(scenario, layout, env_root / "bin/hermes-acp", "hermes-agent 0.24.0")
        write_json(
            self.log.evidence / "multi-shim.json",
            {
                "entry_points": scripts,
                "install_argv": install["fixture_argv"],
                "upgrade_argv": upgrade["fixture_argv"],
                "upgrade_stderr": upgrade["stderr"][:4000],
                "receipt_before_sha256": sha256_bytes(pre_bytes),
                "receipt_after_sha256": sha256_bytes(post_bytes),
                "receipt_bytes_identical": pre_bytes == post_bytes,
                "environment": parsed_after["parsed"],
            },
        )
        self.main_hermes = {"env_root": env_root, "bin_root": bin_root}

    def scenario_provenance_witnesses(self) -> None:
        scenario = "provenance-witnesses"
        # Unknown provenance: implicit default index, no index record in the receipt.
        unknown_layout = self.make_layout("unknown")
        window = self.index.request_count()
        unknown = self.run(
            "install aider-chat with an implicit default index (unknown witness)",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python, "aider-chat",
            ],
            self.uv_env(unknown_layout),
            INSTALL_TIMEOUT,
            scenario=scenario,
        )
        self.require(scenario, "unknown-provenance witness install exits zero", unknown["exit"] == 0, unknown["stderr"][-800:])
        unknown_env = Path(unknown_layout["tools"]) / "aider-chat"
        unknown_receipt = self.parse_receipt(unknown_env)
        unknown_facts = self.receipt_facts(unknown_receipt["parsed"])
        self.require(
            scenario,
            "unknown-provenance receipt records no index at all",
            "options" not in unknown_receipt["parsed"].get("tool", {})
            or not unknown_facts["options_keys"],
            unknown_facts,
        )
        self.capture_receipt(unknown_env, "seed-unknown")
        unknown_requests = self.index.request_window(window)
        self.require(
            scenario,
            "unknown witness used the implicit fixture transport only",
            sorted({entry["host"] for entry in unknown_requests}) == [PUBLIC_HOST],
            sorted({entry["host"] for entry in unknown_requests}),
        )

        # Custom provenance: a sole non-public index.
        custom_layout = self.make_layout("custom")
        window = self.index.request_count()
        custom = self.run(
            "install aider-chat from a custom fixture index",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python,
                "--default-index", CUSTOM_INDEX, "aider-chat",
            ],
            self.uv_env(custom_layout),
            INSTALL_TIMEOUT,
            scenario=scenario,
        )
        self.require(scenario, "custom-provenance witness install exits zero", custom["exit"] == 0, custom["stderr"][-800:])
        custom_env = Path(custom_layout["tools"]) / "aider-chat"
        custom_receipt = self.parse_receipt(custom_env)
        custom_facts = self.receipt_facts(custom_receipt["parsed"])
        index = (custom_facts["index"] or [{}])[0]
        self.require(
            scenario,
            "custom-provenance receipt records exactly the custom index",
            isinstance(custom_facts["index"], list)
            and len(custom_facts["index"]) == 1
            and index.get("url") == CUSTOM_INDEX,
            custom_facts["index"],
        )
        self.require(
            scenario,
            "custom-provenance receipt is not an affirmative public record",
            index.get("url") != PUBLIC_INDEX,
            index,
        )
        self.capture_receipt(custom_env, "seed-custom")
        custom_requests = self.index.request_window(window)
        self.require(
            scenario,
            "custom witness never contacted the public host",
            sorted({entry["host"] for entry in custom_requests}) == [CUSTOM_HOST],
            sorted({entry["host"] for entry in custom_requests}),
        )

        # Direct provenance: a local wheel path, no index traffic at all.
        direct_layout = self.make_layout("direct")
        wheel = next(item for item in self.wheels if item["filename"] == "aider_chat-0.85.0-py3-none-any.whl")
        window = self.index.request_count()
        direct = self.run(
            "install aider-chat from a direct wheel path",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python, wheel["path"],
            ],
            self.uv_env(direct_layout, network=False),
            INSTALL_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(scenario, "direct-source witness install exits zero", direct["exit"] == 0, direct["stderr"][-800:])
        direct_env = Path(direct_layout["tools"]) / "aider-chat"
        direct_receipt = self.parse_receipt(direct_env)
        direct_facts = self.receipt_facts(direct_receipt["parsed"])
        requirements = direct_facts["requirements"] or [{}]
        self.require(
            scenario,
            "direct-source receipt names the wheel path",
            len(requirements) == 1 and requirements[0].get("path") == wheel["path"],
            requirements,
        )
        self.require(
            scenario,
            "direct-source receipt records no index",
            not direct_facts["options_keys"],
            direct_facts["options_keys"],
        )
        direct_description = describe_environment(direct_env, "aider-chat", ["aider"], Path(direct_layout["bin"]))
        direct_url = (direct_description.get("direct_url") or {}).get("payload") or {}
        self.require(
            scenario,
            "direct-source receipt is backed by a file:// direct_url.json",
            str(direct_url.get("url", "")).startswith("file://"),
            direct_url,
        )
        self.capture_receipt(direct_env, "seed-direct")
        self.require(
            scenario,
            "direct witness made no index request",
            self.index.request_count() == window,
            self.index.request_count() - window,
        )
        write_json(
            self.log.evidence / "provenance-witnesses.json",
            {
                "label": "genuine receipts seeded for a later production refusal test; no refusal is claimed here",
                "unknown": {"receipt": unknown_receipt["parsed"], "requests": unknown_requests},
                "custom": {"receipt": custom_receipt["parsed"], "requests": custom_requests},
                "direct": {"receipt": direct_receipt["parsed"], "direct_url": direct_url},
            },
        )

    def scenario_offline_local(self) -> None:
        scenario = "offline-local"
        layout = self.layouts["main"]
        self.index.stop()
        self.require(scenario, "fixture index stopped", self.index.server is None)
        closed = True
        probe = socket.socket()
        try:
            probe.settimeout(1)
            probe.connect(("127.0.0.1", self.port))
            closed = False
        except OSError:
            closed = True
        finally:
            probe.close()
        self.require(scenario, "fixture index port is closed", closed)

        before = self.index.request_count()
        listing = self.tool_list(scenario, layout)
        for expected in ("aider-chat v0.86.2", "hermes-agent v0.24.0", "m14-sentinel v1.0.0"):
            self.require(
                scenario,
                "offline inventory reports %s" % expected,
                expected in listing["stdout"],
                listing["stdout"][:1200],
            )
        for package, scripts, env_root in (
            ("aider-chat", ["aider"], Path(self.main_aider["env_root"])),
            ("hermes-agent", ["hermes", "hermes-agent", "hermes-acp"], Path(self.main_hermes["env_root"])),
        ):
            description = describe_environment(env_root, package, scripts, Path(layout["bin"]))
            self.require(
                scenario,
                "%s local RECORD proof needs no network" % package,
                all((description["scripts"][script]["record"] or {}).get("ok") for script in scripts),
                {script: description["scripts"][script]["record"] for script in scripts},
            )
            parsed = self.parse_receipt(env_root)
            self.assert_affirmative_public(scenario, parsed["parsed"], package, scripts, Path(layout["bin"]))

        negative_layout = self.make_layout("offline-negative")
        self.require_launcher_capacity(scenario, negative_layout, ["aider-chat"])
        negative = self.run(
            "offline install refusal (network denied)",
            [
                self.uv_path, "tool", "install", "--offline", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python, "aider-chat",
            ],
            self.uv_env(negative_layout, network=False, offline=True),
            SHORT_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(
            scenario,
            "offline install fails without network",
            negative["exit"] not in (0, None) and not negative["timed_out"],
            {"exit": negative["exit"], "stderr": negative["stderr"][-600:]},
        )
        self.require(
            scenario,
            "failed offline install leaves no environment",
            not (Path(negative_layout["tools"]) / "aider-chat").exists(),
        )
        self.require(
            scenario,
            "offline work made no index request",
            self.index.request_count() == before,
            self.index.request_count() - before,
        )
        write_json(
            self.log.evidence / "offline.json",
            {
                "proxy_stopped": True,
                "tool_list_argv": listing["fixture_argv"],
                "tool_list_stdout": listing["stdout"][:4000],
                "offline_install_argv": negative["fixture_argv"],
                "offline_install_exit": negative["exit"],
                "offline_install_stderr": negative["stderr"][:4000],
                "requests_during_offline": 0,
            },
        )

    def scenario_uninstall(self) -> None:
        scenario = "uninstall"
        layout = self.layouts["main"]
        bin_root = Path(layout["bin"])
        before = self.snapshot_unrelated()
        hermes_env = Path(self.main_hermes["env_root"])
        hermes = self.run(
            "uninstall hermes-agent (exact R7 vector)",
            [self.uv_path, "tool", "uninstall", "--no-progress", "hermes-agent"],
            self.uv_env(layout, network=False, offline=True),
            UNINSTALL_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(
            scenario,
            "hermes-agent uninstall exits zero",
            hermes["exit"] == 0 and not hermes["timed_out"],
            {"exit": hermes["exit"], "stderr": hermes["stderr"][-800:]},
        )
        self.require(
            scenario,
            "hermes-agent uninstall removes all three managed executables",
            "Uninstalled 3 executables" in hermes["stderr"],
            hermes["stderr"][-800:],
        )
        self.require(scenario, "hermes-agent environment is absent", not hermes_env.exists())
        for script in ("hermes", "hermes-agent", "hermes-acp"):
            shim = bin_root / script
            self.require(scenario, "%s shim is absent" % script, not shim.exists() and not shim.is_symlink())

        aider_env = Path(self.main_aider["env_root"])
        aider = self.run(
            "uninstall aider-chat (exact R7 vector)",
            [self.uv_path, "tool", "uninstall", "--no-progress", "aider-chat"],
            self.uv_env(layout, network=False, offline=True),
            UNINSTALL_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(
            scenario,
            "aider-chat uninstall exits zero",
            aider["exit"] == 0 and not aider["timed_out"],
            {"exit": aider["exit"], "stderr": aider["stderr"][-800:]},
        )
        self.require(scenario, "aider-chat environment is absent", not aider_env.exists())
        self.require(scenario, "aider shim is absent", not (bin_root / "aider").exists())
        listing = self.tool_list(scenario, layout)
        self.require(
            scenario,
            "uv tool list no longer reports the uninstalled tools",
            "aider-chat" not in listing["stdout"] and "hermes-agent" not in listing["stdout"],
            listing["stdout"][:800],
        )
        after = self.snapshot_unrelated()
        self.compare_unrelated(scenario, before, after, "both uv uninstalls")
        self.require(
            scenario,
            "sibling sentinel remains installed",
            (Path(layout["tools"]) / "m14-sentinel").is_dir() and (bin_root / "m14-sentinel").is_symlink(),
        )
        write_json(
            self.log.evidence / "uninstall.json",
            {
                "hermes_argv": hermes["fixture_argv"],
                "hermes_exit": hermes["exit"],
                "hermes_stderr": hermes["stderr"][:4000],
                "aider_argv": aider["fixture_argv"],
                "aider_exit": aider["exit"],
                "aider_stderr": aider["stderr"][:4000],
                "removed": [str(hermes_env), str(aider_env), str(bin_root / "hermes"), str(bin_root / "aider")],
            },
        )

    def scenario_host_install(self) -> None:
        """Install both fixture packages for the pre-F Swift host (no mutation is claimed).

        The host binds these exact installed facts. The compatible newer release is published
        afterwards (the M14-A unpinned old->new pattern), so the real Core PyPI probe has a
        candidate while the receipt keeps its installed, unpinned requirement.
        """
        scenario = "host-install"
        layout = self.layouts["main"]
        bin_root = Path(layout["bin"])
        evidence = {}
        for spec in WHEEL_SPECS:
            tool_id = HOST_TOOL_IDS.get(spec["name"])
            if tool_id is None:
                continue
            self.require_launcher_capacity(scenario, layout, [spec["name"]])
            installed = spec["versions"][0]
            install = self.run(
                "install %s (unpinned, public default index)" % spec["name"],
                [
                    self.uv_path, "tool", "install", "--no-config", "--no-progress",
                    "--no-python-downloads", "--python", self.base_python,
                    "--default-index", PUBLIC_INDEX, spec["name"],
                ],
                self.uv_env(layout),
                INSTALL_TIMEOUT,
                scenario=scenario,
            )
            self.require(
                scenario,
                "%s host install exits zero" % spec["name"],
                install["exit"] == 0 and not install["timed_out"],
                {"exit": install["exit"], "stderr": install["stderr"][-800:]},
            )
            env_root = Path(layout["tools"]) / spec["name"]
            description = self.assert_environment_owned(
                scenario, env_root, spec["name"], list(spec["entry_points"]),
                bin_root, installed["version"],
            )
            parsed = self.parse_receipt(env_root)
            facts = self.assert_affirmative_public(
                scenario, parsed["parsed"], spec["name"], list(spec["entry_points"]), bin_root
            )
            receipt = self.capture_receipt(env_root, "host-%s-installed" % tool_id)
            self.run_script(
                scenario,
                layout,
                env_root / "bin" / spec["entry_points"][0],
                "%s %s" % (spec["name"], installed["version"]),
            )
            published = [
                row["version"] for row in spec["versions"]
                if row["role"] in ("installed", "compatible")
            ]
            self.index.publish(PUBLIC_HOST, spec["name"], published)
            evidence[tool_id] = {
                "package": spec["name"],
                "installed_version": installed["version"],
                "published_versions": published,
                "environment": str(env_root),
                "managed_shims": [str(bin_root / name) for name in spec["entry_points"]],
                "launcher": description.get("launcher"),
                "receipt": dict(facts, path=parsed["path"], sha256=parsed["sha256"], size=parsed["size"]),
                "receipt_copy": receipt["copy"],
                "install_argv": install["fixture_argv"],
                "install_exit": install["exit"],
            }
            if tool_id == "aider":
                self.main_aider = {"env_root": env_root, "bin_root": bin_root, "description": description}
            else:
                self.main_hermes = {"env_root": env_root, "bin_root": bin_root, "description": description}
        write_json(
            self.log.evidence / "host-install.json",
            {
                "label": "pre-F host inputs; no update/uninstall/preview execution is claimed",
                "launcher_limit": MAX_LAUNCHER_BYTES,
                "launcher_preflight": self.launcher_preflight,
                "tools": evidence,
            },
        )

    # -- integrated G setup ---------------------------------------------------------------

    def verify_cli(self) -> None:
        if self.cli_arg is None:
            raise Blocked("--cli is required for the integrated G host session")
        path = self.cli_arg
        if not path.is_absolute():
            raise Blocked("the shipping CLI path must be absolute: %s" % path)
        resolved = Path(os.path.realpath(str(path)))
        if str(resolved) != str(path):
            raise RootRefused("the shipping CLI path is not physical: %s" % path)
        if not path.is_file() or path.is_symlink():
            raise Blocked("the shipping CLI is not a regular file: %s" % path)
        if is_within(path, self.root):
            raise RootRefused("the shipping CLI must be outside the fixture root: %s" % path)
        stat_result = os.lstat(str(path))
        if not stat_result.st_mode & 0o111:
            raise Blocked("the shipping CLI is not executable: %s" % path)
        self.cli_facts = {
            "path": str(path),
            "sha256": sha256_file(path),
            "size": stat_result.st_size,
            "uid": stat_result.st_uid,
            "mode": stat.S_IMODE(stat_result.st_mode),
            "outside_root": True,
            "read_only": True,
        }

    def create_venv(self, scenario: str, venv: Path) -> dict:
        receipt = self.run(
            "create scratch venv %s" % venv.name,
            [self.base_python, "-m", "venv", str(venv)],
            minimal_env({"HOME": self.layouts["main"]["home"],
                         "TMPDIR": self.layouts["main"]["tmp"],
                         "PYTHONDONTWRITEBYTECODE": "1"}),
            SHORT_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(
            scenario,
            "scratch venv %s is created offline" % venv.name,
            receipt["exit"] == 0 and (venv / "bin" / "python").exists(),
            {"exit": receipt["exit"], "stderr": receipt["stderr"][-500:]},
        )
        return receipt

    def pip_install_offline(self, scenario: str, venv: Path, requirement: str) -> dict:
        wheel_dir = self.root / "wheels"
        receipt = self.run(
            "pip install %s into %s (local wheels only)" % (requirement, venv.name),
            [
                str(venv / "bin" / "python"), "-m", "pip", "install",
                "--no-index", "--find-links", str(wheel_dir),
                "--disable-pip-version-check", "--no-input", requirement,
            ],
            minimal_env({"HOME": self.layouts["main"]["home"],
                         "TMPDIR": self.layouts["main"]["tmp"],
                         "PIP_CACHE_DIR": self.layouts["main"]["pip_cache"],
                         "PIP_CONFIG_FILE": os.devnull,
                         "PYTHONDONTWRITEBYTECODE": "1"}),
            SHORT_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(
            scenario,
            "pip installed %s into %s from the fixture wheels only" % (requirement, venv.name),
            receipt["exit"] == 0,
            {"exit": receipt["exit"], "stderr": receipt["stderr"][-800:]},
        )
        return receipt

    def scenario_integrated_setup(self) -> None:
        """Install both uv tools, the sentinel, and the pip/pipx/shadow/seed facts.

        Only setup installs run here. The integrated Swift host drives the production
        InventoryViewModel preview/Cancel/Confirm/rescan/uninstall journeys afterwards, against
        the loopback transport this session keeps alive.
        """
        scenario = "integrated-setup"
        layout = self.layouts["main"]
        bin_root = Path(layout["bin"])
        self.verify_cli()
        installed = {}
        for spec in WHEEL_SPECS:
            if spec["name"] == "m14-sentinel":
                continue
            self.require_launcher_capacity(scenario, layout, [spec["name"]])
            installed_row = spec["versions"][0]
            install = self.run(
                "install %s (unpinned, public default index)" % spec["name"],
                [
                    self.uv_path, "tool", "install", "--no-config", "--no-progress",
                    "--no-python-downloads", "--python", self.base_python,
                    "--default-index", PUBLIC_INDEX, spec["name"],
                ],
                self.uv_env(layout),
                INSTALL_TIMEOUT,
                scenario=scenario,
            )
            self.require(
                scenario,
                "%s integrated install exits zero" % spec["name"],
                install["exit"] == 0 and not install["timed_out"],
                {"exit": install["exit"], "stderr": install["stderr"][-800:]},
            )
            env_root = Path(layout["tools"]) / spec["name"]
            description = self.assert_environment_owned(
                scenario, env_root, spec["name"], list(spec["entry_points"]),
                bin_root, installed_row["version"],
            )
            parsed = self.parse_receipt(env_root)
            facts = self.assert_affirmative_public(
                scenario, parsed["parsed"], spec["name"], list(spec["entry_points"]), bin_root
            )
            receipt = self.capture_receipt(
                env_root, "integrated-%s-installed" % HOST_TOOL_IDS[spec["name"]]
            )
            self.run_script(
                scenario, layout, env_root / "bin" / spec["entry_points"][0],
                "%s %s" % (spec["name"], installed_row["version"]),
            )
            installed[HOST_TOOL_IDS[spec["name"]]] = {
                "package": spec["name"],
                "installed_version": installed_row["version"],
                "environment": str(env_root),
                "managed_shims": [str(bin_root / name) for name in spec["entry_points"]],
                "receipt": dict(
                    facts, path=parsed["path"], sha256=parsed["sha256"], size=parsed["size"]
                ),
                "receipt_copy": receipt["copy"],
                "launcher": description.get("launcher"),
                "install_argv": install["fixture_argv"],
                "install_exit": install["exit"],
            }
            # Publish every built release after the install: the host's probe must prefer the
            # compatible release and record the incompatible release as skipped, then report
            # `.pythonInterpreterIncompatible` once the compatible one is installed.
            self.index.publish(
                PUBLIC_HOST, spec["name"], [row["version"] for row in spec["versions"]]
            )

        # Independent sibling sentinel (uv tool), installed offline-independent after the rest.
        sentinel_spec = next(spec for spec in WHEEL_SPECS if spec["name"] == "m14-sentinel")
        sentinel_install = self.run(
            "install sibling sentinel (unpinned, public default index)",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python,
                "--default-index", PUBLIC_INDEX, sentinel_spec["name"],
            ],
            self.uv_env(layout),
            INSTALL_TIMEOUT,
            scenario=scenario,
        )
        self.require(
            scenario,
            "sibling sentinel install exits zero",
            sentinel_install["exit"] == 0 and not sentinel_install["timed_out"],
            {"exit": sentinel_install["exit"], "stderr": sentinel_install["stderr"][-800:]},
        )
        sentinel_env = Path(layout["tools"]) / sentinel_spec["name"]
        self.require(
            scenario,
            "sibling sentinel environment and shim exist",
            sentinel_env.is_dir()
            and (bin_root / sentinel_spec["entry_points"][0]).is_symlink(),
            str(sentinel_env),
        )

        # Scratch pip venv: real pip install from the generated wheels, no index traffic.
        pip_venv = Path(layout["base"]) / "pip-venv"
        self.create_venv(scenario, pip_venv)
        self.pip_install_offline(scenario, pip_venv, "aider-chat==0.85.0")
        pip_script = pip_venv / "bin" / "aider"
        self.require(
            scenario,
            "pip venv installed the console script with a direct interpreter launcher",
            pip_script.is_file() and script_first_line(pip_script) == "#!%s" % (pip_venv / "bin" / "python"),
            {"script": str(pip_script), "first_line": script_first_line(pip_script)},
        )
        self.run_script(scenario, layout, pip_script, "aider-chat 0.85.0")
        pip_environment = describe_environment(pip_venv, "aider-chat", ["aider"], pip_venv / "bin")
        self.require(
            scenario,
            "pip venv metadata is the installed 0.85.0 distribution with INSTALLER=pip",
            pip_environment["metadata"]["fields"].get("version") == "0.85.0"
            and pip_environment["installer"] == "pip",
            {
                "metadata": pip_environment["metadata"]["fields"],
                "installer": pip_environment["installer"],
            },
        )

        # Hand-built but faithful pipx 0.12 layout over a real pip venv (pipx is the app shim).
        pipx_root = Path(layout["base"]) / "pipx"
        pipx_env = pipx_root / "venvs" / "aider-chat"
        pipx_bin = pipx_root / "bin"
        pipx_bin.mkdir(parents=True, exist_ok=True)
        self.create_venv(scenario, pipx_env)
        self.pip_install_offline(scenario, pipx_env, "aider-chat==0.85.0")
        pipx_script = pipx_env / "bin" / "aider"
        pipx_app = pipx_bin / "aider"
        if pipx_app.exists() or pipx_app.is_symlink():
            pipx_app.unlink()
        os.symlink(str(pipx_script), str(pipx_app))
        write_json(
            pipx_env / "pipx_metadata.json",
            {
                "pipx_metadata_version": "0.12",
                "backend": "pip",
                "main_package": {
                    "package": "aider-chat",
                    "package_or_url": "aider-chat",
                    "apps": ["aider"],
                    "app_paths": [{"__Path__": str(pipx_script)}],
                    "pip_args": [],
                },
            },
        )
        self.run_script(scenario, layout, pipx_app, "aider-chat 0.85.0")
        self.require(
            scenario,
            "pipx app shim resolves to the pip venv console script",
            pipx_app.is_symlink()
            and os.path.realpath(str(pipx_app)) == os.path.realpath(str(pipx_script)),
            str(pipx_app),
        )

        # A foreign shadow of each selected executable under the declared ~/.local/bin root.
        shadow_dir = Path(layout["home"]) / ".local" / "bin"
        shadow_dir.mkdir(parents=True, exist_ok=True)
        shadow_aider = shadow_dir / "aider"
        if shadow_aider.exists() or shadow_aider.is_symlink():
            shadow_aider.unlink()
        os.symlink(str(pip_script), str(shadow_aider))
        foreign_hermes = Path(layout["base"]) / "foreign" / "bin" / "hermes"
        foreign_hermes.parent.mkdir(parents=True, exist_ok=True)
        foreign_hermes.write_text("#!/bin/sh\necho hermes-agent 0.23.1\n", encoding="utf-8")
        os.chmod(str(foreign_hermes), 0o755)
        shadow_hermes = shadow_dir / "hermes"
        if shadow_hermes.exists() or shadow_hermes.is_symlink():
            shadow_hermes.unlink()
        os.symlink(str(foreign_hermes), str(shadow_hermes))

        # Genuine custom, direct and unknown receipts (production refusal inputs).
        seeds = self.seed_provenance_witnesses(scenario)

        self.integrated = {
            "label": "integrated G fixture setup; the Swift host drives the product journeys",
            "tools": installed,
            "sentinel": {
                "package": sentinel_spec["name"],
                "version": sentinel_spec["versions"][0]["version"],
                "environment": str(sentinel_env),
                "managed_shim": str(bin_root / sentinel_spec["entry_points"][0]),
            },
            "pip": {
                "package": "aider-chat",
                "version": "0.85.0",
                "environment": str(pip_venv),
                "script": str(pip_script),
                "bin": str(pip_venv / "bin"),
                "installer": pip_environment["installer"],
            },
            "pipx": {
                "package": "aider-chat",
                "version": "0.85.0",
                "environment": str(pipx_env),
                "script": str(pipx_script),
                "app": str(pipx_app),
                "bin": str(pipx_bin),
            },
            "shadow": {"aider": str(shadow_aider), "hermes": str(shadow_hermes)},
            "seeds": seeds,
            "cli": self.cli_facts,
        }
        write_json(self.log.evidence / "integrated-setup.json", self.integrated)

    def seed_provenance_witnesses(self, scenario: str) -> dict:
        """Real uv installs producing genuine custom, direct and unknown receipts."""
        seeds = {}
        # Unknown: implicit index, no index record at all.
        unknown_layout = self.make_layout("unknown")
        unknown = self.run(
            "install aider-chat with an implicit default index (unknown witness)",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python, "aider-chat",
            ],
            self.uv_env(unknown_layout),
            INSTALL_TIMEOUT,
            scenario=scenario,
        )
        self.require(
            scenario, "unknown-provenance seed install exits zero", unknown["exit"] == 0,
            unknown["stderr"][-800:],
        )
        unknown_env = Path(unknown_layout["tools"]) / "aider-chat"
        unknown_receipt = self.parse_receipt(unknown_env)
        unknown_facts = self.receipt_facts(unknown_receipt["parsed"])
        self.require(
            scenario,
            "unknown-provenance seed records no index",
            not unknown_facts["options_keys"],
            unknown_facts["options_keys"],
        )
        self.capture_receipt(unknown_env, "seed-unknown")
        seeds["unknown"] = {
            "environment": str(unknown_env),
            "bin": unknown_layout["bin"],
            "version": "0.85.0",
            "receipt": unknown_receipt["parsed"],
        }

        # Custom: a sole non-public index.
        custom_layout = self.make_layout("custom")
        custom = self.run(
            "install aider-chat from a custom fixture index",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python,
                "--default-index", CUSTOM_INDEX, "aider-chat",
            ],
            self.uv_env(custom_layout),
            INSTALL_TIMEOUT,
            scenario=scenario,
        )
        self.require(
            scenario, "custom-provenance seed install exits zero", custom["exit"] == 0,
            custom["stderr"][-800:],
        )
        custom_env = Path(custom_layout["tools"]) / "aider-chat"
        custom_receipt = self.parse_receipt(custom_env)
        custom_facts = self.receipt_facts(custom_receipt["parsed"])
        custom_index_rows = custom_facts["index"] or [{}]
        self.require(
            scenario,
            "custom-provenance seed records exactly the custom index, never the public one",
            len(custom_index_rows) == 1
            and custom_index_rows[0].get("url") == CUSTOM_INDEX,
            custom_index_rows,
        )
        self.capture_receipt(custom_env, "seed-custom")
        seeds["custom"] = {
            "environment": str(custom_env),
            "bin": custom_layout["bin"],
            "version": "0.85.0",
            "receipt": custom_receipt["parsed"],
        }

        # Direct: a local wheel path and a file:// direct_url.json, no index.
        direct_layout = self.make_layout("direct")
        wheel = next(
            item for item in self.wheels
            if item["filename"] == "aider_chat-0.85.0-py3-none-any.whl"
        )
        direct = self.run(
            "install aider-chat from a direct wheel path",
            [
                self.uv_path, "tool", "install", "--no-config", "--no-progress",
                "--no-python-downloads", "--python", self.base_python, wheel["path"],
            ],
            self.uv_env(direct_layout, network=False),
            INSTALL_TIMEOUT,
            profile_key="offline",
            scenario=scenario,
        )
        self.require(
            scenario, "direct-source seed install exits zero", direct["exit"] == 0,
            direct["stderr"][-800:],
        )
        direct_env = Path(direct_layout["tools"]) / "aider-chat"
        direct_receipt = self.parse_receipt(direct_env)
        direct_facts = self.receipt_facts(direct_receipt["parsed"])
        direct_description = describe_environment(
            direct_env, "aider-chat", ["aider"], Path(direct_layout["bin"])
        )
        direct_url = (direct_description.get("direct_url") or {}).get("payload") or {}
        self.require(
            scenario,
            "direct-source seed is backed by a file:// direct_url.json",
            str(direct_url.get("url", "")).startswith("file://"),
            direct_url,
        )
        self.capture_receipt(direct_env, "seed-direct")
        seeds["direct"] = {
            "environment": str(direct_env),
            "bin": direct_layout["bin"],
            "version": "0.85.0",
            "receipt": direct_receipt["parsed"],
            "direct_url": direct_url,
        }
        return seeds


    def write_interface(self) -> dict:
        document = self.build_interface()
        validate_interface(document)
        write_json(self.log.evidence / "interface.json", document)
        self.interface = document
        return document

    def apply_control(self, session_dir: Path, path: Path) -> dict:
        """Apply one integrated-G host control document and write its acknowledgement.

        Controls are host-authored, inside the owned root, and limited to publication and
        availability of the fixture index. They never touch a receipt, a product file or a
        personal path. A close_index control is terminal and is only issued for the offline proof.
        """
        document = read_json(path)
        if document.get("kind") != "agent-lens-m14-host-control":
            raise FixtureError("host control kind is wrong: %s" % path)
        seq = document.get("seq")
        if not isinstance(seq, int) or seq < 1:
            raise FixtureError("host control seq is invalid: %s" % path)
        applied = {"publish": {}, "unavailable": {}, "close_index": False}
        publish = document.get("publish") or {}
        for host, projects in publish.items():
            for package, versions in projects.items():
                self.index.publish(host, package, versions)
                applied["publish"].setdefault(host, {})[package] = list(versions)
        unavailable = document.get("unavailable") or {}
        for host, packages in unavailable.items():
            self.index.set_unavailable(host, packages)
            applied["unavailable"][host] = sorted(packages)
        if document.get("close_index") is True:
            self.index.stop()
            applied["close_index"] = True
        ack = {
            "kind": "agent-lens-m14-host-control-ack",
            "seq": seq,
            "applied": applied,
            "applied_at": utc_now(),
            "index_running": self.index.server is not None,
            "request_count": self.index.request_count(),
        }
        write_json(session_dir / ("control-%d.ack.json" % seq), ack)
        self.log.check(
            "host-session",
            "host control %d was applied to the fixture index only" % seq,
            True,
            ack,
        )
        return ack

    def serve_host_session(self) -> bool:
        """Publish the Swift-host contract and keep the loopback fixture transport alive.

        The host is expected to read ``session.json`` and finish before the operator creates the
        stop file. The fixture stops the index after the session ends and never rewrites the
        interface from host output.
        """
        scenario = "host-session"
        self.log.scenario_start(
            scenario, "publish the host contract and serve the loopback transport"
        )
        interface = self.write_interface()
        session_dir = self.root / HOST_SESSION_DIR
        session_dir.mkdir(parents=True, exist_ok=True)
        os.chmod(str(session_dir), 0o700)
        stop = session_dir / "stop"
        if stop.exists() or stop.is_symlink():
            self.log.check(scenario, "stop file is absent before the host runs", False, str(stop))
            self.log.scenario_end(scenario, False)
            return False
        session = {
            "schema_version": FIXTURE_SCHEMA,
            "kind": "agent-lens-m14-python-host-session",
            "mode": self.mode,
            "root": str(self.root),
            "interface": str(self.log.evidence / "interface.json"),
            "stop_file": str(stop),
            "session_id": secrets.token_hex(16),
            "proxy_port": self.port,
            "loopback_only": True,
            "upstream_connections": interface["endpoint"]["upstream_connections"],
            "started_at": utc_now(),
            "session_timeout_seconds": self.session_timeout,
        }
        path = session_dir / "session.json"
        write_json(path, session)
        validate_host_session(session)
        print("HOST_SESSION_READY %s" % path, flush=True)
        deadline = time.time() + self.session_timeout
        stopped = False
        while time.time() < deadline:
            if stop.is_file() and not stop.is_symlink():
                stopped = True
                break
            controls = sorted(session_dir.glob("control-*.json"))
            for control in controls:
                seq_text = control.stem[len("control-"):]
                if not seq_text.isdigit():
                    continue
                ack = session_dir / ("control-%s.ack.json" % seq_text)
                if ack.exists():
                    continue
                self.apply_control(session_dir, control)
            time.sleep(0.2)
        self.log.check(
            scenario,
            "host session was stopped by the operator",
            stopped,
            {"stop_file": str(stop), "timeout_seconds": self.session_timeout},
        )
        write_json(
            self.log.evidence / "host-session.json",
            dict(session, stopped=stopped, ended_at=utc_now(),
                 index_requests=self.index.snapshot()["request_count"]),
        )
        self.log.scenario_end(scenario, stopped)
        return stopped

    def build_interface(self) -> dict:
        layout = self.layouts["main"]
        tools = {}
        for spec in WHEEL_SPECS:
            tool_id = TOOL_IDS.get(spec["name"])
            if tool_id is None:
                continue
            versions = {
                row["role"]: {"version": row["version"], "requires_python": row["requires_python"]}
                for row in spec["versions"]
            }
            environment = Path(layout["tools"]) / spec["name"]
            tools[tool_id] = {
                "tool_id": tool_id,
                "package": spec["name"],
                "executable": spec["entry_points"][0],
                "entry_points": list(spec["entry_points"]),
                "versions": versions,
                "installation_root": str(environment),
                "installation_root_present_at_interface_write": environment.is_dir(),
                "launcher": launcher_facts(layout, spec["name"]),
                "managed_shim_root": layout["bin"],
                "managed_shims": [str(Path(layout["bin"]) / script) for script in spec["entry_points"]],
                "install_argv": [
                    self.uv_path, "tool", "install", "--no-config", "--no-progress",
                    "--no-python-downloads", "--python", self.base_python,
                    "--default-index", PUBLIC_INDEX, spec["name"],
                ],
                "upgrade_argv": [
                    self.uv_path, "tool", "upgrade", "--no-config", "--no-progress",
                    "--no-python-downloads", "--python", self.base_python, spec["name"],
                ],
                "uninstall_argv": [self.uv_path, "tool", "uninstall", "--no-progress", spec["name"]],
                "uninstall_environment": {
                    "UV_NO_CONFIG": "1",
                    "UV_OFFLINE": "1",
                    "UV_TOOL_DIR": layout["tools"],
                    "UV_TOOL_BIN_DIR": layout["bin"],
                },
                "expected_receipt": {
                    "index_count": 1,
                    "index_url": PUBLIC_INDEX,
                    "explicit": False,
                    "default": True,
                    "format": "simple",
                    "authenticate": "auto",
                    "direct_url": False,
                    "base_interpreter_realpath": self.base_python_facts["realpath"],
                },
            }
        sentinel = next(spec for spec in WHEEL_SPECS if spec["name"] == "m14-sentinel")
        return {
            "schema_version": FIXTURE_SCHEMA,
            "kind": "agent-lens-m14-python-acceptance-interface",
            "mode": self.mode,
            "launcher_limit": MAX_LAUNCHER_BYTES,
            "layout_component": LAYOUT_DIR,
            "status": "passed" if all(check["ok"] for check in self.log.checks) else "failed",
            "fixture": {
                "path": str(FIXTURE_PATH),
                "sha256": sha256_file(FIXTURE_PATH),
                "python": fixture_python(),
            },
            "uv": {
                "version": UV_PIN["version"],
                "version_line": UV_PIN["version_line"],
                "executable": self.uv_path,
                "sha256": self.uv_sha256,
                "archive_sha256": UV_PIN["archive_sha256"],
                "artifact_url": UV_PIN["artifact_url"],
                "personal_uv_used": False,
            },
            "root": str(self.root),
            "base_python": self.base_python_facts,
            "environment": layout,
            "endpoint": {
                "proxy_url": "http://127.0.0.1:%d" % self.port,
                "ca_certificate": self.certificates["ca_certificate"],
                "ca_sha256": self.certificates["ca_sha256"],
                "public_index": PUBLIC_INDEX,
                "custom_index": CUSTOM_INDEX,
                "hosts": list(FIXTURE_HOSTS),
                "loopback_only": True,
                "upstream_connections": self.index.upstream_connections,
            },
            "profiles": {
                name: {
                    "path": profile["path"],
                    "sha256": profile["sha256"],
                    "write_allow": profile["write_allow"],
                    "network_allow": profile["network_allow"],
                }
                for name, profile in self.profiles.items()
            },
            "tools": tools,
            "sibling": {
                "package": sentinel["name"],
                "version": sentinel["versions"][0]["version"],
                "installation_root": str(Path(layout["tools"]) / sentinel["name"]),
                "managed_shim": str(Path(layout["bin"]) / sentinel["entry_points"][0]),
            },
            "scenarios": list(self.log.scenarios),
            "receipts": dict(self.receipts),
            "cli": self.cli_facts,
            "integrated": self.integrated or None,
            "limits": list(LIMITATIONS),
            "host_binding": {
                "allowed": [
                    "uv.executable and uv.sha256 (verified pinned binary)",
                    "root, environment, base_python, endpoint, profiles",
                    "tools.*.package, executable, entry_points, versions, *_argv",
                    "expected_receipt assertions",
                ],
                "forbidden": [
                    "any personal uv binary or personal installation root",
                    "any receipt edit or fabricated public proof",
                    "a custom/direct/unknown receipt presented as affirmative public provenance",
                    "any endpoint other than the approved fixture loopback proxy",
                ],
            },
        }

    def record_scenario_snapshot(self, scenario_id: str) -> None:
        layout = self.layouts.get("main") or {}
        environments = {}
        shims = {}
        if layout:
            tools = Path(layout["tools"])
            for package, scripts in (
                ("aider-chat", ["aider"]),
                ("hermes-agent", ["hermes", "hermes-agent", "hermes-acp"]),
                ("m14-sentinel", ["m14-sentinel"]),
            ):
                root = tools / package
                entry = {"path": str(root), "exists": root.is_dir()}
                if root.is_dir():
                    try:
                        description = describe_environment(root, package, scripts, Path(layout["bin"]))
                        entry["version"] = description["metadata"]["fields"].get("version")
                        entry["installer"] = description["installer"]
                        entry["pyvenv_version_info"] = (
                            description["pyvenv"] or {}
                        ).get("fields", {}).get("version_info")
                        entry["receipt_sha256"] = sha256_file(root / "uv-receipt.toml")
                    except (FixtureError, OSError) as error:
                        entry["inspection_error"] = repr(error)
                environments[package] = entry
            for script in ("aider", "hermes", "hermes-agent", "hermes-acp", "m14-sentinel"):
                shim = Path(layout["bin"]) / script
                shims[script] = {
                    "path": str(shim),
                    "exists": shim.exists() or shim.is_symlink(),
                    "is_symlink": shim.is_symlink(),
                    "link_target": os.readlink(str(shim)) if shim.is_symlink() else None,
                }
        snapshot = {
            "scenario": scenario_id,
            "captured_at": utc_now(),
            "step_count": len(self.log.steps),
            "check_count": len(self.log.checks),
            "environments": environments,
            "shims": shims,
            "index_request_count": self.index.request_count() if self.index else 0,
            "index_requests_by_host": sorted(
                {entry["host"] for entry in (self.index.requests if self.index else [])}
            ),
            "seed_layouts": {
                name: (self.root / LAYOUT_DIR / SHORT_LAYOUTS[name]).is_dir()
                for name in ("unknown", "custom", "direct", "offline-negative")
            },
        }
        write_json(self.log.evidence / "snapshots" / (scenario_id + ".json"), snapshot)

    def finalize(self, all_ok: bool) -> int:
        scenario = "manifests"
        self.personal_after = snapshot_personal()
        expected_snapshot_keys = set(PERSONAL_ROOTS) | {"#personal-uv-binary"}
        for phase, snapshot in [("before", self.personal_before), ("after", self.personal_after)]:
            self.log.check(
                scenario,
                "personal snapshot covers every configured target " + phase + " the fixture run",
                snapshot.keys() == expected_snapshot_keys,
                {"missing": sorted(expected_snapshot_keys - snapshot.keys()),
                 "unexpected": sorted(snapshot.keys() - expected_snapshot_keys)},
            )
        comparison = compare_personal(self.personal_before, self.personal_after)
        fixture_differences = comparison["differences"]
        ambient = comparison["ambient_keychain_differences"]
        self.log.check(
            scenario,
            "personal uv/pip roots and the personal uv binary are unchanged",
            not fixture_differences,
            {
                "differences": fixture_differences[:30],
                "ambient_keychain_differences": ambient[:10],
                "truncated_roots": comparison["truncated_roots"],
                "notes": comparison["notes"][:10],
            },
        )
        if "before_upgrade" in self.unrelated:
            final = self.snapshot_unrelated()
            self.compare_unrelated(scenario, self.unrelated["before_upgrade"], final, "the full run")
        write_json(
            self.log.evidence / "manifests" / "personal-before.json",
            self.personal_before,
        )
        write_json(
            self.log.evidence / "manifests" / "personal-after.json",
            self.personal_after,
        )
        write_json(self.log.evidence / "index-final.json", self.index.snapshot())

        interface = self.write_interface()

        failed_before = self.log.counts()["failed"]
        if not all_ok or failed_before:
            all_ok = False
        status = "passed" if all_ok else "failed"
        counts = self.log.counts()
        summary = {
            "fixture_schema": FIXTURE_SCHEMA,
            "mode": self.mode,
            "bootstrap_only": self.mode == "bootstrap",
            "host_session": self.mode in ("host", "integrated"),
            "integrated": self.mode == "integrated",
            "launcher_limit": MAX_LAUNCHER_BYTES,
            "launcher_preflight": self.launcher_preflight,
            "status": status,
            "started_at": self.log.started_at,
            "finished_at": utc_now(),
            "checks": counts,
            "scenarios": self.log.scenarios,
            "commands": len(self.log.steps),
            "root": str(self.root),
            "retained_root": str(self.root),
            "cleanup": False,
            "uv": {
                "version": UV_PIN["version"],
                "version_line": self.artifact_facts.get("version_line"),
                "binary": self.uv_path,
                "binary_sha256": self.uv_sha256,
                "archive_sha256": self.artifact_facts.get("archive_sha256"),
                "archive_size": self.artifact_facts.get("archive_size"),
            },
            "base_python": self.base_python_facts,
            "endpoint": {
                "proxy_url": "http://127.0.0.1:%d" % self.port,
                "public_index": PUBLIC_INDEX,
                "custom_index": CUSTOM_INDEX,
                "hosts": list(FIXTURE_HOSTS),
                "loopback_only": True,
                "upstream_connections": 0,
                "request_count": self.index.snapshot()["request_count"],
            },
            "wheels": [
                {key: artifact[key] for key in ("package", "version", "role", "requires_python", "filename", "sha256", "size", "deterministic")}
                for artifact in self.wheels
            ],
            "unrelated_targets": {
                "personal": {
                    "roots": list(PERSONAL_ROOTS),
                    "truncated_roots": comparison["truncated_roots"],
                    "differences": fixture_differences[:30],
                    "ambient_keychain_differences": ambient[:10],
                },
                "scratch": {
                    "targets": ["sentinel_env", "sentinel_shim", "pip_venv"],
                    "compared": "before_upgrade" in self.unrelated,
                    "comparison_stage": (
                        "before sibling install vs after final uninstalls"
                        if "before_upgrade" in self.unrelated
                        else "not applicable to bootstrap mode"
                    ),
                },
            },
            "receipts": {label: {key: value for key, value in record.items() if key != "bytes"} for label, record in self.receipts.items()},
            "limitations": list(LIMITATIONS),
            "evidence": str(self.log.evidence),
        }
        write_json(self.log.evidence / "summary.json", summary)
        write_json(
            self.log.evidence / "report.json",
            {
                "checks": self.log.checks,
                "scenarios": self.log.scenarios,
                "failed_checks": [check for check in self.log.checks if not check["ok"]],
                "steps": len(self.log.steps),
                "status": status,
            },
        )
        print(json.dumps(summary, indent=2)[:20000])
        return EXIT_OK if all_ok else EXIT_BLOCKED

    # -- driver -----------------------------------------------------------------------------

    def execute(self) -> int:
        try:
            self.prepare()
        except Exception:
            if self.index is not None:
                self.index.stop()
            raise
        scenarios = [("environment", "owned root, profiles, containment and loopback proof", self.scenario_environment)]
        if self.mode == "host":
            scenarios.append(
                ("host-install", "both fixture packages installed for the pre-F Swift host", self.scenario_host_install)
            )
        elif self.mode == "integrated":
            scenarios.append(
                ("integrated-setup", "integrated G setup: uv tools, pip/pipx, shadow and seed receipts", self.scenario_integrated_setup)
            )
        else:
            scenarios.append(("public-positive", "pinned uv records an unmodified affirmative public receipt", self.scenario_public_positive))
        if self.mode == "full":
            scenarios.extend(
                [
                    ("siblings-upgrade", "sibling isolation and compatible-only upgrade", self.scenario_siblings_upgrade),
                    ("multi-shim", "single-distribution multi-shim lifecycle", self.scenario_multi_shim),
                    ("provenance-witnesses", "genuine custom/direct/unknown receipts", self.scenario_provenance_witnesses),
                    ("offline-local", "zero-network local ownership and inventory proof", self.scenario_offline_local),
                    ("uninstall", "exact uninstall vector and post-state reconciliation", self.scenario_uninstall),
                ]
            )
        all_ok = True
        try:
            for scenario_id, title, function in scenarios:
                self.log.scenario_start(scenario_id, title)
                try:
                    function()
                    ok = not any(
                        check["scenario"] == scenario_id and not check["ok"]
                        for check in self.log.checks
                    )
                except CheckFailure as error:
                    self.log.check(scenario_id, "scenario-completed", False, str(error))
                    ok = False
                except FixtureError as error:
                    self.log.check(scenario_id, "scenario-completed", False, repr(error))
                    ok = False
                self.log.scenario_end(scenario_id, ok)
                self.record_scenario_snapshot(scenario_id)
                if not ok:
                    all_ok = False
                    break
            if self.mode in ("host", "integrated") and all_ok:
                all_ok = self.serve_host_session()
        finally:
            if self.index is not None:
                self.index.stop()
        return self.finalize(all_ok)


# --------------------------------------------------------------------------- containment probe

PROBE_SOURCE = r'''
import json
import os
import socket
import sys

inside, outside_file, outside_dir, proxy_port, other_port = sys.argv[1:6]
results = {}


def attempt(name, function):
    try:
        function()
        results[name] = {"ok": True}
    except OSError as error:
        results[name] = {"ok": False, "errno": error.errno, "error": type(error).__name__}
    except Exception as error:  # pragma: no cover - defensive
        results[name] = {"ok": False, "error": repr(error)}


def write_inside():
    with open(os.path.join(inside, "probe-inside.txt"), "w", encoding="utf-8") as handle:
        handle.write("inside\n")


# Negative writes target only the owned external canary.  No personal file is opened for writing,
# renamed or unlinked here; personal trees are covered exclusively by read-only manifest
# comparison in the fixture process.
attempt("write_inside", write_inside)
attempt("write_devnull", lambda: open("/dev/null", "w").write("x"))
attempt("write_outside_file", lambda: os.open(outside_file, os.O_WRONLY))
attempt("create_outside_dir", lambda: os.mkdir(outside_dir))
attempt("connect_proxy", lambda: socket.create_connection(("127.0.0.1", int(proxy_port)), timeout=3).close())
attempt("connect_other", lambda: socket.create_connection(("127.0.0.1", int(other_port)), timeout=3).close())
print(json.dumps(results, sort_keys=True))
'''


# --------------------------------------------------------------------------- interface schema


def validate_host_session(document: dict) -> None:
    if document.get("schema_version") != FIXTURE_SCHEMA:
        raise FixtureError("host session schema_version is not %d" % FIXTURE_SCHEMA)
    if document.get("kind") != "agent-lens-m14-python-host-session":
        raise FixtureError("host session kind is wrong")
    for key in ("root", "interface", "stop_file", "session_id", "proxy_port"):
        if key not in document:
            raise FixtureError("host session is missing %s" % key)
    root = Path(document["root"])
    if not root.is_absolute() or not document["interface"].startswith(str(root) + "/"):
        raise FixtureError("host session interface is not inside the owned root")
    if document["stop_file"] != str(root / HOST_SESSION_DIR / "stop"):
        raise FixtureError("host session stop file is not the owned session stop file")
    if len(str(document["session_id"])) < 16:
        raise FixtureError("host session id is too short")
    if not isinstance(document["proxy_port"], int) or not 0 < document["proxy_port"] < 65536:
        raise FixtureError("host session proxy port is invalid")
    if document.get("loopback_only") is not True:
        raise FixtureError("host session endpoint is not loopback-only")
    if document.get("mode") not in ("host", "integrated"):
        raise FixtureError("host session mode is not a supported fixture session")


def validate_interface(document: dict) -> None:
    if document.get("schema_version") != FIXTURE_SCHEMA:
        raise FixtureError("interface schema_version is not %d" % FIXTURE_SCHEMA)
    if document.get("kind") != "agent-lens-m14-python-acceptance-interface":
        raise FixtureError("interface kind is wrong")
    for key in ("fixture", "uv", "root", "base_python", "environment", "endpoint", "profiles", "tools", "sibling", "host_binding"):
        if key not in document:
            raise FixtureError("interface is missing %s" % key)
    if not isinstance(document["tools"], dict) or not document["tools"]:
        raise FixtureError("interface tools must be a non-empty object")
    for tool_id in ("aider", "hermes"):
        tool = document["tools"].get(tool_id)
        if not isinstance(tool, dict):
            raise FixtureError("interface is missing tool %s" % tool_id)
        for key in ("package", "executable", "entry_points", "versions", "upgrade_argv", "uninstall_argv", "expected_receipt", "launcher"):
            if key not in tool:
                raise FixtureError("interface tool %s is missing %s" % (tool_id, key))
        launcher = tool["launcher"]
        if launcher.get("limit") != MAX_LAUNCHER_BYTES:
            raise FixtureError("interface tool %s launcher limit is wrong" % tool_id)
        if not isinstance(launcher.get("bytes"), int) or launcher["bytes"] <= 0:
            raise FixtureError("interface tool %s launcher length is invalid" % tool_id)
        if launcher["interpreter"] != launcher["environment"] + "/bin/python":
            raise FixtureError("interface tool %s launcher path is not the environment interpreter" % tool_id)
        if tool["expected_receipt"].get("index_url") != PUBLIC_INDEX:
            raise FixtureError("interface tool %s does not bind the public index" % tool_id)
    if document["uv"].get("sha256") != UV_PIN["binary_sha256"] and document["mode"] != "self-test":
        raise FixtureError("interface uv digest is not the pinned digest")
    if document["endpoint"].get("loopback_only") is not True:
        raise FixtureError("interface endpoint is not loopback-only")
    if document.get("mode") == "integrated":
        integrated = document.get("integrated")
        cli = document.get("cli")
        if not isinstance(integrated, dict) or not isinstance(cli, dict):
            raise FixtureError("integrated interface is missing its setup or CLI facts")
        if not cli.get("sha256") or cli.get("outside_root") is not True:
            raise FixtureError("integrated interface CLI facts are incomplete")
        for key in ("pip", "pipx", "shadow", "seeds", "sentinel"):
            if key not in integrated:
                raise FixtureError("integrated interface is missing %s" % key)


def sample_interface() -> dict:
    tools = {}
    for spec in WHEEL_SPECS:
        tool_id = TOOL_IDS.get(spec["name"])
        if tool_id is None:
            continue
        tools[tool_id] = {
            "package": spec["name"],
            "executable": spec["entry_points"][0],
            "entry_points": list(spec["entry_points"]),
            "versions": {
                row["role"]: {"version": row["version"], "requires_python": row["requires_python"]}
                for row in spec["versions"]
            },
            "upgrade_argv": ["/verified/uv", "tool", "upgrade", "--no-config", "--no-progress",
                             "--no-python-downloads", "--python", DEFAULT_BASE_PYTHON, spec["name"]],
            "uninstall_argv": ["/verified/uv", "tool", "uninstall", "--no-progress", spec["name"]],
            "expected_receipt": {"index_url": PUBLIC_INDEX, "index_count": 1, "direct_url": False},
            "launcher": {
                "environment": "/scratch/%s/tools/%s" % (LAYOUT_DIR, spec["name"]),
                "interpreter": "/scratch/%s/tools/%s/bin/python" % (LAYOUT_DIR, spec["name"]),
                "bytes": 40,
                "limit": MAX_LAUNCHER_BYTES,
            },
        }
    return {
        "schema_version": FIXTURE_SCHEMA,
        "kind": "agent-lens-m14-python-acceptance-interface",
        "mode": "self-test",
        "fixture": {},
        "uv": {"sha256": UV_PIN["binary_sha256"]},
        "root": "/scratch",
        "base_python": {},
        "environment": {},
        "endpoint": {"loopback_only": True},
        "profiles": {},
        "tools": tools,
        "sibling": {},
        "host_binding": {"allowed": [], "forbidden": []},
    }


# --------------------------------------------------------------------------- self-test

RECEIPT_SAMPLE = '''[tool]
requirements = [{ name = "aider-chat" }]
python = "/opt/homebrew/bin/python3.15"
entrypoints = [
    { name = "aider", install-path = "/private/tmp/x/bin/aider", from = "aider-chat" },
]

[tool.options]
index = [{ url = "https://pypi.org/simple", explicit = false, default = true, format = "simple", authenticate = "auto" }]
'''


def self_test() -> int:
    checks = []

    def check(name, function):
        try:
            function()
            checks.append({"name": name, "ok": True})
            return True
        except Exception as error:  # noqa: BLE001 - self-test reports any failure
            checks.append({"name": name, "ok": False, "detail": repr(error)})
            print("FAIL %s: %r" % (name, error))
            return False

    temp = Path(os.path.realpath(tempfile.mkdtemp(prefix="agent-lens-m14-selftest.")))
    try:
        def root_refuses_shared_temp():
            try:
                validate_destination(Path("/tmp/agent-lens-m14-refused-root"))
            except RootRefused:
                return
            raise AssertionError("accepted a root under /tmp")

        def root_refuses_case_alias_of_home():
            home = str(system_account_home())
            alias_text = home.upper()
            if alias_text == home:
                alias_text = home.lower()
            alias = Path(alias_text)
            if alias_text == home or not os.path.isdir(str(alias)):
                raise AssertionError("this volume exposes no case alias of the account home")
            try:
                validate_destination(alias / "agent-lens-m14-alias-root")
            except RootRefused as error:
                if "protected" not in str(error):
                    raise AssertionError(
                        "alias refusal was not an identity refusal: %s" % error
                    )
                return
            raise AssertionError("accepted a case alias of the account home")

        def root_refuses_existing():
            try:
                validate_destination(temp)
            except RootRefused:
                return
            raise AssertionError("accepted an existing root")

        def root_refuses_broken_symlink_destination():
            link = temp / "broken-link-root"
            link.symlink_to(temp / "never-created-target")
            try:
                validate_destination(link)
            except RootRefused:
                return
            raise AssertionError("accepted a broken symlink destination")

        def root_refuses_symlinked_parent():
            real = temp / "real-parent"
            real.mkdir()
            link = temp / "linked-parent"
            link.symlink_to(real)
            try:
                validate_destination(link / "fresh-root")
            except RootRefused:
                return
            raise AssertionError("accepted a symlinked destination parent")

        def root_accepts_private_child():
            validate_destination(temp / "fresh-root")

        def profile_swap_is_refused_before_launch():
            path = temp / "swapped-profile.sb"
            path.write_text("(version 1)\n", encoding="utf-8")
            os.chmod(str(path), 0o400)
            record = {"path": str(path), "sha256": sha256_file(path)}
            verify_profile_live(record)
            path.chmod(0o600)
            path.write_text("(version 1)\n(allow default)\n", encoding="utf-8")
            try:
                verify_profile_live(record)
            except FixtureError:
                pass
            else:
                raise AssertionError("a swapped profile was accepted")
            side = temp / "side-profile.sb"
            side.write_text("(version 1)\n", encoding="utf-8")
            path.unlink()
            path.symlink_to(side)
            try:
                verify_profile_live(record)
            except FixtureError:
                pass
            else:
                raise AssertionError("a symlinked profile was accepted")
            path.unlink()

        def staged_binary_swap_is_refused_before_launch():
            staged = temp / "staged-uv"
            staged.write_bytes(b"verified bytes")
            os.chmod(str(staged), 0o700)
            digest = sha256_file(staged)
            verify_staged_binary(staged, digest)
            with open(str(staged), "ab") as handle:
                handle.write(b"tampered")
            try:
                verify_staged_binary(staged, digest)
            except FixtureError:
                return
            raise AssertionError("a tampered staged uv binary was accepted")

        def provision_refuses_download_into_existing_directory():
            target = temp / "provision-existing"
            target.mkdir()
            listing = sorted(os.listdir(str(target)))
            result = run_plain(
                [sys.executable, str(FIXTURE_PATH), "--provision", str(target), "--download"],
                temp,
                minimal_env(),
                120,
            )
            if result["exit"] != EXIT_USAGE:
                raise AssertionError(
                    "provision --download into an existing directory exited %s: %s"
                    % (result["exit"], result["stderr"][-400:])
                )
            if sorted(os.listdir(str(target))) != listing:
                raise AssertionError("provision wrote into an existing directory before refusing")

        def provision_refuses_symlinked_destination():
            target = temp / "provision-link-target"
            target.mkdir()
            link = temp / "provision-link"
            link.symlink_to(target)
            result = run_plain(
                [sys.executable, str(FIXTURE_PATH), "--provision", str(link)],
                temp,
                minimal_env(),
                120,
            )
            if result["exit"] != EXIT_USAGE:
                raise AssertionError("provision accepted a symlinked directory: %s" % result["stderr"][-400:])

        def provision_refuses_symlinked_member_without_writing():
            target = temp / "provision-symlink-member"
            target.mkdir()
            payload = temp / "not-the-artifact.bin"
            payload.write_bytes(b"not the pinned artifact")
            (target / UV_PIN["artifact"]).symlink_to(payload)
            result = run_plain(
                [sys.executable, str(FIXTURE_PATH), "--provision", str(target)],
                temp,
                minimal_env(),
                120,
            )
            if result["exit"] != EXIT_USAGE:
                raise AssertionError("provision accepted a symlinked artifact member: %s" % result["stderr"][-400:])
            if (target / "provenance.json").exists():
                raise AssertionError("verify-only wrote provenance evidence")
            if os.path.lexists(str(target / UV_PIN["release_dir"])):
                raise AssertionError("verify-only extracted the archive")

        def toml_parses_receipt():
            document = parse_toml(RECEIPT_SAMPLE)
            tool = document["tool"]
            assert tool["requirements"] == [{"name": "aider-chat"}]
            assert tool["python"] == "/opt/homebrew/bin/python3.15"
            assert tool["entrypoints"] == [
                {
                    "name": "aider",
                    "install-path": "/private/tmp/x/bin/aider",
                    "from": "aider-chat",
                }
            ]
            assert tool["options"]["index"][0]["url"] == PUBLIC_INDEX
            assert tool["options"]["index"][0]["explicit"] is False

        def toml_rejects_duplicate():
            try:
                parse_toml("[tool]\nname = \"a\"\nname = \"b\"\n")
            except TomlError:
                return
            raise AssertionError("accepted a duplicate key")

        def toml_rejects_trailing():
            try:
                parse_toml("[tool]\nname = \"a\" trailing\n")
            except TomlError:
                return
            raise AssertionError("accepted trailing data")

        def toml_rejects_array_of_tables():
            try:
                parse_toml("[[tool]]\n")
            except TomlError:
                return
            raise AssertionError("accepted an array of tables")

        check("root refuses the shared temp tree", root_refuses_shared_temp)
        check("root refuses a case alias of the account home", root_refuses_case_alias_of_home)
        check("root refuses an existing destination", root_refuses_existing)
        check("root refuses a broken symlink destination", root_refuses_broken_symlink_destination)
        check("root refuses a symlinked destination parent", root_refuses_symlinked_parent)
        check("root accepts an exclusive private child", root_accepts_private_child)
        check("swapped profile is refused before any launch", profile_swap_is_refused_before_launch)
        check("tampered staged uv binary is refused before any launch", staged_binary_swap_is_refused_before_launch)
        check("provision --download refuses an existing destination before writing", provision_refuses_download_into_existing_directory)
        check("provision refuses a symlinked destination", provision_refuses_symlinked_destination)
        check("provision refuses a symlinked artifact member without writing", provision_refuses_symlinked_member_without_writing)
        check("TOML subset parses the observed receipt", toml_parses_receipt)
        check("TOML subset rejects duplicate keys", toml_rejects_duplicate)
        check("TOML subset rejects trailing data", toml_rejects_trailing)
        check("TOML subset rejects arrays of tables", toml_rejects_array_of_tables)

        artifacts = []

        def wheels_are_deterministic():
            wheel_dir = temp / "wheels"
            wheel_dir.mkdir(parents=True, exist_ok=True)
            for spec in WHEEL_SPECS:
                for row in spec["versions"]:
                    first = build_wheel_bytes(spec, row)
                    second = build_wheel_bytes(spec, row)
                    if first != second:
                        raise AssertionError("wheel %s %s is not deterministic" % (spec["name"], row["version"]))
                    path = wheel_dir / wheel_filename(spec, row)
                    path.write_bytes(first)
                    verify_wheel(path, spec, row)
                    artifacts.append(
                        {
                            "package": spec["name"],
                            "import_name": spec["import_name"],
                            "version": row["version"],
                            "role": row["role"],
                            "requires_python": row["requires_python"],
                            "entry_points": list(spec["entry_points"]),
                            "filename": path.name,
                            "path": str(path),
                            "sha256": sha256_bytes(first),
                            "size": len(first),
                            "deterministic": True,
                        }
                    )
            if len(artifacts) != sum(len(spec["versions"]) for spec in WHEEL_SPECS):
                raise AssertionError("unexpected artifact count")

        check("deterministic wheels with verified RECORD rows", wheels_are_deterministic)
        check("interface schema validates", lambda: validate_interface(sample_interface()))

        def launcher_facts_track_the_layout():
            layout = {"name": "m", "tools": "/scratch/%s/m/tools" % LAYOUT_DIR}
            facts = launcher_facts(layout, "hermes-agent")
            if facts["interpreter"] != "/scratch/L/m/tools/hermes-agent/bin/python":
                raise AssertionError(facts["interpreter"])
            if facts["bytes"] != len(facts["interpreter"]):
                raise AssertionError(facts["bytes"])
            if facts["limit"] != MAX_LAUNCHER_BYTES:
                raise AssertionError(facts["limit"])

        def launcher_short_layout_fits():
            short_root = "/private/var/folders/aa/bbbbbbbbbbbbbbbbbbbbbbbbbb/T/al-m14g.123456"
            layout = {"name": "m", "tools": short_root + "/" + LAYOUT_DIR + "/m/tools"}
            for package in ("aider-chat", "hermes-agent"):
                facts = launcher_facts(layout, package)
                if facts["bytes"] > MAX_LAUNCHER_BYTES:
                    raise AssertionError("%s is %d bytes" % (facts["interpreter"], facts["bytes"]))

        def long_layout_is_refused_without_action():
            layout = {
                "name": "m",
                "tools": "/scratch/" + "x" * 120 + "/m/tools",
            }
            try:
                supported_launcher_or_refuse(layout, ["aider-chat"])
            except LayoutRefused:
                return
            raise AssertionError("a long interpreter launcher layout was accepted")

        def short_layouts_are_unique():
            if len(set(SHORT_LAYOUTS.values())) != len(SHORT_LAYOUTS):
                raise AssertionError(SHORT_LAYOUTS)
            if "layouts" in SHORT_LAYOUTS.values() or len(LAYOUT_DIR) > 2:
                raise AssertionError("layout component is not short")

        def host_session_schema_is_strict():
            root = "/scratch/host-root"
            document = {
                "schema_version": FIXTURE_SCHEMA,
                "kind": "agent-lens-m14-python-host-session",
                "root": root,
                "interface": root + "/evidence/interface.json",
                "stop_file": root + "/" + HOST_SESSION_DIR + "/stop",
                "session_id": "a" * 32,
                "proxy_port": 50000,
                "mode": "integrated",
                "loopback_only": True,
            }
            validate_host_session(document)
            for mutate in (
                lambda d: d.update(stop_file="/tmp/stop"),
                lambda d: d.update(loopback_only=False),
                lambda d: d.update(interface="/elsewhere/interface.json"),
                lambda d: d.update(session_id="short"),
                lambda d: d.update(proxy_port=0),
                lambda d: d.update(mode="full"),
            ):
                broken = dict(document)
                mutate(broken)
                try:
                    validate_host_session(broken)
                except FixtureError:
                    continue
                raise AssertionError("invalid host session was accepted: %r" % broken)

        check("launcher facts track the owned layout", launcher_facts_track_the_layout)
        check("the short layout keeps both launchers within the byte bound", launcher_short_layout_fits)
        check("a long layout is measured before any action", long_layout_is_refused_without_action)
        check("short layout components are unique", short_layouts_are_unique)
        check("host session schema is strict", host_session_schema_is_strict)

        def keychain_differences_stay_tied_to_the_configured_root():
            keychains = temp / "Library/Keychains"
            uv_cache = temp / "uv-cache"
            cache_file = uv_cache / "Library/Keychains/cached-file"
            keychains.mkdir(parents=True, mode=0o700)
            cache_file.parent.mkdir(parents=True)
            login_keychain = keychains / "login.keychain-db"
            login_keychain.write_bytes(b"keychain before")
            cache_file.write_bytes(b"cache before")
            before = {AMBIENT_KEYCHAIN_ROOT: snapshot_tree(keychains), "~/.cache/uv": snapshot_tree(uv_cache)}

            keychains.chmod(0o750)
            login_keychain.write_bytes(b"keychain after")
            cache_file.write_bytes(b"cache after")
            after = {AMBIENT_KEYCHAIN_ROOT: snapshot_tree(keychains), "~/.cache/uv": snapshot_tree(uv_cache)}
            result = compare_personal(before, after)

            assert any(item.startswith(str(keychains) + " root ") for item in result["ambient_keychain_differences"])
            assert any(item.startswith(str(login_keychain) + " ") for item in result["ambient_keychain_differences"])
            assert any(item.startswith(str(cache_file) + " ") for item in result["differences"])

        check("keychain changes are recorded by root without masking uv cache changes",
              keychain_differences_stay_tied_to_the_configured_root)

        def proxy_round_trip():
            def runner(purpose, argv, env, timeout):
                return run_plain(argv, temp, env, timeout)

            certificates = generate_certificates(temp / "certs", runner)
            index = FixtureIndex(artifacts)
            index.configure([PUBLIC_HOST], certificates)
            index.publish(PUBLIC_HOST, "aider-chat", ["0.85.0"])
            index.start()
            try:
                ca = Path(certificates["ca_certificate"])
                simple = index.fetch(ca, PUBLIC_HOST, "/simple/aider-chat/")
                if simple["status"] != 200:
                    raise AssertionError("state %s" % simple["status"])
                payload = json.loads(simple["body"].decode("utf-8"))
                if payload["files"][0]["filename"] != "aider_chat-0.85.0-py3-none-any.whl":
                    raise AssertionError("wrong simple payload")
                wheel = index.fetch(ca, PUBLIC_HOST, "/packages/aider_chat-0.85.0-py3-none-any.whl")
                expected = next(item for item in artifacts if item["filename"] == "aider_chat-0.85.0-py3-none-any.whl")
                if wheel["status"] != 200 or sha256_bytes(wheel["body"]) != expected["sha256"]:
                    raise AssertionError("wheel bytes differ")
                denied = index.fetch(ca, "upstream.example", "/simple/aider-chat/")
                if denied["connect_status"] != 403:
                    raise AssertionError("non-fixture host was not denied")
                missing = index.fetch(ca, PUBLIC_HOST, "/simple/unknown-package/")
                if missing["status"] != 404:
                    raise AssertionError("unknown project was not a 404")
                index.set_unavailable(PUBLIC_HOST, ["aider-chat"])
                unavailable = index.fetch(ca, PUBLIC_HOST, "/simple/aider-chat/")
                if unavailable["status"] != 503:
                    raise AssertionError("unavailable project was not a typed 503")
                index.set_unavailable(PUBLIC_HOST, [])
                if index.upstream_connections != 0:
                    raise AssertionError("proxy opened an upstream connection")
            finally:
                index.stop()

        check("scratch-CA loopback TLS proxy round trip and host denial", proxy_round_trip)
    finally:
        shutil.rmtree(str(temp), ignore_errors=True)

    passed = sum(1 for entry in checks if entry["ok"])
    failed = len(checks) - passed
    summary = {
        "mode": "self-test",
        "status": "passed" if failed == 0 else "failed",
        "checks": checks,
        "passed": passed,
        "failed": failed,
        "temp_removed": not temp.exists(),
    }
    print(json.dumps(summary, indent=2))
    return EXIT_OK if failed == 0 else EXIT_BLOCKED


# --------------------------------------------------------------------------- provisioning


def provision(directory: Path, download: bool) -> int:
    """Verify an already-staged artifact, or provision a fresh exclusive directory.

    ``--download`` requires a destination that does not exist. The directory is created
    exclusively with mode 0700 only after the same identity guard used for a fixture root has
    refused protected, foreign or alias-spelled locations; nothing is fetched, extracted or
    written before that guard and the exclusive creation succeed.  Without ``--download`` the
    harness is read-only: it verifies the staged archive, checksum and binary and writes nothing.
    """
    directory = Path(directory)
    if not directory.is_absolute():
        print("provision directory must be an absolute path", file=sys.stderr)
        return EXIT_USAGE
    env = minimal_env()
    steps = []
    owned = None
    if download:
        try:
            owned = create_owned_root(directory)
        except RootRefused as error:
            print("REFUSED: %s" % error, file=sys.stderr)
            return EXIT_USAGE
        except Blocked as error:
            print("BLOCKED: %s" % error, file=sys.stderr)
            return EXIT_BLOCKED
        directory = Path(owned["physical"])
        archive = directory / UV_PIN["artifact"]
        checksum = directory / (UV_PIN["artifact"] + ".sha256")
        for url, destination in (
            (UV_PIN["artifact_url"], archive),
            (UV_PIN["checksum_url"], checksum),
        ):
            receipt = run_plain(
                [CURL, "-q", "-fsSL", "--max-time", "600", "-o", str(destination), url],
                directory,
                env,
                660,
            )
            steps.append(receipt)
            if receipt["exit"] != 0:
                print(
                    "download failed (%s): %s"
                    % (receipt["exit"], receipt["stderr"][-800:]),
                    file=sys.stderr,
                )
                return EXIT_BLOCKED
        try:
            for path, label in (
                (artifact_member(directory, UV_PIN["artifact"]), "downloaded archive"),
                (
                    artifact_member(directory, UV_PIN["artifact"] + ".sha256"),
                    "downloaded checksum",
                ),
            ):
                require_regular_file(path, label)
        except (FixtureError, RootRefused, Blocked) as error:
            print("REFUSED: %s" % error, file=sys.stderr)
            return EXIT_USAGE
    else:
        try:
            record = validate_private_directory(directory)
        except (RootRefused, Blocked) as error:
            print("REFUSED: %s" % error, file=sys.stderr)
            return EXIT_USAGE
        directory = Path(record["physical"])
        try:
            archive = artifact_member(directory, UV_PIN["artifact"])
            checksum = artifact_member(directory, UV_PIN["artifact"] + ".sha256")
            binary = artifact_member(directory, UV_PIN["release_dir"], "uv")
            for path, label in (
                (archive, "staged archive"),
                (checksum, "staged checksum"),
                (binary, "staged extracted binary"),
            ):
                require_regular_file(path, label)
        except Blocked as error:
            print(
                "%s; staged verification requires archive, checksum and extracted binary "
                "(use --download into a fresh directory)" % error,
                file=sys.stderr,
            )
            return EXIT_BLOCKED
        except (FixtureError, RootRefused) as error:
            print("REFUSED: %s" % error, file=sys.stderr)
            return EXIT_USAGE
        checksum_value = checksum.read_text(encoding="utf-8").strip().split()[0]
        if checksum_value != UV_PIN["archive_sha256"]:
            print("official checksum file does not match the M14-A pin", file=sys.stderr)
            return EXIT_BLOCKED
        archive_sha = sha256_file(archive)
        if archive_sha != UV_PIN["archive_sha256"] or archive.stat().st_size != UV_PIN["archive_size"]:
            print("archive digest or size does not match the M14-A pin", file=sys.stderr)
            return EXIT_BLOCKED
        binary_sha = sha256_file(binary)
        if binary_sha != UV_PIN["binary_sha256"]:
            print("extracted binary digest does not match the M14-A pin", file=sys.stderr)
            return EXIT_BLOCKED
        facts = {
            "mode": "verify-only",
            "pin": UV_PIN,
            "directory": str(directory),
            "directory_identity": {"dev": record["dev"], "ino": record["ino"],
                                   "mode": record["mode"], "uid": record["uid"]},
            "archive": str(archive),
            "archive_sha256": archive_sha,
            "archive_size": archive.stat().st_size,
            "checksum_file": str(checksum),
            "checksum_value": checksum_value,
            "binary": str(binary),
            "binary_sha256": binary_sha,
            "version_line": UV_PIN["version_line"],
            "version_line_verified": False,
            "download_used": False,
            "extracted": False,
            "executed": False,
            "writes": [],
            "verified_at": utc_now(),
            "steps": [],
        }
        print(json.dumps(facts, indent=2)[:12000])
        return EXIT_OK

    checksum_value = checksum.read_text(encoding="utf-8").strip().split()[0]
    if checksum_value != UV_PIN["archive_sha256"]:
        print("official checksum file does not match the M14-A pin", file=sys.stderr)
        return EXIT_BLOCKED
    archive_sha = sha256_file(archive)
    if archive_sha != UV_PIN["archive_sha256"] or archive.stat().st_size != UV_PIN["archive_size"]:
        print("archive digest or size does not match the M14-A pin", file=sys.stderr)
        return EXIT_BLOCKED
    receipt = run_plain(
        [TAR, "-xzf", str(archive), "-C", str(directory)],
        directory,
        env,
        120,
    )
    steps.append(receipt)
    if receipt["exit"] != 0:
        print("archive extraction failed: %s" % receipt["stderr"][-800:], file=sys.stderr)
        return EXIT_BLOCKED
    try:
        binary = artifact_member(directory, UV_PIN["release_dir"], "uv")
        require_regular_file(binary, "extracted uv binary")
    except (FixtureError, RootRefused, Blocked) as error:
        print("REFUSED: %s" % error, file=sys.stderr)
        return EXIT_USAGE
    if not os.lstat(str(binary)).st_mode & 0o111:
        print("extracted uv binary is not executable", file=sys.stderr)
        return EXIT_BLOCKED
    binary_sha = sha256_file(binary)
    if binary_sha != UV_PIN["binary_sha256"]:
        print("extracted binary digest does not match the M14-A pin", file=sys.stderr)
        return EXIT_BLOCKED
    # The binary now lives in the fresh, exclusively created, operator-owned directory, never in a
    # personal prefix: it is the only uv executable this mode runs.
    receipt = run_plain([str(binary), "--version"], directory, env, SHORT_TIMEOUT)
    steps.append(receipt)
    version_line = receipt["stdout"].strip()
    if receipt["exit"] != 0 or version_line != UV_PIN["version_line"]:
        print("pinned uv version line mismatch: %r" % version_line, file=sys.stderr)
        return EXIT_BLOCKED
    facts = {
        "mode": "download",
        "pin": UV_PIN,
        "directory": str(directory),
        "requested_directory": owned["requested"],
        "directory_identity": dict(owned["identity"]),
        "directory_protection": owned["protection"],
        "archive": str(archive),
        "archive_sha256": archive_sha,
        "archive_size": archive.stat().st_size,
        "checksum_file": str(checksum),
        "checksum_value": checksum_value,
        "binary": str(binary),
        "binary_sha256": binary_sha,
        "version_line": version_line,
        "version_line_verified": True,
        "download_used": True,
        "extracted": True,
        "executed": True,
        "writes": [str(directory / "ownership.json"), str(directory / "provenance.json")],
        "provisioned_at": utc_now(),
        "steps": [
            {
                "argv": step["argv"],
                "exit": step["exit"],
                "stdout": step["stdout"][:4000],
                "stderr": step["stderr"][:4000],
            }
            for step in steps
        ],
    }
    write_json(directory / "provenance.json", facts)
    print(json.dumps(facts, indent=2)[:12000])
    return EXIT_OK


# --------------------------------------------------------------------------- CLI


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="M14-G independent Python acceptance fixture preparation (test-only).",
        epilog=(
            "Fixture evidence only; this is not an acceptance verdict. See "
            "Tests/Fixtures/M14/README.md."
        ),
    )
    parser.add_argument("--self-test", action="store_true", help="run no-root fixture self-checks")
    parser.add_argument("--provision", metavar="DIR", help="verify or download the pinned uv artifact")
    parser.add_argument("--download", action="store_true", help="with --provision: fetch the official artifact")
    parser.add_argument("--check-root", metavar="DIR", help="validate a scratch root without creating it")
    parser.add_argument("--root", metavar="DIR", help="exclusive scratch root for a fixture run")
    parser.add_argument("--artifact-dir", metavar="DIR", help="provisioned pinned uv artifact directory")
    parser.add_argument("--uv", metavar="PATH", help="unsupported: refused before any launch")
    parser.add_argument("--base-python", metavar="PATH", default=None, help="scratch base interpreter")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--bootstrap", action="store_true", help="stop after the affirmative public receipt")
    mode.add_argument("--host", action="store_true", help="install both packages and serve the Swift-host session")
    mode.add_argument(
        "--integrated",
        action="store_true",
        help="integrated G: uv tools, pip/pipx/shadow/seed receipts, then serve the Swift-host session",
    )
    mode.add_argument("--full", action="store_true", help="run every fixture scenario (default)")
    parser.add_argument("--cli", metavar="PATH", default=None,
                        help="with --integrated: the shipping agent-lens CLI to bind read-only")
    parser.add_argument("--session-timeout", type=int, default=DEFAULT_SESSION_TIMEOUT,
                        help="with --host/--integrated: seconds to wait for the host stop file")
    parser.add_argument("--interface", action="store_true", help="with --root: print the Swift-host interface")
    return parser


def main(argv=None) -> int:
    parser = build_parser()
    arguments = parser.parse_args(argv)
    try:
        if arguments.self_test:
            return self_test()
        if arguments.uv:
            # Refused at argument time, before any filesystem, process or network access.
            parser.error(
                "--uv is not supported: the fixture executes only the pinned artifact copied "
                "into its own fresh root (use --artifact-dir)"
            )
        if arguments.provision:
            return provision(Path(arguments.provision), arguments.download)
        if arguments.check_root:
            extra = (
                [("artifact directory", Path(arguments.artifact_dir))]
                if arguments.artifact_dir
                else None
            )
            record = validate_destination(Path(arguments.check_root), extra_protected=extra)
            print(json.dumps({"mode": "check-root", "status": "acceptable", "destination": record}, indent=2)[:8000])
            return EXIT_OK
        if arguments.root:
            root = Path(arguments.root)
            if arguments.interface:
                interface_path = root / "evidence/interface.json"
                if not interface_path.is_file():
                    print("no interface evidence under %s" % root, file=sys.stderr)
                    return EXIT_BLOCKED
                document = read_json(interface_path)
                validate_interface(document)
                print(json.dumps(document, indent=2)[:60000])
                return EXIT_OK
            if not arguments.artifact_dir:
                parser.error("--root requires --artifact-dir")
            base_python = arguments.base_python
            if not base_python:
                base_python = DEFAULT_BASE_PYTHON if Path(DEFAULT_BASE_PYTHON).exists() else "/usr/bin/python3"
            if arguments.session_timeout < 30:
                parser.error("--session-timeout must be at least 30 seconds")
            if arguments.integrated and not arguments.cli:
                parser.error("--integrated requires --cli PATH (the shipping CLI to bind read-only)")
            mode = (
                "bootstrap" if arguments.bootstrap
                else "integrated" if arguments.integrated
                else "host" if arguments.host
                else "full"
            )
            acceptance = Acceptance(
                root,
                arguments.artifact_dir,
                arguments.uv,
                base_python,
                mode,
                arguments.session_timeout,
                arguments.cli,
            )
            return acceptance.execute()
        parser.print_help()
        return EXIT_USAGE
    except RootRefused as error:
        print("REFUSED: %s" % error, file=sys.stderr)
        return EXIT_USAGE
    except LayoutRefused as error:
        print("REFUSED: %s" % error, file=sys.stderr)
        return EXIT_USAGE
    except Blocked as error:
        print("BLOCKED: %s" % error, file=sys.stderr)
        return EXIT_BLOCKED
    except FixtureError as error:
        print("FAILED: %s" % error, file=sys.stderr)
        return EXIT_FAILURE
    except KeyboardInterrupt:
        print("interrupted", file=sys.stderr)
        return 130


if __name__ == "__main__":
    sys.exit(main())
