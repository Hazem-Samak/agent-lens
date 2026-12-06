#!/usr/bin/env python3
"""M15-A Cargo feasibility fixture.

This program is evidence-only. It creates a private scratch tree, builds a
local file-backed Cargo registry from two tiny dependency-free crates, and
runs a pinned existing Cargo toolchain inside a macOS seatbelt profile that
denies network and all writes outside the scratch tree.

It deliberately does not touch a personal Cargo home, does not install a
toolchain, does not use a third-party crate, and does not modify the Agent
Lens checkout.

Typical replay from a clean shell (the two host inputs are required and must
be direct paths to this host's pinned toolchain and checkout):

  python3 cargo-feasibility.py \
      --toolchain /path/to/pinned/toolchain \
      --checkout /path/to/the/checkout \
      --workdir /path/to/a/fresh/private-parent --label run-1

--workdir is optional. When omitted, the driver creates a fresh private temp
parent with tempfile.mkdtemp. When supplied it must be an absolute, non-existing
child of the physical system temp; the driver creates it once and never chmods
or removes a pre-existing path. The fixture sandbox is <workdir>/fixture and
the escape canary is a checked, non-existing sibling in <workdir>.

The scratch tree is retained for review. Use a fresh --workdir for each repeat;
the two repeats are fresh-root replays, not D-014 independent evidence. The
program prints keyed CHECK/RUN/SNAPSHOT lines and a final RESULT line; its exit
status is 0 only when every check passed.
"""

from __future__ import annotations

import argparse
import contextlib
import gzip
import hashlib
import http.server
import io
import json
import os
import pwd
import re
import shutil
import signal
import stat
import subprocess
import sys
import tarfile
import tempfile
import threading
import time
import tomllib
from pathlib import Path
from typing import Never
from urllib.parse import quote

# Host utilities. The Cargo/rustc and checkout paths are required arguments;
# no personal absolute path is embedded in this reusable driver.
SANDBOX_EXEC = Path("/usr/bin/sandbox-exec")
GIT = Path("/usr/bin/git")
CURL = Path("/usr/bin/curl")
SH = Path("/bin/sh")

EXPECTED_CARGO_VERSION = "cargo 1.99.1 (5f94df478 2026-08-27)"
EXPECTED_RUSTC_VERSION = "rustc 1.99.1 (58cf8f9c3 2026-10-13)"

PKG = "lens-cargo-fixture"
PKG_VERSION_A = "0.1.0"
PKG_VERSION_B = "0.1.1"
OTHER = "lens-cargo-other"
BINS = ["lens-one", "lens-two"]
OTHER_BINS = ["lens-other"]

MAX_STREAM = 1600
MAX_FAIL_STREAM = 3000
MAX_MANIFEST = 4200


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def is_within(path: Path, parent: Path) -> bool:
    try:
        return os.path.commonpath([str(path), str(parent)]) == str(parent)
    except ValueError:
        return False


def physical(path: Path) -> Path:
    return Path(os.path.realpath(str(path)))


def sandbox_quote(value: str) -> str:
    return '"' + value.replace("\\", "\\\\").replace('"', '\\"') + '"'


def package_id_parts(package_id: str) -> tuple[str, str, str]:
    match = re.match(r"^(\S+) (\S+) \((.+)\)$", package_id)
    if not match:
        raise ValueError(f"unparsable package id: {package_id!r}")
    return match.group(1), match.group(2), match.group(3)


def json_no_duplicate_keys(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError(f"duplicate JSON key: {key!r}")
        result[key] = value
    return result


class Fixture:
    def __init__(self, args: argparse.Namespace) -> None:
        self.args = args
        self.label = args.label
        self.brief = args.brief
        self.workdir_arg = Path(args.workdir) if args.workdir else None
        self.toolchain_arg = Path(args.toolchain)
        self.checkout_arg = Path(args.checkout)
        self.real_home = Path(pwd.getpwuid(os.getuid()).pw_dir)
        self.passed = 0
        self.failed = 0
        self.unsupported_count = 0
        self.skipped_count = 0
        self.profile: Path | None = None
        self.profile_sha256 = ""
        self.redactions: list[tuple[str, str]] = []
        self.env_receipt_printed = False
        # prepare_root initializes these paths before any fixture subprocess runs.
        self.workdir: Path
        self.root: Path
        self.parent: Path
        self.escape_canary: Path
        self.cargo: Path
        self.rustc: Path
        self.checkout: Path
        self.toolchain: Path
        # Redaction is live before any report, argument error or check.
        for path, marker in [
            (str(self.real_home), "<HOME>"),
            (str(self.toolchain_arg), "<TOOLCHAIN>"),
            (str(self.checkout_arg), "<CHECKOUT>"),
            (str(self.workdir_arg) if self.workdir_arg else "", "<WORKDIR>"),
        ]:
            self.add_redaction(path, marker)

    # -- output helpers -----------------------------------------------------

    def add_redaction(self, old: str, new: str) -> None:
        if not old:
            return
        # Cargo records file URLs with percent-encoded path components. Redact
        # the raw path and the encodings it can appear as in a tracker/output.
        variants = {old, quote(old, safe="/$()"), quote(old, safe="/")}
        for variant in variants:
            self.redactions = [(o, n) for o, n in self.redactions if o != variant]
            self.redactions.append((variant, new))
        self.redactions.sort(key=lambda item: len(item[0]), reverse=True)

    def fatal(self, message: str) -> Never:
        raise SystemExit(self.redact(message))

    def redact(self, text: str) -> str:
        for old, new in self.redactions:
            if old and old in text:
                text = text.replace(old, new)
        # A local file registry URL is not a public provenance identifier and
        # must not be mistaken for one in a transcript.
        text = text.replace("file://<ROOT>", "<LOCAL_REGISTRY>")
        text = text.replace("file:///<ROOT>", "<LOCAL_REGISTRY>")
        return text

    def bounded(self, text: str, limit: int) -> str:
        text = self.redact(text)
        if len(text) <= limit:
            return text
        return text[:limit] + f"\n...<{len(text) - limit:d} bytes truncated>..."

    def check(self, name: str, ok: bool, detail: str = "") -> bool:
        status = "PASS" if ok else "FAIL"
        if ok:
            self.passed += 1
        else:
            self.failed += 1
        print(f"CHECK {name} {status} {self.redact(detail)}")
        return ok

    @staticmethod
    def completed(result: dict) -> bool:
        return not result.get("timed_out") and isinstance(result.get("exit"), int) and result["exit"] >= 0

    def succeeded(self, result: dict) -> bool:
        return self.completed(result) and result["exit"] == 0

    def refused(self, result: dict) -> bool:
        return self.completed(result) and result["exit"] != 0

    def require_clean(self, phase: str) -> None:
        if self.failed or self.skipped_count:
            self.fatal(f"{phase} safety gate missed (failed={self.failed:d} skipped={self.skipped_count:d}); aborting before fixture build/install")

    def unsupported(self, name: str, detail: str) -> None:
        self.unsupported_count += 1
        print(f"UNSUPPORTED {name} {self.redact(detail)}")

    def skip(self, name: str, detail: str) -> None:
        self.skipped_count += 1
        print(f"SKIP {name} {self.redact(detail)}")

    def note(self, name: str, detail: str) -> None:
        print(f"NOTE {name} {self.redact(detail)}")

    # -- root and profile ---------------------------------------------------

    def prepare_root(self) -> None:
        if not self.toolchain_arg.is_absolute():
            self.fatal("--toolchain must be an absolute path to a pinned toolchain directory")
        if not self.checkout_arg.is_absolute():
            self.fatal("--checkout must be an absolute path")
        if os.path.islink(self.toolchain_arg) or not self.toolchain_arg.is_dir():
            self.fatal("refusing a missing, non-directory or symlink --toolchain")
        self.toolchain = self.toolchain_arg
        bin_dir = self.toolchain / "bin"
        if os.path.islink(bin_dir) or not bin_dir.is_dir():
            self.fatal("refusing a --toolchain without a direct bin directory")
        for name in ("cargo", "rustc"):
            path = bin_dir / name
            if os.path.islink(path):
                self.fatal("refusing a symlink Cargo/rustc executable; pass the direct toolchain path")
            try:
                info = os.lstat(path)
            except OSError:
                self.fatal(f"required direct {name} executable is missing")
            if not stat.S_ISREG(info.st_mode) or not (info.st_mode & stat.S_IXUSR):
                self.fatal(f"required direct {name} executable is not a regular executable")
        self.cargo = bin_dir / "cargo"
        self.rustc = bin_dir / "rustc"
        self.add_redaction(str(self.toolchain), "<TOOLCHAIN>")

        if os.path.islink(self.checkout_arg) or not self.checkout_arg.is_dir():
            self.fatal("refusing a missing, non-directory or symlink --checkout")
        self.checkout = physical(self.checkout_arg)
        self.add_redaction(str(self.checkout), "<CHECKOUT>")

        if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._-]{0,63}", self.label):
            self.fatal("--label must be 1-64 simple ASCII characters: letters, digits, dot, underscore or hyphen, starting alphanumeric")

        temp_roots = set()
        # These are allowed parent directories, not file creation targets.
        for candidate in (Path(tempfile.gettempdir()), Path("/tmp"), Path("/var/tmp")):  # noqa: S108
            try:
                resolved = physical(candidate)
            except OSError:
                continue
            if resolved.is_dir():
                temp_roots.add(resolved)
        if not temp_roots:
            self.fatal("could not identify a physical system temp directory")

        if self.workdir_arg is None:
            base = physical(Path(tempfile.gettempdir()))
            workdir = Path(tempfile.mkdtemp(prefix="agent-lens-m15-", dir=str(base)))
        else:
            if not self.workdir_arg.is_absolute():
                self.fatal("--workdir must be absolute")
            if os.path.lexists(self.workdir_arg):
                self.fatal("refusing a pre-existing --workdir (including an empty dir or symlink); choose a fresh path")
            parent = self.workdir_arg.parent
            if not parent.is_dir():
                self.fatal("--workdir parent must already exist")
            workdir = physical(self.workdir_arg)
            if os.path.lexists(workdir):
                self.fatal("refusing a pre-existing physical --workdir")
            if not any(workdir != root and is_within(workdir, root) for root in temp_roots):
                self.fatal("--workdir must be a fresh child of the physical system temp")
            if is_within(workdir, self.real_home) or is_within(workdir, self.checkout) or is_within(self.checkout, workdir):
                self.fatal("refusing a --workdir overlapping the account home or checkout")
            try:
                os.mkdir(workdir, 0o700)
            except OSError as exc:
                self.fatal(f"could not create fresh --workdir: {exc}")

        self.workdir = workdir
        self.parent = workdir
        self.root = workdir / "fixture"
        self.escape_canary = workdir / ".escape-canary"
        self.add_redaction(str(self.root), "<ROOT>")
        self.add_redaction(str(self.workdir), "<WORKDIR>")
        self.add_redaction(str(self.parent), "<WORKDIR>")
        if os.path.lexists(self.root):
            self.fatal("internal fixture child already exists")
        if os.path.lexists(self.escape_canary):
            self.fatal("escape canary already exists; refusing to remove or reuse it")
        os.mkdir(self.root, 0o700)
        self.registry_index = self.root / "registry" / "index"
        self.registry_index_alt = self.root / "registry" / "index-alt"
        self.registry_tarballs = self.root / "registry" / "tarballs"
        self.registry_dl = self.root / "registry" / "crates"
        self.cargo_home = self.root / "cargo-home"
        self.home = self.root / "home"
        self.tmp = self.root / "tmp"
        self.cwd = self.root / "cwd"
        self.roots = self.root / "roots"
        self.containment = self.root / "containment"
        self.rustup_home = self.root / "rustup-home"
        self.xdg_config = self.root / "xdg-config"
        self.xdg_cache = self.root / "xdg-cache"
        self.target = self.root / "target"
        for path in [self.home, self.cargo_home, self.tmp, self.cwd,
                     self.roots, self.containment, self.rustup_home,
                     self.xdg_config, self.xdg_cache, self.target,
                     self.registry_tarballs, self.registry_dl]:
            path.mkdir(parents=True, exist_ok=False)
            os.chmod(path, 0o700)

    def write_profile(self) -> None:
        # G/M14 containment convention: default allow for the process sandbox,
        # then deny network and all writes; only the physical fixture child and
        # /dev/null are writable. The private workdir parent and its escape
        # canary stay outside the writable child. Reads of personal Cargo/rustup
        # state and the checkout are denied, with the read-only toolchain
        # re-admitted. This is the policy; only the probes below are observations.
        lines = [
            "(version 1)",
            "(allow default)",
            "(deny network*)",
            "(deny file-write*)",
            f"(allow file-write* (subpath {sandbox_quote(str(self.root))}) (literal \"/dev/null\"))",
            "(deny file-read* (subpath {}) (subpath {}) (subpath {}))".format(
                sandbox_quote(str(self.real_home / ".cargo")),
                sandbox_quote(str(self.real_home / ".rustup")),
                sandbox_quote(str(self.checkout)),
            ),
            f"(allow file-read* (subpath {sandbox_quote(str(self.toolchain))}))",
        ]
        text = "\n".join(lines) + "\n"
        path = self.root / "seatbelt.sb"
        path.write_text(text, encoding="utf-8")
        os.chmod(path, 0o400)
        self.profile = path
        self.profile_sha256 = sha256_bytes(text.encode("utf-8"))
        self.check("containment.profile.written", True, f"sha256={self.profile_sha256}")
        print(f"PROFILE key=seatbelt path=<ROOT>/seatbelt.sb sha256={self.profile_sha256}")
        for line in text.splitlines():
            print(f"PROFILE-RULE {self.redact(line)}")

    def verify_profile(self) -> bool:
        if self.profile is None:
            self.check("containment.profile.present", False, "profile missing")
            return False
        info = os.lstat(self.profile)
        ok = (
            stat.S_ISREG(info.st_mode)
            and not stat.S_ISLNK(info.st_mode)
            and sha256_file(self.profile) == self.profile_sha256
        )
        if not ok:
            self.check("containment.profile.unchanged", False, f"sha256={self.profile_sha256}")
        return ok

    # -- environment and process execution ----------------------------------

    def base_env(self) -> dict[str, str]:
        return {
            "HOME": str(self.home),
            "CARGO_HOME": str(self.cargo_home),
            "RUSTUP_HOME": str(self.rustup_home),
            "TMPDIR": str(self.tmp),
            "XDG_CONFIG_HOME": str(self.xdg_config),
            "XDG_CACHE_HOME": str(self.xdg_cache),
            "CARGO_TARGET_DIR": str(self.target),
            "PATH": "{}:/usr/bin:/bin:/usr/sbin:/sbin".format(self.toolchain / "bin"),
            "LANG": "C",
            "LC_ALL": "C",
            "TZ": "UTC",
            "RUSTC": str(self.rustc),
            "CC": "/usr/bin/cc",
            "AR": "/usr/bin/ar",
            "CARGO_TERM_COLOR": "never",
            "CARGO_INCREMENTAL": "0",
            "RUST_BACKTRACE": "0",
            "PYTHONDONTWRITEBYTECODE": "1",
            "GIT_CONFIG_GLOBAL": "/dev/null",
            "GIT_CONFIG_SYSTEM": "/dev/null",
            "GIT_AUTHOR_NAME": "m15-fixture",
            "GIT_AUTHOR_EMAIL": "m15-fixture@example.invalid",
            "GIT_AUTHOR_DATE": "2026-01-01T00:00:00+0000",
            "GIT_COMMITTER_NAME": "m15-fixture",
            "GIT_COMMITTER_EMAIL": "m15-fixture@example.invalid",
            "GIT_COMMITTER_DATE": "2026-01-01T00:00:00+0000",
            "NO_PROXY": "*",
            "no_proxy": "*",
        }

    def env_receipt(self, env: dict[str, str]) -> None:
        if self.env_receipt_printed:
            return
        self.env_receipt_printed = True
        keys = [
            "HOME", "CARGO_HOME", "RUSTUP_HOME", "TMPDIR", "XDG_CONFIG_HOME",
            "XDG_CACHE_HOME", "CARGO_TARGET_DIR", "PATH", "LANG", "LC_ALL",
            "TZ", "RUSTC", "CC", "AR", "CARGO_TERM_COLOR", "CARGO_INCREMENTAL",
            "GIT_CONFIG_GLOBAL", "GIT_CONFIG_SYSTEM", "NO_PROXY",
        ]
        for key in keys:
            print("ENV {}={}".format(key, self.redact(env.get(key, "<unset>"))))

    def execute(self, key: str, argv: list[str], cwd: Path,
                env: dict[str, str], timeout: int = 180,
                sandbox: bool = True, output_limit: int | None = None) -> dict:
        if sandbox and not self.verify_profile():
            self.fatal(f"seatbelt profile verification failed before {key}")
        actual_argv = list(argv)
        if sandbox:
            actual_argv = [str(SANDBOX_EXEC), "-f", str(self.profile)] + actual_argv
        started = time.monotonic()
        timed_out = False
        proc = subprocess.Popen(
            actual_argv,
            cwd=str(cwd),
            env=dict(env),
            stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            start_new_session=True,
        )
        try:
            stdout, stderr = proc.communicate(timeout=timeout)
            exit_code = proc.returncode
        except subprocess.TimeoutExpired:
            timed_out = True
            exit_code = None
            try:
                os.killpg(os.getpgid(proc.pid), signal.SIGKILL)
            except (ProcessLookupError, PermissionError):
                with contextlib.suppress(ProcessLookupError):
                    proc.kill()
            stdout, stderr = proc.communicate()
        stdout = stdout or b""
        stderr = stderr or b""
        elapsed_ms = int((time.monotonic() - started) * 1000)
        result = {
            "key": key,
            "argv": [self.redact(x) for x in actual_argv],
            "cwd": self.redact(str(cwd)),
            "exit": exit_code,
            "timed_out": timed_out,
            "elapsed_ms": elapsed_ms,
            "stdout": stdout.decode("utf-8", "replace"),
            "stderr": stderr.decode("utf-8", "replace"),
            "stdout_bytes": len(stdout),
            "stderr_bytes": len(stderr),
        }
        visible = not self.brief or exit_code != 0 or timed_out
        print(
            "RUN key={} argv={} cwd={} sandbox={:d} timeout_s={:d} exit={} timed_out={:d} elapsed_ms={:d}".format(key, json.dumps(result["argv"], separators=(",", ":")), result["cwd"], 1 if sandbox else 0, timeout, "timeout" if timed_out else exit_code, 1 if timed_out else 0, elapsed_ms)
        )
        if visible:
            limit = output_limit or (MAX_FAIL_STREAM if (exit_code not in (0, None) or timed_out) else MAX_STREAM)
            print("STDOUT key={} bytes={:d} text={}".format(key, len(stdout), json.dumps(self.bounded(result["stdout"], limit))))
            print("STDERR key={} bytes={:d} text={}".format(key, len(stderr), json.dumps(self.bounded(result["stderr"], limit))))
        return result

    def execute_plain(self, key: str, argv: list[str], cwd: Path,
                      env: dict[str, str], timeout: int = 60) -> dict:
        return self.execute(key, argv, cwd, env, timeout=timeout, sandbox=False)

    # -- host/toolchain identity -------------------------------------------

    def toolchain_identity(self) -> None:
        for path, label in [(self.cargo, "cargo"), (self.rustc, "rustc"),
                            (GIT, "git"), (SANDBOX_EXEC, "sandbox-exec")]:
            try:
                info = os.lstat(path)
            except OSError as exc:
                self.check(f"setup.toolchain.{label}.file", False, f"stat failed: {exc}")
                continue
            regular = stat.S_ISREG(info.st_mode)
            executable = bool(info.st_mode & stat.S_IXUSR)
            not_symlink = not stat.S_ISLNK(info.st_mode)
            self.check(
                f"setup.toolchain.{label}.file",
                regular and executable and not_symlink,
                f"path={self.redact(str(path))} mode={stat.S_IMODE(info.st_mode):o} sha256={sha256_file(path)}",
            )
        env = self.base_env()
        cargo_version = self.execute("identity.cargo.version", [str(self.cargo), "--version"], self.cwd, env)
        rustc_version = self.execute("identity.rustc.version", [str(self.rustc), "--version"], self.cwd, env)
        cargo_verbose = self.execute("identity.cargo.verbose", [str(self.cargo), "-vV"], self.cwd, env)
        rustc_verbose = self.execute("identity.rustc.verbose", [str(self.rustc), "-vV"], self.cwd, env)
        git_version = self.execute("identity.git.version", [str(GIT), "--version"], self.cwd, env)
        cargo_first = cargo_version["stdout"].strip().splitlines()[0] if cargo_version["stdout"].strip() else ""
        rustc_first = rustc_version["stdout"].strip().splitlines()[0] if rustc_version["stdout"].strip() else ""
        self.check("setup.toolchain.cargo.pinned", self.completed(cargo_version)
                   and cargo_first == EXPECTED_CARGO_VERSION,
                   f"observed={cargo_first!r} expected={EXPECTED_CARGO_VERSION!r}")
        self.check("setup.toolchain.rustc.pinned", self.completed(rustc_version)
                   and rustc_first == EXPECTED_RUSTC_VERSION,
                   f"observed={rustc_first!r} expected={EXPECTED_RUSTC_VERSION!r}")
        self.check("setup.toolchain.cargo.exit", self.succeeded(cargo_version))
        self.check("setup.toolchain.rustc.exit", self.succeeded(rustc_version))
        self.check("setup.toolchain.git.exit", self.succeeded(git_version))
        for line in cargo_verbose["stdout"].strip().splitlines():
            print(f"TOOLCHAIN cargo {self.redact(line)}")
        for line in rustc_verbose["stdout"].strip().splitlines():
            if line.startswith(("binary:", "commit-hash:", "commit-date:", "host:", "release:", "LLVM version:")):
                print(f"TOOLCHAIN rustc {self.redact(line)}")
        self.require_clean("toolchain identity")

    # -- containment probes -------------------------------------------------

    def containment_probes(self) -> None:
        env = self.base_env()
        inside = self.containment / "inside.txt"
        res = self.execute("containment.write.inside",
                           [str(SH), "-c", 'printf ok > "$1"', "m15", str(inside)],
                           self.cwd, env)
        self.check("containment.write.inside.allowed", self.succeeded(res) and inside.is_file()
                   and inside.read_text() == "ok", "path=<ROOT>/containment/inside.txt")

        escape = self.escape_canary
        canary_prechecked = not os.path.lexists(escape)
        res = self.execute("containment.write.outside",
                           [str(SH), "-c", 'printf escape > "$1"', "m15", str(escape)],
                           self.cwd, env)
        self.check("containment.write.outside.denied",
                   canary_prechecked and self.refused(res) and not os.path.lexists(escape),
                   "exit={} timed_out={:d} canary_exists={:d}".format(res["exit"], int(res["timed_out"]), int(os.path.lexists(escape))))

        # Loopback is part of network* and must also be denied. A control
        # connection outside the sandbox proves the listener is reachable.
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                self.send_response(200)
                self.end_headers()
                self.wfile.write(b"ok")

            def log_message(self, format: str, *args: object) -> None:
                return

        server = http.server.HTTPServer(("127.0.0.1", 0), Handler)
        port = server.server_address[1]
        thread = threading.Thread(target=server.serve_forever, daemon=True)
        thread.start()
        url = f"http://127.0.0.1:{port:d}/"
        try:
            control = self.execute_plain("containment.network.loopback.control",
                                         [str(CURL), "-sS", "--max-time", "3", "--noproxy", "*", url],
                                         self.cwd, env)
            self.check("containment.network.loopback.control", self.succeeded(control),
                       "outside listener control exit={} timed_out={:d}".format(control["exit"], int(control["timed_out"])))
            if self.succeeded(control):
                denied = self.execute("containment.network.loopback",
                                      [str(CURL), "-sS", "--max-time", "3", "--noproxy", "*", url],
                                      self.cwd, env)
                self.check("containment.network.loopback.denied", self.refused(denied),
                           "control_exit={} sandboxed_exit={}".format(control["exit"], denied["exit"]))
            else:
                self.check("containment.network.loopback.denied", False,
                           "outside control did not reach the loopback listener")
        finally:
            server.shutdown()
            server.server_close()
            thread.join(timeout=5)

        self.note("containment.observed_vs_policy",
                  "policy is deny network*, deny writes outside <ROOT>, deny reads of home Cargo/rustup and checkout; "
                  "observed probes are the in-root write, outside-canary denial and loopback denial")
        self.require_clean("containment")

    # -- fixture registry ---------------------------------------------------

    def write_crate(self, name: str, version: str, bins: list[str]) -> dict:
        src = self.root / "src" / (f"{name}-{version}")
        (src / "src" / "bin").mkdir(parents=True, exist_ok=True)
        manifest = [
            "[package]",
            f'name = "{name}"',
            f'version = "{version}"',
            'edition = "2021"',
            'license = "MIT"',
            'description = "Agent Lens M15-A local fixture; no dependencies"',
            "",
        ]
        for bin_name in bins:
            manifest.extend([
                "[[bin]]",
                f'name = "{bin_name}"',
                f'path = "src/bin/{bin_name}.rs"',
                "",
            ])
        (src / "Cargo.toml").write_text("\n".join(manifest), encoding="utf-8")
        for bin_name in bins:
            (src / "src" / "bin" / (f"{bin_name}.rs")).write_text(
                f'fn main() {{ println!("{bin_name} {version}"); }}\n',
                encoding="utf-8",
            )
        tar_path = self.registry_tarballs / (f"{name}-{version}.crate")
        # Deterministic archive: fixed metadata and gzip mtime so the same
        # fixture source yields the same index checksum on a fresh replay.
        payload = io.BytesIO()
        with tarfile.open(fileobj=payload, mode="w") as tar:
            for path in sorted(src.rglob("*")):
                if path.is_file():
                    info = tar.gettarinfo(str(path), arcname=f"{name}-{version}/{path.relative_to(src)}")
                    info.mtime = 0
                    info.uid = 0
                    info.gid = 0
                    info.uname = ""
                    info.gname = ""
                    info.mode = 0o644
                    with path.open("rb") as handle:
                        tar.addfile(info, handle)
        with tar_path.open("wb") as handle, gzip.GzipFile(fileobj=handle, mode="wb", mtime=0) as gz:
            gz.write(payload.getvalue())
        dl_path = self.registry_dl / name / version / "download"
        dl_path.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(tar_path, dl_path)
        return {
            "name": name,
            "version": version,
            "bins": bins,
            "sha256": sha256_file(tar_path),
            "size": tar_path.stat().st_size,
            "tar": str(tar_path),
            "dl": str(dl_path),
        }

    def build_index(self, index: Path, crates: list[dict], label: str) -> dict:
        index.mkdir(parents=True, exist_ok=True)
        config = {"dl": f"file://{self.registry_dl}/{{crate}}/{{version}}/download"}
        (index / "config.json").write_text(json.dumps(config, sort_keys=True) + "\n", encoding="utf-8")
        by_name: dict[str, list[dict]] = {}
        for crate in crates:
            by_name.setdefault(crate["name"], []).append(crate)
        index_files = []
        for name, versions in sorted(by_name.items()):
            if len(name) >= 4:
                rel = Path(name[:2]) / name[2:4] / name
            elif len(name) == 3:
                rel = Path("3") / name[0] / name
            else:
                rel = Path(name[0]) / name[1] / name
            target = index / rel
            target.parent.mkdir(parents=True, exist_ok=True)
            lines = []
            for crate in sorted(versions, key=lambda item: item["version"]):
                entry = {
                    "name": name,
                    "vers": crate["version"],
                    "deps": [],
                    "cksum": crate["sha256"],
                    "features": {},
                    "yanked": False,
                    "links": None,
                    "rust_version": "1.70",
                    "v": 2,
                }
                lines.append(json.dumps(entry, sort_keys=True))
            target.write_text("\n".join(lines) + "\n", encoding="utf-8")
            index_files.append(str(rel))
        env = self.base_env()
        for key, argv in [
            (f"registry.{label}.git-init", [str(GIT), "init", "-q", str(index)]),
            (f"registry.{label}.git-add", [str(GIT), "-C", str(index), "add", "-A"]),
            (f"registry.{label}.git-commit", [str(GIT), "-C", str(index),
                                                "-c", "user.name=m15-fixture",
                                                "-c", "user.email=m15-fixture@example.invalid",
                                                "commit", "-qm", "m15 fixture index"]),
        ]:
            res = self.execute(key, argv, self.root, env)
            if not self.succeeded(res):
                self.check(f"{key}.exit", False, "exit={}".format(res["exit"]))
                raise SystemExit("registry git operation failed")
        res = self.execute(f"registry.{label}.git-head",
                           [str(GIT), "-C", str(index), "rev-parse", "HEAD"], self.root, env)
        commit = res["stdout"].strip()
        self.check(f"registry.{label}.commit", self.succeeded(res) and bool(re.fullmatch(r"[0-9a-f]{40}", commit)),
                   "commit={} index_files={}".format(commit, ",".join(index_files)))
        print("REGISTRY key={} index=<ROOT>/registry/{} commit={} files={}".format(label, index.name, commit, ",".join(index_files)))
        return {"index": str(index), "commit": commit, "files": index_files, "config": config}

    def base_config(self) -> str:
        return (
            "[source.crates-io]\n"
            'replace-with = "local"\n'
            "[source.local]\n"
            f'registry = "file://{self.registry_index}"\n'
            "\n"
            "[registries.localfile]\n"
            f'index = "file://{self.registry_index}"\n'
            "\n"
            "[registries.localalt]\n"
            f'index = "file://{self.registry_index_alt}"\n'
        )

    def write_configs(self) -> dict[str, Path]:
        configs = {}
        base = self.base_config()
        (self.cargo_home / "config.toml").write_text(base, encoding="utf-8")
        for name, root in [
            ("explicit", self.roots / "cfg-explicit"),
            ("env", self.roots / "cfg-env"),
            ("config", self.roots / "cfg-config"),
        ]:
            path = self.cargo_home / (f"config-{name}.toml")
            path.write_text(base + f'\n[install]\nroot = "{root}"\n', encoding="utf-8")
            configs[name] = path
        registries = (
            "[registries.localfile]\n"
            f'index = "file://{self.registry_index}"\n'
            "\n"
            "[registries.localalt]\n"
            f'index = "file://{self.registry_index_alt}"\n'
        )
        path = self.cargo_home / "config-registries.toml"
        path.write_text(registries, encoding="utf-8")
        configs["registries"] = path
        return configs

    # -- manifests and snapshots -------------------------------------------

    def load_trackers(self, root: Path) -> dict:
        result = {"root": self.redact(str(root)), "v1": {}, "v2": {},
                  "errors": [], "files": {}, "top_keys": {}}
        v1_path = root / ".crates.toml"
        v2_path = root / ".crates2.json"
        if v1_path.is_file() and not v1_path.is_symlink():
            raw = v1_path.read_bytes()
            result["files"][".crates.toml"] = {"size": len(raw), "sha256": sha256_bytes(raw)}
            try:
                parsed = tomllib.loads(raw.decode("utf-8"))
                result["top_keys"][".crates.toml"] = sorted(parsed.keys())
                result["v1"] = parsed.get("v1", {})
            except Exception as exc:  # noqa: BLE001
                result["errors"].append(f".crates.toml parse: {exc}")
        else:
            result["files"][".crates.toml"] = {"size": 0, "sha256": "", "absent": True}
        if v2_path.is_file() and not v2_path.is_symlink():
            raw = v2_path.read_bytes()
            result["files"][".crates2.json"] = {"size": len(raw), "sha256": sha256_bytes(raw)}
            try:
                parsed = json.loads(raw.decode("utf-8"), object_pairs_hook=json_no_duplicate_keys)
                result["top_keys"][".crates2.json"] = sorted(parsed.keys())
                result["v2"] = parsed.get("installs", {})
            except Exception as exc:  # noqa: BLE001
                result["errors"].append(f".crates2.json parse: {exc}")
        else:
            result["files"][".crates2.json"] = {"size": 0, "sha256": "", "absent": True}
        if result["errors"]:
            return result
        if set(result["v1"].keys()) != set(result["v2"].keys()):
            result["errors"].append("v1/v2 package-id key sets differ")
        for package_id, bins in result["v1"].items():
            try:
                package_id_parts(package_id)
            except ValueError as exc:
                result["errors"].append(str(exc))
            if package_id not in result["v2"]:
                continue
            recorded = result["v2"][package_id].get("bins", [])
            if sorted(bins) != sorted(recorded):
                result["errors"].append(f"v1/v2 bin sets differ for {package_id}")
        names: dict[str, list[str]] = {}
        for package_id in result["v2"]:
            try:
                name, version, _source = package_id_parts(package_id)
            except ValueError:
                continue
            names.setdefault(name, []).append(version)
        result["package_names"] = names
        return result

    def select(self, root: Path, name: str, version: str, source_contains: str | None = None,
               source_suffix: str | None = None) -> dict:
        trackers = self.load_trackers(root)
        matches = []
        for package_id in trackers["v2"]:
            try:
                pkg_name, pkg_version, source = package_id_parts(package_id)
            except ValueError:
                continue
            if pkg_name != name or pkg_version != version:
                continue
            if source_contains is not None and source_contains not in source:
                continue
            if source_suffix is not None:
                suffix_variants = {
                    source_suffix,
                    quote(source_suffix, safe="/$()"),
                    quote(source_suffix, safe="/"),
                }
                if not any(source.endswith(variant) for variant in suffix_variants):
                    continue
            matches.append({"package_id": package_id, "source": source,
                            "record": trackers["v2"][package_id],
                            "bins": trackers["v1"].get(package_id, [])})
        if len(matches) != 1:
            return {"matches": matches, "error": f"expected exactly one exact entry; got {len(matches):d}"}
        return {"match": matches[0], "matches": matches}

    def snapshot(self, root: Path) -> dict:
        trackers = self.load_trackers(root)
        bins = {}
        bin_dir = root / "bin"
        if bin_dir.is_dir():
            for path in sorted(bin_dir.iterdir()):
                info = os.lstat(path)
                if stat.S_ISREG(info.st_mode):
                    bins[path.name] = {
                        "type": "regular",
                        "size": info.st_size,
                        "mode": oct(stat.S_IMODE(info.st_mode)),
                        "sha256": sha256_file(path),
                    }
                elif stat.S_ISLNK(info.st_mode):
                    bins[path.name] = {"type": "symlink", "target": os.readlink(path)}
                else:
                    bins[path.name] = {"type": "other", "mode": oct(stat.S_IMODE(info.st_mode))}
        top = sorted(path.name for path in root.iterdir()) if root.exists() else []
        return {"root": self.redact(str(root)), "trackers": trackers, "bins": bins, "top": top}

    def emit_snapshot(self, key: str, snap: dict, include_manifest: bool = True) -> None:
        trackers = snap["trackers"]
        print("SNAPSHOT key={} root={} top={} crates_toml_sha256={} crates2_sha256={} bins={}".format(
                  key,
                  snap["root"],
                  json.dumps(snap["top"]),
                  trackers["files"].get(".crates.toml", {}).get("sha256", ""),
                  trackers["files"].get(".crates2.json", {}).get("sha256", ""),
                  json.dumps(snap["bins"], sort_keys=True, separators=(",", ":")),
              ))
        if trackers["errors"]:
            print("SNAPSHOT-ERROR key={} errors={}".format(key, json.dumps(trackers["errors"])))
        # Manifest text is emitted by the caller, which knows the root path.

    def emit_manifest(self, key: str, root: Path) -> None:
        for filename in (".crates.toml", ".crates2.json"):
            path = root / filename
            if not path.is_file():
                print(f"MANIFEST key={key} file={filename} absent=1")
                continue
            raw = path.read_bytes()
            text = self.bounded(raw.decode("utf-8", "replace"), MAX_MANIFEST)
            print(f"MANIFEST key={key} file={filename} sha256={sha256_bytes(raw)} bytes={len(raw):d} text={json.dumps(text)}")

    def snapshot_equal(self, left: dict, right: dict) -> bool:
        return (
            left["trackers"]["files"] == right["trackers"]["files"]
            and left["bins"] == right["bins"]
            and left["top"] == right["top"]
        )

    # -- install/uninstall commands ----------------------------------------

    def cargo_install(self, key: str, root: Path | None, package: str, version: str,
                      config: Path | None = None, registry: str | None = None,
                      env_extra: dict[str, str] | None = None,
                      env_remove: list[str] | None = None,
                      extra: list[str] | None = None, offline: bool = True,
                      timeout: int = 180) -> dict:
        env = self.base_env()
        if env_extra:
            env.update(env_extra)
        for key_name in env_remove or []:
            env.pop(key_name, None)
        self.env_receipt(env)
        argv = [str(self.cargo), "install"]
        if config is not None:
            argv.extend(["--config", str(config)])
        if registry is not None:
            argv.extend(["--registry", registry])
        if root is not None:
            argv.extend(["--root", str(root)])
        if offline:
            argv.append("--offline")
        if extra:
            argv.extend(extra)
        argv.append(f"{package}@{version}")
        return self.execute(key, argv, self.cwd, env, timeout=timeout)

    def cargo_uninstall(self, key: str, root: Path, spec: str,
                        timeout: int = 120,
                        env_extra: dict[str, str] | None = None) -> dict:
        env = self.base_env()
        if env_extra:
            env.update(env_extra)
        self.env_receipt(env)
        argv = [str(self.cargo), "uninstall", "--offline", "--root", str(root), spec]
        return self.execute(key, argv, self.cwd, env, timeout=timeout)

    # -- main flow ----------------------------------------------------------

    def copy_fixture_root(self, source: Path, name: str) -> Path:
        dest = self.roots / name
        if os.path.lexists(dest):
            self.fatal("probe copy target already exists")
        shutil.copytree(source, dest)
        return dest

    def ambiguity_uninstall(self, key: str, root: Path, spec: str) -> None:
        before = self.snapshot(root)
        res = self.cargo_uninstall(key, root, spec)
        after = self.snapshot(root)
        self.emit_snapshot(key + ".before", before)
        self.emit_manifest(key + ".before", root)
        self.emit_snapshot(key + ".after", after)
        self.emit_manifest(key + ".after", root)
        self.check(key + ".refused",
                   self.completed(res) and res["exit"] == 101 and "ambiguous" in res["stderr"],
                   "exit={} timed_out={:d} stderr_has_ambiguous={:d}".format(res["exit"], int(res["timed_out"]), int("ambiguous" in res["stderr"])))
        self.check(key + ".no_change", self.snapshot_equal(before, after),
                   "both tracker bodies and live bin hashes unchanged")

    def run(self) -> int:
        print("M15-A cargo feasibility fixture")
        self.prepare_root()
        print("STARTED local={} label={} workdir={}".format(time.strftime("%Y-%m-%dT%H:%M:%S%z"), self.label, self.redact(str(self.workdir))))
        print(f"HOST python={sys.version.split()[0]} platform={sys.platform}")
        self.write_profile()
        self.toolchain_identity()
        self.containment_probes()

        crate_a = self.write_crate(PKG, PKG_VERSION_A, BINS)
        crate_b = self.write_crate(PKG, PKG_VERSION_B, BINS)
        crate_other = self.write_crate(OTHER, "0.1.0", OTHER_BINS)
        self.build_index(self.registry_index, [crate_a, crate_b, crate_other], "main")
        self.build_index(self.registry_index_alt, [crate_a], "alt")
        print("FIXTURE crate_a={} crate_b={} other={}".format(json.dumps({k: crate_a[k] for k in ("name", "version", "bins", "sha256", "size")}, sort_keys=True),
                 json.dumps({k: crate_b[k] for k in ("name", "version", "bins", "sha256", "size")}, sort_keys=True),
                 json.dumps({k: crate_other[k] for k in ("name", "version", "bins", "sha256", "size")}, sort_keys=True)))
        configs = self.write_configs()

        # Populate the private CARGO_HOME index/cache with a real local install.
        # The seatbelt denies all network, so this is a file-registry install
        # without external egress. The measured installs below use --offline.
        seed_root = self.roots / "seed"
        seed = self.cargo_install("install.seed", seed_root, PKG, PKG_VERSION_A, offline=False)
        self.check("install.seed.exit", self.succeeded(seed), "exit={}".format(seed["exit"]))
        seed_trackers = self.load_trackers(seed_root)
        self.check("install.seed.trackers.consistent",
                   not seed_trackers["errors"] and len(seed_trackers["v2"]) == 1,
                   "errors={} entries={:d}".format(json.dumps(seed_trackers["errors"]), len(seed_trackers["v2"])))
        # A private CARGO_HOME starts with no downloaded .crate files. Seed the
        # other crate and the second version through the same file registry so
        # the measured installs can use --offline. No network is reachable.
        for key, seed_name, seed_pkg, seed_ver in [
            ("install.seed.other", "seed-other", OTHER, "0.1.0"),
            ("install.seed.version", "seed-version", PKG, PKG_VERSION_B),
        ]:
            res = self.cargo_install(key, self.roots / seed_name, seed_pkg, seed_ver, offline=False)
            self.check(f"{key}.exit", self.succeeded(res), "exit={}".format(res["exit"]))

        # Target root: fixture package plus an unrelated package.
        main_root = self.roots / "main"
        res = self.cargo_install("install.main", main_root, PKG, PKG_VERSION_A)
        self.check("install.main.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        selected = self.select(main_root, PKG, PKG_VERSION_A)
        self.check("install.main.entry.exact", "match" in selected,
                   selected.get("error", selected.get("match", {}).get("package_id", "")))
        if "match" in selected:
            source = selected["match"]["source"]
            self.check("install.main.recorded_source.crates_io",
                       source == "registry+https://github.com/rust-lang/crates.io-index",
                       f"recorded_source={source}")
            self.check("install.main.recorded_source.local_replacement",
                       "file://" not in source,
                       f"recorded_source={source}")
            self.check("install.main.bins", sorted(selected["match"]["bins"]) == sorted(BINS),
                       "bins={}".format(json.dumps(sorted(selected["match"]["bins"]))))
        self.check("install.main.replacement_config",
                   f'registry = "file://{self.registry_index}"' in self.base_config(),
                   "config source.local points at <ROOT>/registry/index")
        main_before = self.snapshot(main_root)
        self.emit_snapshot("main.after_pkg", main_before)
        self.emit_manifest("main.after_pkg", main_root)

        res = self.cargo_install("install.main.other", main_root, OTHER, "0.1.0")
        self.check("install.main.other.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        main_before = self.snapshot(main_root)
        other_selected = self.select(main_root, OTHER, "0.1.0")
        self.check("install.main.other.entry.exact", "match" in other_selected,
                   other_selected.get("error", ""))
        self.check("install.main.both_packages", len(main_before["trackers"]["v2"]) == 2,
                   "entries={:d}".format(len(main_before["trackers"]["v2"])))
        self.emit_snapshot("main.before_uninstall", main_before)
        self.emit_manifest("main.before_uninstall", main_root)

        # Same crate/version in a sibling root.
        sibling_root = self.roots / "sibling"
        res = self.cargo_install("install.sibling", sibling_root, PKG, PKG_VERSION_A)
        self.check("install.sibling.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        sibling_before = self.snapshot(sibling_root)
        self.emit_snapshot("sibling.before_uninstall", sibling_before)
        self.emit_manifest("sibling.before_uninstall", sibling_root)

        # Second version in a third root.
        version_root = self.roots / "version"
        res = self.cargo_install("install.version", version_root, PKG, PKG_VERSION_B)
        self.check("install.version.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        version_before = self.snapshot(version_root)
        version_selected = self.select(version_root, PKG, PKG_VERSION_B)
        self.check("install.version.entry.exact", "match" in version_selected,
                   version_selected.get("error", ""))
        self.emit_snapshot("version.before_uninstall", version_before)
        self.emit_manifest("version.before_uninstall", version_root)

        # Root resolution: --root wins over CARGO_INSTALL_ROOT and config.
        explicit_root = self.roots / "explicit"
        env_root = self.roots / "env-root"
        res = self.cargo_install(
            "roots.explicit", explicit_root, PKG, PKG_VERSION_A,
            config=configs["explicit"],
            env_extra={"CARGO_INSTALL_ROOT": str(env_root)},
        )
        self.check("roots.explicit.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        explicit_sel = self.select(explicit_root, PKG, PKG_VERSION_A)
        self.check("roots.explicit.wins", "match" in explicit_sel,
                   "recorded source root={}".format(explicit_sel.get("match", {}).get("package_id", "")))
        self.check("roots.explicit.env_root_untouched",
                   not (env_root / "bin").exists() and not (env_root / ".crates.toml").exists(),
                   "CARGO_INSTALL_ROOT was set but --root was explicit")
        self.check("roots.explicit.config_root_untouched",
                   not (self.roots / "cfg-explicit" / "bin").exists(),
                   "config [install].root was set but --root was explicit")

        # Root resolution: CARGO_INSTALL_ROOT wins over config.
        env_only_root = self.roots / "env-only"
        res = self.cargo_install(
            "roots.env", None, PKG, PKG_VERSION_A,
            config=configs["env"],
            env_extra={"CARGO_INSTALL_ROOT": str(env_only_root)},
        )
        self.check("roots.env.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        self.check("roots.env.wins", "match" in self.select(env_only_root, PKG, PKG_VERSION_A),
                   "CARGO_INSTALL_ROOT selected")
        self.check("roots.env.config_root_untouched",
                   not (self.roots / "cfg-env" / "bin").exists(),
                   "config [install].root lost to CARGO_INSTALL_ROOT")

        # Root resolution: config [install].root.
        config_root = self.roots / "cfg-config"
        res = self.cargo_install("roots.config", None, PKG, PKG_VERSION_A,
                                 config=configs["config"])
        self.check("roots.config.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        self.check("roots.config.selected", "match" in self.select(config_root, PKG, PKG_VERSION_A),
                   "config [install].root selected")

        # Root resolution: default root is CARGO_HOME.
        cargo_home_default = self.root / "cargo-home-default"
        cargo_home_default.mkdir(parents=True, exist_ok=True)
        (cargo_home_default / "config.toml").write_text(self.base_config(), encoding="utf-8")
        res = self.cargo_install(
            "roots.cargo_home", None, PKG, PKG_VERSION_A,
            env_extra={"CARGO_HOME": str(cargo_home_default)}, offline=False,
        )
        self.check("roots.cargo_home.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        self.check("roots.cargo_home.default_root",
                   (cargo_home_default / "bin" / BINS[0]).is_file()
                   and (cargo_home_default / ".crates.toml").is_file()
                   and "match" in self.select(cargo_home_default, PKG, PKG_VERSION_A),
                   "default root under $CARGO_HOME")

        # Root resolution: with CARGO_HOME unset, default root is $HOME/.cargo.
        home_default = self.root / "home-default"
        (home_default / ".cargo").mkdir(parents=True, exist_ok=True)
        (home_default / ".cargo" / "config.toml").write_text(self.base_config(), encoding="utf-8")
        res = self.cargo_install(
            "roots.home_cargo", None, PKG, PKG_VERSION_A,
            env_extra={"HOME": str(home_default)}, env_remove=["CARGO_HOME"],
            offline=False,
        )
        self.check("roots.home_cargo.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        self.check("roots.home_cargo.default_root",
                   (home_default / ".cargo" / "bin" / BINS[0]).is_file()
                   and (home_default / ".cargo" / ".crates.toml").is_file()
                   and "match" in self.select(home_default / ".cargo", PKG, PKG_VERSION_A),
                   "default root under $HOME/.cargo")

        # Distinct recipes, same record.
        recipe_default = self.roots / "recipe-default"
        recipe_bins = self.roots / "recipe-bins"
        res_a = self.cargo_install("recipes.default", recipe_default, PKG, PKG_VERSION_A)
        res_b = self.cargo_install("recipes.bins", recipe_bins, PKG, PKG_VERSION_A, extra=["--bins"])
        self.check("recipes.exit", self.succeeded(res_a) and self.succeeded(res_b),
                   "default={} bins={}".format(res_a["exit"], res_b["exit"]))
        trackers_default = self.load_trackers(recipe_default)
        trackers_bins = self.load_trackers(recipe_bins)
        self.check("recipes.records_identical",
                   not trackers_default["errors"] and not trackers_bins["errors"]
                   and trackers_default["v2"] == trackers_bins["v2"]
                   and trackers_default["v1"] == trackers_bins["v1"]
                   and trackers_default["files"] == trackers_bins["files"],
                   "v2_equal={:d} v1_equal={:d} files_equal={:d}".format(int(trackers_default["v2"] == trackers_bins["v2"]), int(trackers_default["v1"] == trackers_bins["v1"]), int(trackers_default["files"] == trackers_bins["files"])))
        self.emit_manifest("recipes.default", recipe_default)
        self.emit_manifest("recipes.bins", recipe_bins)

        # Recorded source: direct local registry vs crates.io replacement.
        local_root = self.roots / "source-local"
        res = self.cargo_install("source.local", local_root, PKG, PKG_VERSION_A,
                                 config=configs["registries"], registry="localfile")
        if not self.succeeded(res):
            # A fresh registry name can require one index update; it is still
            # a file URL and the sandbox denies all network.
            res = self.cargo_install("source.local.retry", local_root, PKG, PKG_VERSION_A,
                                     config=configs["registries"], registry="localfile",
                                     offline=False)
        local_sel = self.select(local_root, PKG, PKG_VERSION_A)
        self.check("source.local.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        self.check("source.local.recorded_source",
                   "match" in local_sel and "registry+file://" in local_sel["match"]["source"]
                   and "crates.io" not in local_sel["match"]["source"],
                   local_sel.get("match", {}).get("source", local_sel.get("error", "")))
        alt_root = self.roots / "source-alt"
        res = self.cargo_install("source.alt", alt_root, PKG, PKG_VERSION_A,
                                 config=configs["registries"], registry="localalt",
                                 offline=False)
        alt_sel = self.select(alt_root, PKG, PKG_VERSION_A)
        self.check("source.alt.exit", self.succeeded(res), "exit={}".format(res["exit"]))
        self.check("source.alt.recorded_source_distinct",
                   "match" in alt_sel and "registry+file://" in alt_sel["match"]["source"]
                   and "index-alt" in alt_sel["match"]["source"],
                   alt_sel.get("match", {}).get("source", alt_sel.get("error", "")))

        # Same package name in one root with disjoint --bin selections.
        # This tests exactly those inputs; it does not generalize to all
        # same-root installs (overlapping bins replace the prior record).
        coexist_version = self.roots / "coexist-version"
        rv1 = self.cargo_install("coexist.version.first", coexist_version, PKG, PKG_VERSION_A,
                                 extra=["--bin", "lens-one"])
        self.check("coexist.version.first.exit", self.succeeded(rv1), "exit={}".format(rv1["exit"]))
        sv1 = self.snapshot(coexist_version)
        self.emit_snapshot("coexist.version.after_first", sv1)
        self.emit_manifest("coexist.version.after_first", coexist_version)
        rv2 = self.cargo_install("coexist.version.second", coexist_version, PKG, PKG_VERSION_B,
                                 extra=["--bin", "lens-two"])
        self.check("coexist.version.second.exit", self.succeeded(rv2), "exit={}".format(rv2["exit"]))
        sv2 = self.snapshot(coexist_version)
        self.emit_snapshot("coexist.version.after_second", sv2)
        self.emit_manifest("coexist.version.after_second", coexist_version)
        cv_a = self.select(coexist_version, PKG, PKG_VERSION_A)
        cv_b = self.select(coexist_version, PKG, PKG_VERSION_B)
        self.check("coexist.version.both_entries",
                   len(sv2["trackers"]["v2"]) == 2 and len(sv2["trackers"]["v1"]) == 2
                   and "match" in cv_a and "match" in cv_b,
                   "v2_entries={:d} v1_entries={:d}".format(len(sv2["trackers"]["v2"]), len(sv2["trackers"]["v1"])))
        self.check("coexist.version.separate_bins",
                   sorted(sv2["bins"]) == ["lens-one", "lens-two"]
                   and cv_a.get("match", {}).get("bins") == ["lens-one"]
                   and cv_b.get("match", {}).get("bins") == ["lens-two"],
                   "bins={}".format(json.dumps(sorted(sv2["bins"]))))
        self.check("coexist.version.distinct_ids",
                   cv_a.get("match", {}).get("package_id") != cv_b.get("match", {}).get("package_id"),
                   "0.1.0 and 0.1.1 records both present")

        coexist_source = self.roots / "coexist-source"
        rs1 = self.cargo_install("coexist.source.first", coexist_source, PKG, PKG_VERSION_A,
                                 config=configs["registries"], registry="localfile",
                                 extra=["--bin", "lens-one"], offline=False)
        self.check("coexist.source.first.exit", self.succeeded(rs1), "exit={}".format(rs1["exit"]))
        ss1 = self.snapshot(coexist_source)
        self.emit_snapshot("coexist.source.after_first", ss1)
        self.emit_manifest("coexist.source.after_first", coexist_source)
        rs2 = self.cargo_install("coexist.source.second", coexist_source, PKG, PKG_VERSION_A,
                                 config=configs["registries"], registry="localalt",
                                 extra=["--bin", "lens-two"], offline=False)
        self.check("coexist.source.second.exit", self.succeeded(rs2), "exit={}".format(rs2["exit"]))
        ss2 = self.snapshot(coexist_source)
        self.emit_snapshot("coexist.source.after_second", ss2)
        self.emit_manifest("coexist.source.after_second", coexist_source)
        cs_a = self.select(coexist_source, PKG, PKG_VERSION_A, source_suffix=str(self.registry_index))
        cs_b = self.select(coexist_source, PKG, PKG_VERSION_A, source_suffix=str(self.registry_index_alt))
        self.check("coexist.source.both_entries",
                   len(ss2["trackers"]["v2"]) == 2 and len(ss2["trackers"]["v1"]) == 2
                   and "match" in cs_a and "match" in cs_b,
                   "v2_entries={:d} v1_entries={:d}".format(len(ss2["trackers"]["v2"]), len(ss2["trackers"]["v1"])))
        self.check("coexist.source.separate_bins",
                   sorted(ss2["bins"]) == ["lens-one", "lens-two"]
                   and cs_a.get("match", {}).get("bins") == ["lens-one"]
                   and cs_b.get("match", {}).get("bins") == ["lens-two"],
                   "bins={}".format(json.dumps(sorted(ss2["bins"]))))
        self.check("coexist.source.distinct_sources",
                   cs_a.get("match", {}).get("package_id") != cs_b.get("match", {}).get("package_id")
                   and cs_a.get("match", {}).get("source") != cs_b.get("match", {}).get("source"),
                   "localfile and localalt records both present")

        # Name-only and name@version ambiguity probes run on private copies so
        # no successful tracker is edited. The name-only refusal above leaves
        # both version rows intact but does not show what an exact spec does;
        # the two exact specs therefore run as real Cargo commands on separate
        # fresh copies of the same disjoint-bin two-version root, and the
        # before/after snapshots are observed rather than inferred from select().
        version_copy = self.copy_fixture_root(coexist_version, "ambiguity-version-copy")
        self.ambiguity_uninstall("ambiguity.version.name_only", version_copy, PKG)
        for suffix, version, removed_bin, kept_version, kept_bin in [
            ("v1", PKG_VERSION_A, BINS[0], PKG_VERSION_B, BINS[1]),
            ("v2", PKG_VERSION_B, BINS[1], PKG_VERSION_A, BINS[0]),
        ]:
            exact_copy = self.copy_fixture_root(
                coexist_version, f"ambiguity-version-exact-{suffix}")
            exact_key = f"ambiguity.version.exact_spec_{suffix}"
            exact_before = self.snapshot(exact_copy)
            target_before = self.select(exact_copy, PKG, version)
            kept_before = self.select(exact_copy, PKG, kept_version)
            exact = self.cargo_uninstall(exact_key, exact_copy, f"{PKG}@{version}")
            exact_after = self.snapshot(exact_copy)
            self.emit_snapshot(exact_key + ".before", exact_before)
            self.emit_manifest(exact_key + ".before", exact_copy)
            self.emit_snapshot(exact_key + ".after", exact_after)
            self.emit_manifest(exact_key + ".after", exact_copy)
            target_pid = target_before.get("match", {}).get("package_id", "")
            kept_pid = kept_before.get("match", {}).get("package_id", "")
            self.check(exact_key + ".green", self.succeeded(exact),
                       f"exit={exact['exit']} exact {PKG}@{version} with both rows present")
            self.check(exact_key + ".target_rows_removed",
                       bool(target_pid)
                       and target_pid not in exact_after["trackers"]["v1"]
                       and target_pid not in exact_after["trackers"]["v2"],
                       f"removed v1/v2 records for {target_pid}")
            self.check(exact_key + ".kept_rows_unchanged",
                       bool(kept_pid)
                       and exact_before["trackers"]["v1"].get(kept_pid)
                       == exact_after["trackers"]["v1"].get(kept_pid)
                       and exact_before["trackers"]["v2"].get(kept_pid)
                       == exact_after["trackers"]["v2"].get(kept_pid),
                       f"other row bodies unchanged for {kept_pid}")
            self.check(exact_key + ".target_bin_removed",
                       removed_bin not in exact_after["bins"], f"bin={removed_bin}")
            self.check(exact_key + ".kept_bin_unchanged",
                       kept_bin in exact_after["bins"]
                       and exact_before["bins"].get(kept_bin, {}).get("sha256")
                       == exact_after["bins"][kept_bin]["sha256"],
                       f"other live bin hash unchanged for {kept_bin}")
            self.check(exact_key + ".package_id_sets_exact",
                       bool(kept_pid)
                       and set(exact_after["trackers"]["v1"]) == {kept_pid}
                       and set(exact_after["trackers"]["v2"]) == {kept_pid},
                       f"remaining ids={json.dumps(sorted(exact_after['trackers']['v2']))}")
            self.check(exact_key + ".bin_sets_exact",
                       sorted(exact_after["bins"]) == [kept_bin],
                       f"bins={json.dumps(sorted(exact_after['bins']))}")
            self.check(exact_key + ".trackers_consistent",
                       not exact_after["trackers"]["errors"],
                       json.dumps(exact_after["trackers"]["errors"]))
        source_copy = self.copy_fixture_root(coexist_source, "ambiguity-source-copy")
        self.ambiguity_uninstall("ambiguity.source.name_only", source_copy, PKG)
        self.ambiguity_uninstall("ambiguity.source.name_version", source_copy,
                                 f"{PKG}@{PKG_VERSION_A}")

        # A name-only uninstall is accepted by Cargo when exactly one package
        # of that name is installed. This is recorded, but the product's exact
        # spec remains the stricter target.
        name_only_root = self.roots / "name-only"
        self.cargo_install("name_only.install", name_only_root, PKG, PKG_VERSION_A)
        name_only = self.cargo_uninstall("name_only.uninstall", name_only_root, PKG)
        self.check("name_only.uninstall.accepted", self.succeeded(name_only),
                   "exit={} (unambiguous one-name case)".format(name_only["exit"]))

        # Wrong spec must be red with Cargo's no-match error and must not mutate.
        wrong = self.cargo_uninstall("uninstall.wrong_spec", main_root,
                                     f"{PKG}@{PKG_VERSION_B}")
        main_after_wrong = self.snapshot(main_root)
        self.check("uninstall.wrong_spec.red",
                   self.completed(wrong) and wrong["exit"] == 101
                   and "did not match any packages" in wrong["stderr"],
                   "exit={} timed_out={:d} expected_no_match_error={:d}".format(wrong["exit"], int(wrong["timed_out"]), int("did not match any packages" in wrong["stderr"])))
        self.check("uninstall.wrong_spec.no_change",
                   self.snapshot_equal(main_before, main_after_wrong),
                   "main manifest/bin hashes unchanged")
        self.emit_snapshot("main.after_wrong_spec", main_after_wrong)
        self.emit_manifest("main.after_wrong_spec", main_root)

        # Correct exact spec must be green and remove only the selected entry
        # and all of its binaries.
        correct = self.cargo_uninstall("uninstall.correct_spec", main_root,
                                       f"{PKG}@{PKG_VERSION_A}")
        self.check("uninstall.correct_spec.green", self.succeeded(correct),
                   "exit={}".format(correct["exit"]))
        main_after = self.snapshot(main_root)
        self.emit_snapshot("main.after_correct_spec", main_after)
        self.emit_manifest("main.after_correct_spec", main_root)
        remaining = self.select(main_root, OTHER, "0.1.0")
        self.check("uninstall.correct_spec.other_package_remains", "match" in remaining,
                   remaining.get("error", "unrelated crate still tracked"))
        other_pid = other_selected.get("match", {}).get("package_id", "")
        self.check("uninstall.correct_spec.other_record_unchanged",
                   bool(other_pid)
                   and main_before["trackers"]["v1"].get(other_pid) == main_after["trackers"]["v1"].get(other_pid)
                   and main_before["trackers"]["v2"].get(other_pid) == main_after["trackers"]["v2"].get(other_pid),
                   "unrelated v1/v2 record bodies are identical after exact uninstall")
        self.check("uninstall.correct_spec.other_bin_remains",
                   OTHER_BINS[0] in main_after["bins"]
                   and main_after["bins"][OTHER_BINS[0]]["sha256"]
                   == main_before["bins"][OTHER_BINS[0]]["sha256"],
                   "unrelated live bin hash unchanged")
        for bin_name in BINS:
            self.check(f"uninstall.correct_spec.fixture_bin_removed.{bin_name}",
                       bin_name not in main_after["bins"], f"bin={bin_name}")
        self.check("uninstall.correct_spec.main_entry_gone",
                   not any(PKG in package_id for package_id in main_after["trackers"]["v2"]),
                   "v2 keys={}".format(json.dumps(sorted(main_after["trackers"]["v2"]))))
        self.check("uninstall.correct_spec.manifests_consistent",
                   not main_after["trackers"]["errors"],
                   json.dumps(main_after["trackers"]["errors"]))
        self.check("uninstall.correct_spec.trackers_consistent",
                   (main_root / ".crates.toml").is_file()
                   and (main_root / ".crates2.json").is_file()
                   and not main_after["trackers"]["errors"]
                   and len(main_after["trackers"]["v1"]) == 1
                   and len(main_after["trackers"]["v2"]) == 1,
                   "v1_entries={:d} v2_entries={:d} errors={}".format(len(main_after["trackers"]["v1"]), len(main_after["trackers"]["v2"]), json.dumps(main_after["trackers"]["errors"])))

        sibling_after = self.snapshot(sibling_root)
        version_after = self.snapshot(version_root)
        self.check("uninstall.sibling_untouched", self.snapshot_equal(sibling_before, sibling_after),
                   "sibling tracker and bin hashes unchanged")
        self.check("uninstall.version_untouched", self.snapshot_equal(version_before, version_after),
                   "version-root tracker and bin hashes unchanged")
        self.emit_snapshot("sibling.after_main_uninstall", sibling_after)
        self.emit_manifest("sibling.after_main_uninstall", sibling_root)
        self.emit_snapshot("version.after_main_uninstall", version_after)
        self.emit_manifest("version.after_main_uninstall", version_root)

        # Exact uninstall with a pristine private CARGO_HOME (empty before the
        # install, separate empty home for uninstall; no seeded registry cache).
        pristine_install_home = self.root / "cargo-home-pristine-install"
        pristine_uninstall_home = self.root / "cargo-home-pristine-uninstall"
        pristine_install_home.mkdir(mode=0o700)
        pristine_uninstall_home.mkdir(mode=0o700)
        pristine_root = self.roots / "pristine"
        pristine_install = self.cargo_install(
            "pristine.install", pristine_root, PKG, PKG_VERSION_A,
            config=self.cargo_home / "config.toml",
            env_extra={"CARGO_HOME": str(pristine_install_home)}, offline=False,
        )
        self.check("pristine.install.exit", self.succeeded(pristine_install),
                   "exit={} empty private CARGO_HOME, file registry, network denied".format(pristine_install["exit"]))
        pristine_before = self.snapshot(pristine_root)
        pristine_uninstall = self.cargo_uninstall(
            "pristine.uninstall", pristine_root, f"{PKG}@{PKG_VERSION_A}",
            env_extra={"CARGO_HOME": str(pristine_uninstall_home)},
        )
        self.check("pristine.uninstall.green", self.succeeded(pristine_uninstall),
                   "exit={} separate empty CARGO_HOME".format(pristine_uninstall["exit"]))
        pristine_after = self.snapshot(pristine_root)
        self.emit_snapshot("pristine.before_uninstall", pristine_before)
        self.emit_snapshot("pristine.after_uninstall", pristine_after)
        self.check("pristine.uninstall.entry_gone",
                   not pristine_after["trackers"]["v2"]
                   and not any(name in pristine_after["bins"] for name in BINS),
                   "receipt/root targeting did not need a registry cache")
        self.check("pristine.uninstall.no_registry_cache",
                   not (pristine_uninstall_home / "registry").exists(),
                   "uninstaller CARGO_HOME has no registry cache")

        # A second exact uninstall proves the 0.1.1 record targets only its
        # own root/version.
        version_uninstall = self.cargo_uninstall("uninstall.version_spec", version_root,
                                                 f"{PKG}@{PKG_VERSION_B}")
        self.check("uninstall.version_spec.green", self.succeeded(version_uninstall),
                   "exit={}".format(version_uninstall["exit"]))
        version_final = self.snapshot(version_root)
        self.check("uninstall.version_spec.entry_gone",
                   not version_final["trackers"]["v2"]
                   and not any(name in version_final["bins"] for name in BINS),
                   "version root empty of fixture entry/binaries")
        self.emit_snapshot("version.after_version_uninstall", version_final)
        self.emit_manifest("version.after_version_uninstall", version_root)

        self.note("seed_cache",
                  "main fixture installs used the seeded private CARGO_HOME cache; the pristine case used an empty private CARGO_HOME")
        self.note("external_writer.race_boundary",
                  "not proved by this fixture; pinned Cargo tracker-file locks serialize Cargo instances, "
                  "but Agent Lens does not hold those locks across preview/confirm; see report")

        print(f"SUMMARY checks_passed={self.passed:d} checks_failed={self.failed:d} unsupported={self.unsupported_count:d} skipped={self.skipped_count:d}")
        result = "PASS" if self.failed == 0 else "FAIL"
        print(f"RESULT {result} label={self.label}")
        return 0 if self.failed == 0 else 1


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="M15-A Cargo feasibility fixture")
    parser.add_argument("--toolchain", required=True,
                        help="absolute path to the pinned toolchain directory containing direct bin/cargo and bin/rustc")
    parser.add_argument("--checkout", required=True,
                        help="absolute path to the read-only checkout to deny/redact; its contents are not used")
    parser.add_argument("--workdir",
                        help="fresh absolute parent under physical system temp; omitted uses tempfile.mkdtemp")
    parser.add_argument("--label", default="run", help="bounded simple ASCII label used in keys")
    parser.add_argument("--brief", action="store_true", help="omit successful command streams")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    fixture = Fixture(args)
    try:
        return fixture.run()
    except SystemExit:
        raise
    except Exception as exc:  # noqa: BLE001
        detail = fixture.redact(f"{type(exc).__name__}: {exc}")
        print(f"ERROR uncaught_exception=1 detail={json.dumps(detail)}")
        print(f"RESULT FAIL label={args.label} uncaught_exception=1")
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
