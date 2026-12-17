#!/usr/bin/env python3
import sys
sys.dont_write_bytecode = True

import argparse
import contextlib
import importlib.util
import io
import json
import os
import pathlib
import plistlib
import pwd
import re
import shlex
import shutil
import subprocess
import tempfile
import unittest

APP_PATH = None

def load_build_dev_app_module():
    script_path = pathlib.Path(__file__).resolve().parent.parent.parent / "scripts" / "build-dev-app.py"
    spec = importlib.util.spec_from_file_location("build_dev_app", script_path)
    if spec is None or spec.loader is None:
        raise RuntimeError(f"Unable to load the build-dev-app module from {script_path}")
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def custom_two_detector_registry() -> dict:
    """A valid, discriminating registry: exactly two entries in a non-default order."""
    return {
        "schemaVersion": 2,
        "detectors": [
            {
                "id": "opencode",
                "displayName": "OpenCode",
                "executableName": "opencode",
                "extraSearchRoots": ["~/.opencode/bin"],
                "fixture": {"layout": "singleDirectory", "expectedSource": "standalone"},
                "category": "aiAgent",
                "packages": [],
                "versionQuery": {"arguments": ["--version"], "stream": "stdout", "line": "first"},
            },
            {
                "id": "codex",
                "displayName": "Codex",
                "executableName": "codex",
                "extraSearchRoots": ["~/.local/bin"],
                "fixture": {"layout": "npmGlobal", "expectedSource": "npm"},
                "category": "aiAgent",
                "packages": [],
                "versionQuery": {"arguments": ["--version"], "stream": "stdout", "line": "first"},
            },
        ],
    }


def registry_file_in_bundle(bundle_dir: pathlib.Path) -> pathlib.Path:
    """The DefaultDetectors.json in one resource bundle, in either generated layout."""
    for candidate in [
        bundle_dir / "Contents" / "Resources" / "DefaultDetectors.json",
        bundle_dir / "DefaultDetectors.json",
    ]:
        if candidate.is_file():
            return candidate
    raise AssertionError(f"DefaultDetectors.json missing from resource bundle {bundle_dir}")


def registry_file_in_app(app: pathlib.Path) -> pathlib.Path:
    """The packaged DefaultDetectors.json the metadata points at."""
    with open(app / "Contents" / "Info.plist", "rb") as fp:
        plist = plistlib.load(fp)
    return registry_file_in_bundle(app / plist["AgentLensCoreResourceBundlePath"])


# Thin and fat Mach-O magic numbers, either byte order. A packaged bundle's only images are the app
# executable and the CLI; everything else it ships is metadata or the registry resource.
MACHO_MAGICS = frozenset({
    b"\xfe\xed\xfa\xce", b"\xce\xfa\xed\xfe",
    b"\xfe\xed\xfa\xcf", b"\xcf\xfa\xed\xfe",
    b"\xca\xfe\xba\xbe", b"\xbe\xba\xfe\xca",
})


def is_macho(path: pathlib.Path) -> bool:
    """Whether this file is a Mach-O image."""
    with open(path, "rb") as fp:
        return fp.read(4) in MACHO_MAGICS


class MachoBlock:
    """One otool load-command block, whose printed fields arrive in an order that varies."""

    def __init__(self, kind: str, sectname: str = ""):
        self.kind = kind
        self.sectname = sectname
        self.segname = ""
        self.fileoff = -1
        self.filesize = -1
        self.offset = -1
        self.size = -1


def macho_layout(path: pathlib.Path):
    """(debug-carrier ranges, LC_RPATH values) of one Mach-O image.

    Carriers are the places the Darwin toolchain legitimately repeats absolute build paths: the
    __LINKEDIT segment holds the linker's debug map and the symbol string table that map
    references, and a __debug_* section is the other documented carrier. A path anywhere else in
    the image is program data or a load command, which is a real dependency on the producing
    machine rather than an artefact of debug information.
    """
    inspected = subprocess.run(
        ["/usr/bin/otool", "-l", str(path)], capture_output=True, text=True, timeout=120
    )
    if inspected.returncode != 0:
        raise AssertionError(f"otool -l failed on {path.name}: {inspected.stderr.strip()}")

    carriers = []
    rpaths = []
    block = None
    in_rpath = False

    def flush():
        nonlocal block
        if block is None:
            return
        if block.kind == "segment":
            if block.segname == "__LINKEDIT" and block.fileoff >= 0 and block.filesize > 0:
                carriers.append((block.fileoff, block.fileoff + block.filesize))
        elif block.offset >= 0 and block.size > 0 and block.sectname.startswith("__debug_"):
            carriers.append((block.offset, block.offset + block.size))
        block = None

    for raw_line in inspected.stdout.splitlines():
        line = raw_line.strip()
        if line.startswith("cmd LC_SEGMENT"):
            flush()
            in_rpath = False
            block = MachoBlock("segment")
            continue
        if line.startswith("cmd LC_RPATH"):
            flush()
            in_rpath = True
            continue
        if line.startswith("cmd "):
            flush()
            in_rpath = False
            continue
        if line.startswith("sectname "):
            flush()
            in_rpath = False
            block = MachoBlock("section", line.split(None, 1)[1])
            continue
        if in_rpath and line.startswith("path "):
            rpaths.append(line[len("path "):].rsplit(" (offset ", 1)[0])
            continue
        if block is None:
            continue
        if not block.segname and line.startswith("segname "):
            block.segname = line.split(None, 1)[1]
        elif line.startswith("fileoff "):
            block.fileoff = int(line.split()[1])
        elif line.startswith("filesize "):
            block.filesize = int(line.split()[1])
        elif line.startswith("offset "):
            block.offset = int(line.split()[1])
        elif line.startswith("size "):
            block.size = int(line.split()[1], 16)
    flush()
    return carriers, rpaths


class DevAppBundlePackagingTests(unittest.TestCase):

    @classmethod
    def setUpClass(cls):
        if APP_PATH is None:
            raise RuntimeError("APP_PATH is not set; provide --app <path>")
        cls.app_path = APP_PATH.resolve()
        if not cls.app_path.is_dir():
            raise RuntimeError(f"Target app does not exist or is not a directory: {cls.app_path}")

        cls.root = cls.app_path.parent
        cls.swiftpm_dir = cls.root / "swiftpm"
        if not cls.swiftpm_dir.is_dir():
            raise RuntimeError(f"Derived swiftpm build directory does not exist: {cls.swiftpm_dir}")

        cls.packaging_dir = cls.root / "packaging"
        cls.packaging_dir.mkdir(parents=True, exist_ok=True)

        cls.clean_env = dict(os.environ)
        cls.clean_env.pop("PACKAGE_RESOURCE_BUNDLE_PATH", None)
        cls.clean_env.pop("PACKAGE_RESOURCE_BUNDLE_URL", None)

        cls.repo_root = pathlib.Path(__file__).resolve().parent.parent.parent

    def ensure_sandbox_profile(self) -> pathlib.Path:
        sb_file = self.packaging_dir / "deny-original-build.sb"
        if not sb_file.exists():
            profile_content = f"""(version 1)
(allow default)
(deny file-read* (subpath "{self.swiftpm_dir.resolve()}"))
"""
            sb_file.write_text(profile_content, encoding="utf-8")
        return sb_file

    def ensure_relocated_good_app(self, refresh: bool = False) -> pathlib.Path:
        """Ensure the canonical relocated good app exists (copy original, never move).

        Returns the path to <packaging_dir>/relocated/<app-name>. On first use it
        is copied from the original build; afterwards the existing copy is reused
        unless refresh=True, in which case the existing relocated copy is removed
        and rebuilt from the current original build. Never deletes or moves the
        original build, and never alters the original. The relocated copy itself is
        refreshed from the current original when requested, then left intact.
        Independent of test order: creates the relocation from the original on a
        clean packaging dir, so negative tests can run standalone.
        """
        relocated_dir = self.packaging_dir / "relocated"
        relocated_dir.mkdir(parents=True, exist_ok=True)
        relocated_app = relocated_dir / self.app_path.name
        if refresh and relocated_app.exists():
            # Fresh relocation of the current original app each invocation.
            # Remove only the known-owned relocated test copy, never the original.
            shutil.rmtree(relocated_app)
        if not relocated_app.exists():
            shutil.copytree(self.app_path, relocated_app, symlinks=False)
        return relocated_app

    def test_01_bundle_structure_and_metadata(self):
        macos_dir = self.app_path / "Contents" / "MacOS"
        executable = macos_dir / "AgentLensApp"
        self.assertTrue(executable.is_file(), f"Executable not found at {executable}")
        self.assertTrue(os.access(executable, os.X_OK), f"Executable {executable} is not executable")

        info_plist_path = self.app_path / "Contents" / "Info.plist"
        self.assertTrue(info_plist_path.is_file(), f"Info.plist not found at {info_plist_path}")

        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)

        self.assertEqual(plist.get("CFBundleExecutable"), "AgentLensApp")
        self.assertEqual(plist.get("CFBundlePackageType"), "APPL")
        self.assertEqual(plist.get("CFBundleIdentifier"), "com.agentlens.AgentLensApp")
        self.assertEqual(plist.get("CFBundleName"), "Agent Lens")
        self.assertEqual(plist.get("CFBundleShortVersionString"), "0.1.0")
        self.assertEqual(plist.get("CFBundleVersion"), "1")
        self.assertEqual(plist.get("LSMinimumSystemVersion"), "14.0")

        bundle_name = plist.get("AgentLensCoreResourceBundleName")
        self.assertIsNotNone(bundle_name, "Missing AgentLensCoreResourceBundleName in Info.plist")
        self.assertTrue(len(bundle_name) > 0)

        bundle_rel_path = plist.get("AgentLensCoreResourceBundlePath")
        self.assertIsNotNone(bundle_rel_path, "Missing AgentLensCoreResourceBundlePath in Info.plist")
        self.assertFalse(bundle_rel_path.startswith("/"), "AgentLensCoreResourceBundlePath must be relative")
        self.assertNotIn("..", bundle_rel_path, "AgentLensCoreResourceBundlePath must not contain traversal")

        expected_rel_path = f"Contents/Resources/{bundle_name}.bundle"
        self.assertEqual(bundle_rel_path, expected_rel_path, "Bundle path and name metadata must be consistent")

        bundled_resource_dir = self.app_path / bundle_rel_path
        self.assertTrue(bundled_resource_dir.is_dir(), f"Referenced resource bundle {bundled_resource_dir} is missing")

        # Check DefaultDetectors.json inside the bundled resource
        candidate_files = [
            bundled_resource_dir / "Contents" / "Resources" / "DefaultDetectors.json",
            bundled_resource_dir / "DefaultDetectors.json"
        ]
        detector_file = next((f for f in candidate_files if f.is_file()), None)
        if detector_file is None:
            self.fail("DefaultDetectors.json missing from packaged resource bundle")

        # Validate JSON content against expected registry schema
        with open(detector_file, "r", encoding="utf-8") as fp:
            data = json.load(fp)
        self.assertEqual(data.get("schemaVersion"), 2)
        detectors = data.get("detectors", [])
        self.assertEqual(len(detectors), 14)
        self.assertEqual(
            [d["id"] for d in detectors],
            [
                "codex", "opencode", "grok", "claude", "gemini", "cline",
                "hermes", "aider", "goose", "kiro-cli", "omp", "agy",
                "dsh", "qodercli",
            ],
        )

    def test_02_relocation_sandbox_denial_and_preflight(self):
        # 1. Fresh relocation of the current original app each invocation
        # (copy original, never move; never touches the original build)
        relocated_app = self.ensure_relocated_good_app(refresh=True)

        # Confirm original build is preserved intact
        self.assertTrue(self.app_path.is_dir())
        self.assertTrue(self.swiftpm_dir.is_dir())

        # 2. Find an existing file in original swiftpm dir to prove read denial
        control_files = list(self.swiftpm_dir.rglob("DefaultDetectors.json"))
        if not control_files:
            control_files = [f for f in self.swiftpm_dir.rglob("*") if f.is_file()]
        self.assertTrue(len(control_files) > 0, "No control file found in swiftpm build directory")
        control_file = control_files[0]

        # 3. Create sandbox profile denying read access to original build directory
        sb_file = self.ensure_sandbox_profile()

        # 4. Outside sandbox control read must succeed
        outside_res = subprocess.run(
            ["cat", str(control_file)],
            capture_output=True,
            text=True,
            timeout=10
        )
        self.assertEqual(outside_res.returncode, 0, "Outside sandbox read of control file must succeed")
        self.assertTrue(len(outside_res.stdout) > 0)

        # 5. Inside sandbox control read must fail with permission denial
        inside_res = subprocess.run(
            ["sandbox-exec", "-f", str(sb_file), "cat", str(control_file)],
            capture_output=True,
            text=True,
            timeout=10
        )
        self.assertNotEqual(inside_res.returncode, 0, "Inside sandbox read of control file must be denied")
        self.assertIn("Operation not permitted", inside_res.stderr)

        # 6. Run relocated app's preflight under the EXACT SAME sandbox
        relocated_binary = relocated_app / "Contents" / "MacOS" / "AgentLensApp"
        preflight_proc = subprocess.run(
            ["sandbox-exec", "-f", str(sb_file), str(relocated_binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertEqual(preflight_proc.returncode, 0, f"Relocated preflight failed: {preflight_proc.stderr}")
        self.assertEqual(
            preflight_proc.stdout.strip(),
            "bundle-preflight: ok registry_count=14 registry_ids="
            "codex opencode grok claude gemini cline hermes aider goose kiro-cli omp agy dsh qodercli"
        )
        self.assertEqual(preflight_proc.stderr.strip(), "")

    def test_03_discriminating_disposable_copy_registry(self):
        # Create disposable copy to prove real loader follows the bundle contents
        relocated_app = self.ensure_relocated_good_app()
        disp_dir = self.packaging_dir / "disposable-custom"
        disp_dir.mkdir(parents=True, exist_ok=True)
        disp_app = disp_dir / self.app_path.name
        if disp_app.exists():
            shutil.rmtree(disp_app)
        shutil.copytree(relocated_app, disp_app, symlinks=False)

        info_plist_path = disp_app / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)
        rel_bundle = plist["AgentLensCoreResourceBundlePath"]
        bundle_dir = disp_app / rel_bundle

        candidate_files = [
            bundle_dir / "Contents" / "Resources" / "DefaultDetectors.json",
            bundle_dir / "DefaultDetectors.json"
        ]
        detector_file = next((f for f in candidate_files if f.is_file()), None)
        if detector_file is None:
            self.fail("DefaultDetectors.json missing from the relocated resource bundle")

        # Write custom valid registry with different IDs and swapped order
        custom_registry = {
            "schemaVersion": 2,
            "detectors": [
                {
                    "id": "opencode",
                    "displayName": "OpenCode",
                    "executableName": "opencode",
                    "extraSearchRoots": ["~/.opencode/bin"],
                    "fixture": {
                        "layout": "singleDirectory",
                        "expectedSource": "standalone"
                    },
                    "category": "aiAgent",
                    "packages": [],
                    "versionQuery": {
                        "arguments": ["--version"],
                        "stream": "stdout",
                        "line": "first"
                    }
                },
                {
                    "id": "codex",
                    "displayName": "Codex",
                    "executableName": "codex",
                    "extraSearchRoots": ["~/.local/bin"],
                    "fixture": {
                        "layout": "npmGlobal",
                        "expectedSource": "npm"
                    },
                    "category": "aiAgent",
                    "packages": [],
                    "versionQuery": {
                        "arguments": ["--version"],
                        "stream": "stdout",
                        "line": "first"
                    }
                }
            ]
        }
        detector_file.write_text(json.dumps(custom_registry, indent=2), encoding="utf-8")

        binary = disp_app / "Contents" / "MacOS" / "AgentLensApp"
        sb_file = self.ensure_sandbox_profile()
        proc = subprocess.run(
            ["sandbox-exec", "-f", str(sb_file), str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertEqual(proc.returncode, 0, f"Preflight on custom registry failed: {proc.stderr}")
        self.assertEqual(
            proc.stdout.strip(),
            "bundle-preflight: ok registry_count=2 registry_ids=opencode codex"
        )
        shutil.rmtree(disp_dir)

    def test_04_missing_resource_and_bundle_cases(self):
        relocated_app = self.ensure_relocated_good_app()
        # Case A: Missing DefaultDetectors.json
        disp_dir_1 = self.packaging_dir / "disp-missing-file"
        disp_dir_1.mkdir(parents=True, exist_ok=True)
        disp_app_1 = disp_dir_1 / self.app_path.name
        if disp_app_1.exists():
            shutil.rmtree(disp_app_1)
        shutil.copytree(relocated_app, disp_app_1, symlinks=False)

        info_plist_path = disp_app_1 / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)
        bundle_dir = disp_app_1 / plist["AgentLensCoreResourceBundlePath"]

        for cand in [bundle_dir / "Contents" / "Resources" / "DefaultDetectors.json", bundle_dir / "DefaultDetectors.json"]:
            if cand.is_file():
                cand.unlink()

        binary = disp_app_1 / "Contents" / "MacOS" / "AgentLensApp"
        proc = subprocess.run(
            [str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc.returncode, 0, "Missing detector file must exit nonzero")
        self.assertGreater(proc.returncode, 0, "Must exit with ordinary code, not terminated by signal/fatalError")
        self.assertIn("bundle-preflight: failed:", proc.stderr)
        self.assertNotIn(str(self.packaging_dir), proc.stderr)
        self.assertNotIn("/Users/", proc.stderr)
        shutil.rmtree(disp_dir_1)

        # Case B: Missing resource bundle directory
        disp_dir_2 = self.packaging_dir / "disp-missing-bundle"
        disp_dir_2.mkdir(parents=True, exist_ok=True)
        disp_app_2 = disp_dir_2 / self.app_path.name
        if disp_app_2.exists():
            shutil.rmtree(disp_app_2)
        shutil.copytree(relocated_app, disp_app_2, symlinks=False)

        info_plist_path = disp_app_2 / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)
        bundle_dir = disp_app_2 / plist["AgentLensCoreResourceBundlePath"]
        if bundle_dir.exists():
            shutil.rmtree(bundle_dir)

        binary = disp_app_2 / "Contents" / "MacOS" / "AgentLensApp"
        proc = subprocess.run(
            [str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc.returncode, 0, "Missing bundle directory must exit nonzero")
        self.assertGreater(proc.returncode, 0, "Must exit with ordinary code, not terminated by signal/fatalError")
        self.assertIn("bundle-preflight: failed:", proc.stderr)
        self.assertNotIn(str(self.packaging_dir), proc.stderr)
        self.assertNotIn("/Users/", proc.stderr)
        shutil.rmtree(disp_dir_2)

    def test_05_invalid_json_and_schema_cases(self):
        relocated_app = self.ensure_relocated_good_app()
        # Case A: Corrupted JSON
        disp_dir_3 = self.packaging_dir / "disp-invalid-json"
        disp_dir_3.mkdir(parents=True, exist_ok=True)
        disp_app_3 = disp_dir_3 / self.app_path.name
        if disp_app_3.exists():
            shutil.rmtree(disp_app_3)
        shutil.copytree(relocated_app, disp_app_3, symlinks=False)

        info_plist_path = disp_app_3 / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)
        bundle_dir = disp_app_3 / plist["AgentLensCoreResourceBundlePath"]
        detector_file = next((f for f in [bundle_dir / "Contents" / "Resources" / "DefaultDetectors.json", bundle_dir / "DefaultDetectors.json"] if f.is_file()), None)
        if detector_file is None:
            self.fail("DefaultDetectors.json missing from the disposable resource bundle")
        detector_file.write_text("{ not json at all", encoding="utf-8")

        binary = disp_app_3 / "Contents" / "MacOS" / "AgentLensApp"
        proc = subprocess.run(
            [str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc.returncode, 0, "Invalid JSON must exit nonzero")
        self.assertGreater(proc.returncode, 0, "Must exit with ordinary code, not signal")
        self.assertIn("bundle-preflight: failed: invalid detector registry data", proc.stderr)
        self.assertNotIn(str(self.packaging_dir), proc.stderr)
        self.assertNotIn("/Users/", proc.stderr)
        shutil.rmtree(disp_dir_3)

        # Case B: Unsupported schema version
        disp_dir_4 = self.packaging_dir / "disp-invalid-schema"
        disp_dir_4.mkdir(parents=True, exist_ok=True)
        disp_app_4 = disp_dir_4 / self.app_path.name
        if disp_app_4.exists():
            shutil.rmtree(disp_app_4)
        shutil.copytree(relocated_app, disp_app_4, symlinks=False)

        info_plist_path = disp_app_4 / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)
        bundle_dir = disp_app_4 / plist["AgentLensCoreResourceBundlePath"]
        detector_file = next((f for f in [bundle_dir / "Contents" / "Resources" / "DefaultDetectors.json", bundle_dir / "DefaultDetectors.json"] if f.is_file()), None)
        if detector_file is None:
            self.fail("DefaultDetectors.json missing from the disposable resource bundle")
        detector_file.write_text(json.dumps({"schemaVersion": 999, "detectors": []}), encoding="utf-8")

        binary = disp_app_4 / "Contents" / "MacOS" / "AgentLensApp"
        proc = subprocess.run(
            [str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc.returncode, 0, "Unsupported schema version must exit nonzero")
        self.assertGreater(proc.returncode, 0, "Must exit with ordinary code, not signal")
        self.assertIn("bundle-preflight: failed: invalid detector registry data", proc.stderr)
        self.assertNotIn(str(self.packaging_dir), proc.stderr)
        self.assertNotIn("/Users/", proc.stderr)
        shutil.rmtree(disp_dir_4)

    def test_06_unsupported_argument_shapes(self):
        binary = self.app_path / "Contents" / "MacOS" / "AgentLensApp"

        # Multi-argument with --bundle-preflight
        proc1 = subprocess.run(
            [str(binary), "--bundle-preflight", "--extra"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc1.returncode, 0)
        self.assertIn("bundle-preflight: failed: unsupported argument vector", proc1.stderr)

        # Unrecognized argument
        proc2 = subprocess.run(
            [str(binary), "--unrecognized"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc2.returncode, 0)
        self.assertIn("bundle-preflight: failed: unsupported argument vector", proc2.stderr)

    def test_07_preserve_original_build_and_relocated_intact(self):
        self.assertTrue(self.app_path.is_dir(), "Original .app must remain intact")
        self.assertTrue(self.swiftpm_dir.is_dir(), "Original swiftpm build directory must remain intact")
        relocated_app = self.packaging_dir / "relocated" / self.app_path.name
        self.assertTrue(relocated_app.is_dir(), "Relocated app must remain intact")

    def test_08_scratch_root_policy_rejection_and_controls(self):
        build_module = load_build_dev_app_module()
        validator = build_module.validate_scratch_root
        home = pathlib.Path.home().resolve()

        # Pure rejection tests: broad roots
        broad_roots = [
            pathlib.Path("/"),
            home,
            pathlib.Path("/private"),
            pathlib.Path("/var"),
            pathlib.Path("/tmp"),
            pathlib.Path("/private/var"),
            pathlib.Path("/private/tmp"),
        ]
        with contextlib.redirect_stderr(io.StringIO()):
            for root_path in broad_roots:
                with self.assertRaises(SystemExit, msg=f"Should reject broad root {root_path}") as cm:
                    validator(root_path, self.repo_root)
                self.assertEqual(cm.exception.code, 1)

            # Pure rejection tests: protected subtrees and descendants
            protected_paths = [
                pathlib.Path("/Applications"),
                pathlib.Path("/Applications/AgentLensProbeDoNotCreate"),
                home / "Library",
                home / "Library" / "Caches" / "AgentLens",
                home / "Applications",
                home / "Applications" / "AgentLensTest",
                home / ".Trash",
                home / ".Trash" / "scratch",
                pathlib.Path("/System"),
                pathlib.Path("/System" / pathlib.Path("Volumes")),
                pathlib.Path("/Library"),
                pathlib.Path("/Library" / pathlib.Path("Caches")),
                pathlib.Path("/usr"),
                pathlib.Path("/usr/local/bin"),
                pathlib.Path("/bin"),
                pathlib.Path("/sbin"),
                pathlib.Path("/etc"),
                pathlib.Path("/etc/dummy"),
                pathlib.Path("/private/etc/dummy"),
                pathlib.Path("/opt"),
                pathlib.Path("/dev"),
                pathlib.Path("/cores"),
                self.repo_root,
                self.repo_root / "build",
                self.repo_root / "scratch",
                self.repo_root.parent,
            ]
            for p in protected_paths:
                with self.assertRaises(SystemExit, msg=f"Should reject protected path {p}") as cm:
                    validator(p, self.repo_root)
                self.assertEqual(cm.exception.code, 1)

            # Positive controls: valid explicit scratch roots must not raise
            valid_controls = [
                self.root,
                home / ".hermes" / "cache" / "scratch" / "test-sub",
                pathlib.Path("/tmp/agentlens-scratch-control-test"),
                pathlib.Path("/private/tmp/agentlens-scratch-control-test"),
                pathlib.Path("/private/var/folders/zz/agentlens-scratch-control"),
            ]
            for p in valid_controls:
                try:
                    validator(p, self.repo_root)
                except SystemExit as e:
                    self.fail(f"Valid scratch root {p} unexpectedly raised SystemExit({e.code})")

    def test_09_metadata_and_decoy_mismatches(self):
        relocated_app = self.ensure_relocated_good_app()
        # Case A: Single-field decoy path mismatch with valid decoy
        disp_dir_a = self.packaging_dir / "disp-decoy-single-field"
        disp_dir_a.mkdir(parents=True, exist_ok=True)
        disp_app_a = disp_dir_a / self.app_path.name
        if disp_app_a.exists():
            shutil.rmtree(disp_app_a)
        shutil.copytree(relocated_app, disp_app_a, symlinks=False)

        info_plist_path = disp_app_a / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)

        # Create valid decoy bundle
        resources_dir = disp_app_a / "Contents" / "Resources"
        decoy_bundle = resources_dir / "decoy.bundle"
        decoy_res = decoy_bundle / "Contents" / "Resources"
        decoy_res.mkdir(parents=True, exist_ok=True)
        valid_detector_data = {
            "schemaVersion": 2,
            "detectors": [
                {
                    "id": "codex",
                    "displayName": "Codex",
                    "executableName": "codex",
                    "extraSearchRoots": [],
                    "category": "aiAgent",
                    "packages": [],
                    "versionQuery": {
                        "arguments": ["--version"],
                        "stream": "stdout",
                        "line": "first"
                    }
                }
            ]
        }
        (decoy_res / "DefaultDetectors.json").write_text(json.dumps(valid_detector_data), encoding="utf-8")

        # Set path to decoy, but leave name intact (single-field mismatch)
        plist["AgentLensCoreResourceBundlePath"] = "Contents/Resources/decoy.bundle"
        with open(info_plist_path, "wb") as fp:
            plistlib.dump(plist, fp, fmt=plistlib.FMT_XML)

        binary = disp_app_a / "Contents" / "MacOS" / "AgentLensApp"
        proc = subprocess.run(
            [str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc.returncode, 0, "Single-field path mismatch must exit nonzero")
        self.assertGreater(proc.returncode, 0, "Must exit with ordinary code")
        self.assertIn("bundle-preflight: failed: resource bundle path and name inconsistent", proc.stderr)
        self.assertNotIn("/Users/", proc.stderr)
        shutil.rmtree(disp_dir_a)

        # Case B: Referenced invalid schema fixture in decoy bundle (P2 parent probe fixture)
        disp_dir_b = self.packaging_dir / "disp-decoy-invalid-schema"
        disp_dir_b.mkdir(parents=True, exist_ok=True)
        disp_app_b = disp_dir_b / self.app_path.name
        if disp_app_b.exists():
            shutil.rmtree(disp_app_b)
        shutil.copytree(relocated_app, disp_app_b, symlinks=False)

        info_plist_path = disp_app_b / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)

        resources_dir = disp_app_b / "Contents" / "Resources"
        probe_bundle = resources_dir / "metadata-probe.bundle"
        probe_res = probe_bundle / "Contents" / "Resources"
        probe_res.mkdir(parents=True, exist_ok=True)
        invalid_schema_data = {"schemaVersion": 999, "detectors": []}
        (probe_res / "DefaultDetectors.json").write_text(json.dumps(invalid_schema_data), encoding="utf-8")

        # Set both name and path to decoy bundle
        plist["AgentLensCoreResourceBundleName"] = "metadata-probe"
        plist["AgentLensCoreResourceBundlePath"] = "Contents/Resources/metadata-probe.bundle"
        with open(info_plist_path, "wb") as fp:
            plistlib.dump(plist, fp, fmt=plistlib.FMT_XML)

        binary = disp_app_b / "Contents" / "MacOS" / "AgentLensApp"
        proc = subprocess.run(
            [str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc.returncode, 0, "Referenced invalid schema must exit nonzero")
        self.assertGreater(proc.returncode, 0, "Must exit with ordinary code")
        self.assertIn("bundle-preflight: failed: invalid detector registry data", proc.stderr)
        self.assertNotIn("/Users/", proc.stderr)
        shutil.rmtree(disp_dir_b)

        # Case C: Decoy exists with valid schema, both name and path set to decoy, but original bundle retained
        disp_dir_c = self.packaging_dir / "disp-decoy-definition-mismatch"
        disp_dir_c.mkdir(parents=True, exist_ok=True)
        disp_app_c = disp_dir_c / self.app_path.name
        if disp_app_c.exists():
            shutil.rmtree(disp_app_c)
        shutil.copytree(relocated_app, disp_app_c, symlinks=False)

        info_plist_path = disp_app_c / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)

        resources_dir = disp_app_c / "Contents" / "Resources"
        mismatch_bundle = resources_dir / "mismatch.bundle"
        mismatch_res = mismatch_bundle / "Contents" / "Resources"
        mismatch_res.mkdir(parents=True, exist_ok=True)
        mismatch_data = {
            "schemaVersion": 2,
            "detectors": [
                {
                    "id": "single-decoy",
                    "displayName": "Decoy",
                    "executableName": "decoy",
                    "extraSearchRoots": [],
                    "category": "aiAgent",
                    "packages": [],
                    "versionQuery": {
                        "arguments": ["--version"],
                        "stream": "stdout",
                        "line": "first"
                    }
                }
            ]
        }
        (mismatch_res / "DefaultDetectors.json").write_text(json.dumps(mismatch_data), encoding="utf-8")

        plist["AgentLensCoreResourceBundleName"] = "mismatch"
        plist["AgentLensCoreResourceBundlePath"] = "Contents/Resources/mismatch.bundle"
        with open(info_plist_path, "wb") as fp:
            plistlib.dump(plist, fp, fmt=plistlib.FMT_XML)

        binary = disp_app_c / "Contents" / "MacOS" / "AgentLensApp"
        proc = subprocess.run(
            [str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc.returncode, 0, "Guarded vs loaded definition mismatch must exit nonzero")
        self.assertGreater(proc.returncode, 0, "Must exit with ordinary code")
        self.assertIn("bundle-preflight: failed: loaded registry mismatch with guarded bundle", proc.stderr)
        self.assertNotIn("/Users/", proc.stderr)
        shutil.rmtree(disp_dir_c)

        # Case D: Actual expected Core bundle absent while a decoy exists and path points to it
        disp_dir_d = self.packaging_dir / "disp-expected-bundle-absent"
        disp_dir_d.mkdir(parents=True, exist_ok=True)
        disp_app_d = disp_dir_d / self.app_path.name
        if disp_app_d.exists():
            shutil.rmtree(disp_app_d)
        shutil.copytree(relocated_app, disp_app_d, symlinks=False)

        info_plist_path = disp_app_d / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)

        # Remove the actual expected bundle
        expected_rel = plist["AgentLensCoreResourceBundlePath"]
        expected_dir = disp_app_d / expected_rel
        if expected_dir.exists():
            shutil.rmtree(expected_dir)

        # Create decoy bundle
        resources_dir = disp_app_d / "Contents" / "Resources"
        decoy_bundle_d = resources_dir / "decoy-d.bundle"
        decoy_res_d = decoy_bundle_d / "Contents" / "Resources"
        decoy_res_d.mkdir(parents=True, exist_ok=True)
        (decoy_res_d / "DefaultDetectors.json").write_text(json.dumps(valid_detector_data), encoding="utf-8")

        # Point path to decoy, while name still specifies expected bundle
        plist["AgentLensCoreResourceBundlePath"] = "Contents/Resources/decoy-d.bundle"
        with open(info_plist_path, "wb") as fp:
            plistlib.dump(plist, fp, fmt=plistlib.FMT_XML)

        binary = disp_app_d / "Contents" / "MacOS" / "AgentLensApp"
        proc = subprocess.run(
            [str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc.returncode, 0, "Absent expected bundle must exit nonzero")
        self.assertGreater(proc.returncode, 0, "Must exit with ordinary code, not fatalError crash")
        self.assertIn("bundle-preflight: failed:", proc.stderr)
        self.assertNotIn("/Users/", proc.stderr)
        shutil.rmtree(disp_dir_d)

        # Case E: Missing generated name metadata
        disp_dir_e = self.packaging_dir / "disp-missing-name-metadata"
        disp_dir_e.mkdir(parents=True, exist_ok=True)
        disp_app_e = disp_dir_e / self.app_path.name
        if disp_app_e.exists():
            shutil.rmtree(disp_app_e)
        shutil.copytree(relocated_app, disp_app_e, symlinks=False)

        info_plist_path = disp_app_e / "Contents" / "Info.plist"
        with open(info_plist_path, "rb") as fp:
            plist = plistlib.load(fp)
        plist.pop("AgentLensCoreResourceBundleName", None)
        with open(info_plist_path, "wb") as fp:
            plistlib.dump(plist, fp, fmt=plistlib.FMT_XML)

        binary = disp_app_e / "Contents" / "MacOS" / "AgentLensApp"
        proc = subprocess.run(
            [str(binary), "--bundle-preflight"],
            env=self.clean_env,
            capture_output=True,
            text=True,
            timeout=15
        )
        self.assertNotEqual(proc.returncode, 0, "Missing name metadata must exit nonzero")
        self.assertGreater(proc.returncode, 0, "Must exit with ordinary code")
        self.assertIn("bundle-preflight: failed: missing AgentLensCoreResourceBundleName in Info.plist", proc.stderr)
        self.assertNotIn("/Users/", proc.stderr)
        shutil.rmtree(disp_dir_e)

        # Case F: Debug override environment present
        binary = self.app_path / "Contents" / "MacOS" / "AgentLensApp"
        for env_var in ["PACKAGE_RESOURCE_BUNDLE_PATH", "PACKAGE_RESOURCE_BUNDLE_URL"]:
            override_env = dict(self.clean_env)
            override_env[env_var] = "/tmp/fake-override-path"
            proc = subprocess.run(
                [str(binary), "--bundle-preflight"],
                env=override_env,
                capture_output=True,
                text=True,
                timeout=15
            )
            self.assertNotEqual(proc.returncode, 0, f"Override env {env_var} must exit nonzero")
            self.assertGreater(proc.returncode, 0, "Must exit with ordinary code")
            self.assertIn("bundle-preflight: failed: resource override environment present", proc.stderr)
            self.assertNotIn("/tmp/fake-override-path", proc.stderr)
            self.assertNotIn("/Users/", proc.stderr)

    def test_10_python_catalogue_declarations_and_grant_boundary(self):
        """The packaged catalogue carries M14-E's Python declarations and exactly M14-H's uv grants."""
        bundle_name = None
        with open(self.app_path / "Contents" / "Info.plist", "rb") as fp:
            bundle_name = plistlib.load(fp).get("AgentLensCoreResourceBundleName")
        self.assertTrue(bundle_name, "Missing AgentLensCoreResourceBundleName")
        bundled = self.app_path / "Contents" / "Resources" / f"{bundle_name}.bundle"
        detector_file = None
        for candidate in [
            bundled / "Contents" / "Resources" / "DefaultDetectors.json",
            bundled / "DefaultDetectors.json",
        ]:
            if candidate.is_file():
                detector_file = candidate
                break
        if detector_file is None:
            self.fail("DefaultDetectors.json missing from packaged resource bundle")
        with open(detector_file, "r", encoding="utf-8") as fp:
            data = json.load(fp)
        self.assertEqual(data.get("schemaVersion"), 2)
        detectors = {entry["id"]: entry for entry in data.get("detectors", [])}
        self.assertEqual(len(detectors), 14)

        expected_packages = {
            "aider": [
                {"manager": "homebrewFormula", "name": "aider"},
                {"manager": "uvTool", "name": "aider-chat"},
                {"manager": "pip", "name": "aider-chat"},
            ],
            "hermes": [
                {"manager": "homebrewFormula", "name": "hermes-agent"},
                {"manager": "uvTool", "name": "hermes-agent"},
                {"manager": "pip", "name": "hermes-agent"},
            ],
        }
        expected_grants = [
            "homebrewFormulaUpdate", "homebrewFormulaUninstall",
            "uvToolUpdate", "uvToolUninstall",
        ]
        for tool_id, packages in expected_packages.items():
            entry = detectors[tool_id]
            self.assertEqual(entry["packages"], packages, f"{tool_id} Python declarations changed")
            self.assertEqual(entry["extraSearchRoots"], ["~/.local/bin"],
                             f"{tool_id} must keep the deterministic user-bin search root")
            self.assertEqual(entry["acceptedOperations"], expected_grants,
                             f"{tool_id} must carry the four accepted Homebrew and uv grants")

        for tool_id, entry in detectors.items():
            grants = entry.get("acceptedOperations", [])
            self.assertNotIn("pipUpdate", grants, f"{tool_id} must not declare a pip mutation")
            self.assertNotIn("pipUninstall", grants, f"{tool_id} must not declare a pip mutation")
            if tool_id not in expected_packages:
                self.assertNotIn("uvToolUpdate", grants,
                                 f"{tool_id} must not carry a uv update grant")
                self.assertNotIn("uvToolUninstall", grants,
                                 f"{tool_id} must not carry a uv uninstall grant")

        for tool_id in ["goose", "dsh", "agy"]:
            managers = [pkg["manager"] for pkg in detectors[tool_id].get("packages", [])]
            self.assertNotIn("uvTool", managers, f"{tool_id} must not declare a uv package")
            self.assertNotIn("pip", managers, f"{tool_id} must not declare a pip package")

        # Unrelated IDs are untouched: the pre-existing npm and Homebrew grants stay exactly as
        # they were, so the four new uv grants cannot have been applied by widening another row.
        self.assertEqual(detectors["codex"]["acceptedOperations"],
                         ["npmUpdate", "npmUninstall"])
        for tool_id in ["goose", "kiro-cli"]:
            self.assertNotIn("uvToolUpdate", detectors[tool_id].get("acceptedOperations", []))
            self.assertNotIn("uvToolUninstall", detectors[tool_id].get("acceptedOperations", []))

    # M17 — the bundled CLI

    def isolation_parent(self) -> pathlib.Path:
        """The parent for a disposable isolation root: never inside the invoking home.

        `assert_isolated_fixture_scan` bans the real home path from stdout unconditionally, and on
        the hosted runner the packaging directory (a derived-data path) is itself under that home,
        so a fixture directory created there would print the banned prefix as soon as a fixture
        tool is found. `/private/tmp` is the literal, unlinked system scratch root on macOS:
        outside every user home, so a fixture path is reported in exactly one form.
        """
        home = pathlib.Path.home().resolve()
        packaging = self.packaging_dir.resolve()
        if packaging == home or home in packaging.parents:
            return pathlib.Path("/private/tmp")
        return self.packaging_dir

    def make_cli_isolation(self, name: str = "cli-isolation", deny_build_tree: bool = True) -> dict:
        """A fresh disposable cwd, home, zsh AND bash startup configuration, fixture-only PATH.

        Every path contains a space so symlink and relocation handling cannot rely on a
        space-free layout. `CFFIXED_USER_HOME` is set because Foundation's `NSHomeDirectory()`
        (used to expand declared `~` search roots) honours it, which keeps the real user home out
        of the scan. No real user directory, shell profile or manager is consulted or written.

        The startup configuration covers both shell families the production resolver can observe:
        MEASURED on the hosted runner, its password database selects `/bin/bash`, so a
        `.zshrc`-only fixture kept the real login-shell PATH and no fixture tool was reachable.
        `.zprofile`, `.zshrc` and `.bash_profile` therefore carry one identical POSIX payload, and
        `test_12` reads the exported PATH back out of both shells.

        Each call gets its own unique `TemporaryDirectory`, removed by exactly one owner at
        teardown, so a repeated name can never alias another run's fixtures. That directory is
        created outside the invoking home whenever the packaging directory is under it — see
        `isolation_parent`.

        `deny_build_tree=False` writes an allow-everything profile. That variant proves the
        packaged CLI needs no inaccessibility to fail closed: with every build product readable
        and a debug resource override naming one of them, a damaged app payload must still be a
        clean refusal, so no build-tree registry can stand in for the packaged one.
        """
        # A unique directory per call, with a leading-space-free name plus a guaranteed space in
        # the prefix, so every fixture path below contains one.
        temporary = tempfile.TemporaryDirectory(
            prefix=f"{name} ", dir=str(self.isolation_parent())
        )
        self.addCleanup(temporary.cleanup)
        iso = pathlib.Path(temporary.name)
        paths = {
            "home": iso / "disposable home",
            "cwd": iso / "disposable cwd",
            "bin": iso / "fixture bin",
            "links": iso / "external links",
            "tmp": iso / "disposable tmp",
        }
        for directory in paths.values():
            directory.mkdir(parents=True)

        # The login-shell capture runs `env -0`, so `env` must be reachable from the fixture PATH.
        # A symlink to the system binary keeps the directory fixture-only without copying it.
        (paths["bin"] / "env").symlink_to("/usr/bin/env")
        # One deterministic fixture tool, so a found PATH entry proves the fixture PATH was used.
        fixture_codex = paths["bin"] / "codex"
        fixture_codex.write_text("#!/bin/sh\nprintf 'codex 9.9.9\\n'\n", encoding="utf-8")
        fixture_codex.chmod(0o755)

        # zsh reads .zprofile (login) and .zshrc (interactive) from the disposable HOME; a login
        # bash reads .bash_profile. One identical POSIX payload sets PATH to the fixture directory
        # ALONE — after /etc/zprofile's path_helper and after any /etc/profile path setup — so
        # neither shell keeps or appends the real login-shell PATH. `shlex.quote` keeps the
        # space-containing fixture path a single safely quoted word.
        payload = f'export PATH={shlex.quote(str(paths["bin"]))}\n'
        for profile in [".zprofile", ".zshrc", ".bash_profile"]:
            (paths["home"] / profile).write_text(payload, encoding="utf-8")

        # The relocation must be readable with the build tree and the repository denied, so
        # neither the SwiftPM products nor any source copy can stand in for the packaged payload.
        denials = ""
        if deny_build_tree:
            denials = (
                f'(deny file-read* (subpath "{self.swiftpm_dir.resolve()}"))\n'
                f'(deny file-read* (subpath "{self.repo_root.resolve()}"))\n'
            )
        sandbox_profile = iso / "deny-build-tree.sb"
        sandbox_profile.write_text(
            "(version 1)\n(allow default)\n" + denials,
            encoding="utf-8",
        )

        paths["sandbox"] = sandbox_profile
        return paths

    def cli_environment(self, iso: dict) -> dict:
        """An explicit, minimal environment: no inherited PATH, home or shell override."""
        return {
            "HOME": str(iso["home"]),
            "ZDOTDIR": str(iso["home"]),
            "CFFIXED_USER_HOME": str(iso["home"]),
            "TMPDIR": str(iso["tmp"]),
            "PATH": "/usr/bin:/bin",
            "LANG": "en_US.UTF-8",
        }

    def run_isolated_cli(
        self,
        executable: pathlib.Path,
        iso: dict,
        arguments: list,
        timeout: int = 60,
        extra_environment=None,
    ):
        """Run the packaged CLI with the isolation profile, disposable cwd/home and fixture PATH."""
        environment = self.cli_environment(iso)
        environment.update(extra_environment or {})
        return subprocess.run(
            ["sandbox-exec", "-f", str(iso["sandbox"]), str(executable)] + list(arguments),
            cwd=str(iso["cwd"]),
            env=environment,
            capture_output=True,
            text=True,
            timeout=timeout,
        )

    def cli_relocated_copy(self, name: str) -> pathlib.Path:
        """A fresh copy of the built app under a path with spaces, never a move."""
        destination_dir = self.packaging_dir / "relocated cli apps"
        destination_dir.mkdir(parents=True, exist_ok=True)
        destination = destination_dir / f"{name}.app"
        if destination.exists():
            shutil.rmtree(destination)
        shutil.copytree(self.app_path, destination, symlinks=False)
        return destination

    def cli_app_metadata(self, app: pathlib.Path) -> dict:
        with open(app / "Contents" / "Info.plist", "rb") as fp:
            return plistlib.load(fp)

    def write_cli_app_metadata(self, app: pathlib.Path, metadata: dict) -> None:
        with open(app / "Contents" / "Info.plist", "wb") as fp:
            plistlib.dump(metadata, fp, fmt=plistlib.FMT_XML)

    def cli_app_and_bundle(self, name: str):
        """A fresh relocated copy of the built app plus the resource bundle it declares."""
        app = self.cli_relocated_copy(name)
        return app, app / self.cli_app_metadata(app)["AgentLensCoreResourceBundlePath"]

    def cli_link(self, iso: dict, name: str, target: pathlib.Path) -> pathlib.Path:
        """An external symlink to a packaged CLI, in a path that contains a space."""
        link = iso["links"] / name
        if link.is_symlink() or link.exists():
            link.unlink()
        link.symlink_to(target)
        self.assertTrue(os.path.islink(link))
        return link

    def cli_renamed_copy(self, name: str, bundle_filename: str) -> pathlib.Path:
        """A fresh relocated copy of the built app under an explicit bundle filename."""
        copy = self.cli_relocated_copy(name)
        renamed = copy.with_name(bundle_filename)
        if renamed.exists():
            shutil.rmtree(renamed)
        copy.rename(renamed)
        self.assertTrue(renamed.is_dir())
        return renamed

    def built_core_bundle(self) -> pathlib.Path:
        """The real SwiftPM build product bundle of this scratch tree (for override probes)."""
        bundle_name = self.cli_app_metadata(self.app_path)["AgentLensCoreResourceBundleName"] + ".bundle"
        found = [p for p in self.swiftpm_dir.rglob(bundle_name) if p.is_dir()]
        self.assertEqual(len(found), 1, f"expected exactly one built {bundle_name}, found {found}")
        return found[0]

    def debug_override_values(self, built_bundle: pathlib.Path) -> list:
        """The two debug override values that genuinely reproduce masking.

        The Swift Build generated accessor reads BOTH variables as a DIRECTORY and appends
        `<package>_<target>.bundle` to it, so the reproducing value is the build products
        directory the bundle lives in. A bundle path or a file URI silently misses the override
        (the accessor's own candidates then answer), so it cannot show whether a packaged CLI
        ignored the override or honoured it. The value is verified against that same rule here, so
        an ineffective value fails loudly instead of passing vacuously.
        """
        directory = built_bundle.parent
        value = str(directory)
        bundle_name = built_bundle.name
        self.assertTrue(
            (pathlib.Path(value) / bundle_name).is_dir(),
            "The override value must be the directory the accessor appends the bundle name to",
        )
        # Both variables take the same directory path: the accessor treats either one identically.
        return [
            ("PACKAGE_RESOURCE_BUNDLE_PATH", value),
            ("PACKAGE_RESOURCE_BUNDLE_URL", value),
        ]

    def debug_override_branch_is_compiled_in(self, cli: pathlib.Path) -> bool:
        """Whether this built product carries the Swift Build debug resource-override branch.

        The generated accessor compiles its `PACKAGE_RESOURCE_BUNDLE_*` lookup only under DEBUG, so
        the compiled binary — not an assumption about the configuration — is the authority. That
        keeps "an override turns an unbundled control into 14 entries" a real observation in a
        debug build, and absent rather than vacuously asserted in a release build where the branch
        does not exist.
        """
        inspected = subprocess.run(
            ["strings", "-a", str(cli)], capture_output=True, text=True, timeout=120
        )
        self.assertEqual(inspected.returncode, 0, f"strings failed on {cli}: {inspected.stderr}")
        return "PACKAGE_RESOURCE_BUNDLE_PATH" in inspected.stdout

    def assert_build_tree_denial_is_real(self, iso: dict) -> None:
        """Prove the profile realizes a denial before trusting it as evidence."""
        control_files = list(self.swiftpm_dir.rglob("DefaultDetectors.json"))
        self.assertTrue(control_files, "No build-tree control file found in swiftpm")
        control_file = control_files[0]
        outside = subprocess.run(["cat", str(control_file)], capture_output=True, text=True, timeout=10)
        self.assertEqual(outside.returncode, 0, "Outside sandbox read of the control file must succeed")
        inside = subprocess.run(
            ["sandbox-exec", "-f", str(iso["sandbox"]), "cat", str(control_file)],
            capture_output=True, text=True, timeout=10
        )
        self.assertNotEqual(inside.returncode, 0, "Inside sandbox read of the build tree must be denied")
        self.assertIn("Operation not permitted", inside.stderr)
        repo_inside = subprocess.run(
            ["sandbox-exec", "-f", str(iso["sandbox"]), "cat", str(self.repo_root / "Package.swift")],
            capture_output=True, text=True, timeout=10
        )
        self.assertNotEqual(repo_inside.returncode, 0, "Inside sandbox read of the repository must be denied")

    def assert_clean_cli_refusal(self, proc, expected_fragment: str, context: str = "") -> None:
        """A refused packaged run: ordinary exit 1, a named defect and nothing else.

        The diagnostic must be path-free (no absolute path at all), so a relocation, a temp root
        or a home directory can never leak into an operator-visible message; no detector table
        may be printed; and the process must not die by signal — a generated resource accessor's
        `fatalError` (SIGTRAP) or any `Fatal error` line is a failure, not a refusal.
        """
        self.assertEqual(proc.returncode, 1, f"{context}: must exit exactly 1, not signal/other: {proc.stderr}")
        self.assertEqual(proc.stdout.strip(), "", f"{context}: no detector table may be printed")
        self.assertIn(expected_fragment, proc.stderr, f"{context}: diagnostic must name the defect")
        self.assertNotIn("/", proc.stderr, f"{context}: the diagnostic must be path-free")
        self.assertNotIn("Fatal error", proc.stderr, f"{context}: no fatalError text may appear")

    def assert_isolated_fixture_scan(self, stdout: str, iso: dict, count: int) -> None:
        """Assertions shared by the direct and symlinked runs of the real CLI."""
        self.assertRegex(stdout, rf"AI AGENTS\s+{count}\b")
        self.assertNotIn("WARNING: The login shell could not be captured", stdout,
                         "The fixture login shell must be captured, not the fallback PATH")
        self.assertIn(f'PATH entry "{iso["bin"]}"', stdout,
                      "The fixture-only PATH must be the authoritative discovered PATH")
        self.assertIn("9.9.9", stdout, "The fixture tool version must come from the fixture PATH")
        self.assertIn("offline mode was requested", stdout, "The scan must run offline")
        self.assertNotIn(str(pathlib.Path.home()), stdout,
                         "The real user home must not appear in an isolated scan")

    def test_11_packaged_cli_is_regular_executable_from_the_built_product(self):
        macos_dir = self.app_path / "Contents" / "MacOS"
        app_executable = macos_dir / "AgentLensApp"
        cli = macos_dir / "agent-lens"

        self.assertTrue(app_executable.is_file(), f"App executable missing at {app_executable}")
        self.assertTrue(cli.is_file(), f"Bundled CLI missing at {cli}")
        self.assertFalse(cli.is_symlink(), "The bundled CLI must be a regular file, not a symlink")
        self.assertTrue(os.access(cli, os.X_OK), "The bundled CLI must be executable")
        self.assertGreater(cli.stat().st_size, 0, "The bundled CLI must not be empty")

        # Same product bytes as the real build of the SAME configuration and scratch tree.
        # The product is the exact sibling of the unique built Core resource bundle. A build that
        # keeps SwiftPM's default Darwin debug information also emits
        # `agent-lens.dSYM/Contents/Resources/DWARF/agent-lens`, so a recursive match by name could
        # find two candidates and compare against the symbol file; the sibling keeps it literal.
        built_cli = self.built_core_bundle().parent / "agent-lens"
        self.assertTrue(built_cli.is_file(), f"Built CLI product missing at {built_cli}")
        self.assertFalse(built_cli.is_symlink(),
                         "The built CLI product must be a regular file, not a symlink")
        self.assertTrue(os.access(built_cli, os.X_OK), "The built CLI product must be executable")
        self.assertEqual(cli.read_bytes(), built_cli.read_bytes(),
                         "The packaged CLI must be the built agent-lens product, byte for byte")

        # Main executable and metadata layout are unchanged by the second product.
        with open(self.app_path / "Contents" / "Info.plist", "rb") as fp:
            plist = plistlib.load(fp)
        self.assertEqual(plist.get("CFBundleExecutable"), "AgentLensApp")
        self.assertEqual(plist.get("CFBundleIdentifier"), "com.agentlens.AgentLensApp")
        self.assertIsNotNone(plist.get("AgentLensCoreResourceBundleName"))
        self.assertIsNotNone(plist.get("AgentLensCoreResourceBundlePath"))
        self.assertTrue(registry_file_in_app(self.app_path).is_file())

    def test_12_cli_reads_relocated_registry_directly_under_build_tree_denial(self):
        iso = self.make_cli_isolation()

        # Prove the denial is real before trusting it as evidence: the same build-tree file is
        # readable outside the profile and refused inside it.
        self.assert_build_tree_denial_is_real(iso)

        # Control: the fixture HOME must CLOSE the PATH for both shell families the production
        # resolver can select. The hosted runner's password database selects `/bin/bash`, where a
        # `.zshrc`-only fixture left the real login-shell PATH in place and no fixture tool was
        # reachable. Each shell is invoked directly (no `$SHELL` override) as a login + interactive
        # shell with the fixture HOME/ZDOTDIR/cwd under the same profile, and must report EXACTLY
        # the fixture bin directory: a prefix match would accept the closed fixture PATH with an
        # inherited suffix appended, which is the defect this control exists to catch.
        for shell in ("/bin/bash", "/bin/zsh"):
            probe = subprocess.run(
                ["sandbox-exec", "-f", str(iso["sandbox"]), shell, "-l", "-i", "+m", "-c",
                 'printf "%s\\n" "$PATH"'],
                cwd=str(iso["cwd"]),
                env=self.cli_environment(iso),
                capture_output=True,
                text=True,
                timeout=60,
            )
            self.assertEqual(
                probe.returncode, 0,
                f"{shell} login+interactive fixture shell failed: {probe.stderr}",
            )
            self.assertEqual(
                probe.stdout, f'{iso["bin"]}\n',
                f"{shell} must export exactly the closed fixture PATH, never an inherited "
                f"login-shell PATH: {probe.stdout!r}",
            )

        relocated = self.cli_relocated_copy("Agent Lens Packaged Copy")
        self.assertIn(" ", str(relocated), "The relocated app path must contain a space")
        proc = self.run_isolated_cli(relocated / "Contents" / "MacOS" / "agent-lens", iso, ["scan", "--offline"])
        self.assertEqual(proc.returncode, 0, f"Relocated CLI scan failed: {proc.stderr}")
        self.assertEqual(proc.stderr.strip(), "", f"Relocated CLI scan wrote to stderr: {proc.stderr}")
        self.assert_isolated_fixture_scan(proc.stdout, iso, 14)
        self.assertIn("Grok CLI", proc.stdout)

    def test_13_cli_reads_relocated_registry_through_external_symlink(self):
        iso = self.make_cli_isolation()
        relocated = self.cli_relocated_copy("Agent Lens Symlink Target")
        link = iso["links"] / "agent lens"
        if link.is_symlink() or link.exists():
            link.unlink()
        link.symlink_to(relocated / "Contents" / "MacOS" / "agent-lens")
        self.assertTrue(os.path.islink(link))
        self.assertIn(" ", str(link), "The external symlink path must contain a space")

        proc = self.run_isolated_cli(link, iso, ["scan", "--offline"])
        self.assertEqual(proc.returncode, 0, f"Symlinked CLI scan failed: {proc.stderr}")
        self.assertEqual(proc.stderr.strip(), "", f"Symlinked CLI scan wrote to stderr: {proc.stderr}")
        self.assert_isolated_fixture_scan(proc.stdout, iso, 14)

        # Discriminating change: only the RELOCATED app's payload is rewritten. The symlinked
        # CLI must follow the relocation — the original build and the denied build tree are
        # unreachable, so a 14 -> 2 change can only come from the relocated bundle.
        registry_file_in_app(relocated).write_text(
            json.dumps(custom_two_detector_registry(), indent=2), encoding="utf-8"
        )
        discriminating = self.run_isolated_cli(link, iso, ["scan", "--offline"])
        self.assertEqual(discriminating.returncode, 0, f"Discriminating scan failed: {discriminating.stderr}")
        self.assertRegex(discriminating.stdout, r"AI AGENTS\s+2\b")
        self.assertIn("Codex", discriminating.stdout)
        self.assertIn("OpenCode", discriminating.stdout)
        self.assertNotIn("Grok CLI", discriminating.stdout,
                         "The relocated payload is authoritative; no build-tree registry may be read")

        # The untouched original build still reports its own packaged registry.
        original = self.run_isolated_cli(self.app_path / "Contents" / "MacOS" / "agent-lens", iso,
                                         ["scan", "--offline"])
        self.assertEqual(original.returncode, 0, f"Original CLI scan failed: {original.stderr}")
        self.assertRegex(original.stdout, r"AI AGENTS\s+14\b")

    def test_14_packaged_cli_refuses_damaged_payload_directly_and_through_a_link(self):
        """M17-A: every damaged-payload refusal is a clean exit 1, direct and symlinked.

        The matrix runs twice: once with the build tree and repository denied, and once with
        everything readable. The accessible run is the discriminating one — no refusal may rely
        on the build tree being unreachable, so no build-tree registry can stand in for the
        packaged payload, and no debug override can turn a failure into a 14-entry scan.
        """
        situations = {
            "missing registry file": (
                lambda app, bundle: registry_file_in_app(app).unlink(),
                "registry file is missing",
            ),
            "damaged registry file": (
                lambda app, bundle: registry_file_in_app(app).write_text(
                    "{ not json at all", encoding="utf-8"
                ),
                "invalid JSON",
            ),
            "missing resource bundle": (
                lambda app, bundle: shutil.rmtree(bundle),
                "declared resource bundle is missing",
            ),
        }

        for profile_label, deny_build_tree in (("denied build tree", True),
                                               ("accessible build tree", False)):
            iso = self.make_cli_isolation(
                name="cli-isolation", deny_build_tree=deny_build_tree
            )
            if deny_build_tree:
                self.assert_build_tree_denial_is_real(iso)
            else:
                # The mirror image of the denial proof: the same build-tree control file IS
                # readable here, so a fallback to it would have succeeded.
                control_files = list(self.swiftpm_dir.rglob("DefaultDetectors.json"))
                self.assertTrue(control_files, "No build-tree control file found in swiftpm")
                reachable = subprocess.run(
                    ["sandbox-exec", "-f", str(iso["sandbox"]), "cat", str(control_files[0])],
                    capture_output=True, text=True, timeout=10
                )
                self.assertEqual(reachable.returncode, 0,
                                 "The accessible profile must leave the build tree readable")

            for index, (case, (mutate, fragment)) in enumerate(situations.items()):
                app, bundle = self.cli_app_and_bundle(f"{profile_label} {case}")
                mutate(app, bundle)
                direct = app / "Contents" / "MacOS" / "agent-lens"

                proc = self.run_isolated_cli(direct, iso, ["scan", "--offline"])
                self.assert_clean_cli_refusal(
                    proc, fragment, f"{profile_label}: {case} (direct invocation)"
                )

                link = self.cli_link(iso, f"{index} {case}", direct)
                linked = self.run_isolated_cli(link, iso, ["scan", "--offline"])
                self.assert_clean_cli_refusal(
                    linked, fragment, f"{profile_label}: {case} (external symlink)"
                )
                # The link location is not provenance: both runs refuse in the same words.
                self.assertEqual(proc.stderr, linked.stderr,
                                 f"{case}: a link must not change the diagnostic")

    def test_15_packaged_cli_ignores_debug_overrides_and_refuses_broken_metadata(self):
        """M17-A: no override and no malformed app metadata can reach a bundled fallback.

        Accessible build tree on purpose, and each override names the REAL build products
        directory, so a packaged CLI that consulted the generated accessor would load the 14
        build-tree detectors. The relocated app carries a DISTINCT two-entry payload instead, so
        "ignored the override" and "masked by the override" are different observations rather
        than the same 14 either way. Every override is exercised directly and through an
        external link, because the link is what made `Bundle.main` point away from the app.
        """
        iso = self.make_cli_isolation(name="cli-isolation-overrides", deny_build_tree=False)
        built_bundle = self.built_core_bundle()
        self.assertTrue(built_bundle.is_dir(), "The override target must be a real build product")
        self.assertTrue(
            (built_bundle / "Contents" / "Resources" / "DefaultDetectors.json").is_file()
            or (built_bundle / "DefaultDetectors.json").is_file(),
            "The build product must itself carry a readable registry",
        )
        overrides = self.debug_override_values(built_bundle)

        # Control: the same variable and value DO change the outcome for a process that consults
        # the accessor, which is what makes "the packaged CLI read its own payload instead" a real
        # observation. An unbundled copy of the product (outside every `.app`) keeps the historical
        # `Bundle.module` path by design, so it is given its OWN adjacent two-entry bundle: it reads
        # exactly those two entries unaided, and fourteen only where the debug override branch is
        # compiled in. The adjacent bundle is also what keeps an unbundled run from trapping in the
        # generated accessor's `fatalError` in a build that has no override branch.
        control_dir = self.packaging_dir / "override control"
        if control_dir.exists():
            shutil.rmtree(control_dir)
        control_dir.mkdir(parents=True)
        control_cli = control_dir / "agent-lens"
        shutil.copy2(self.app_path / "Contents" / "MacOS" / "agent-lens", control_cli)
        control_cli.chmod(0o755)
        adjacent_bundle = control_dir / built_bundle.name
        shutil.copytree(built_bundle, adjacent_bundle, symlinks=False)
        registry_file_in_bundle(adjacent_bundle).write_text(
            json.dumps(custom_two_detector_registry(), indent=2), encoding="utf-8"
        )

        control = self.run_isolated_cli(control_cli, iso, ["scan", "--offline"])
        self.assertEqual(control.returncode, 0, f"unbundled control failed: {control.stderr}")
        self.assertRegex(control.stdout, r"AI AGENTS\s+2\b",
                         "the unbundled control must read its own adjacent resource bundle")
        self.assertNotIn("Grok CLI", control.stdout)

        overrides_are_compiled_in = self.debug_override_branch_is_compiled_in(control_cli)
        for variable, value in overrides:
            control = self.run_isolated_cli(
                control_cli, iso, ["scan", "--offline"], extra_environment={variable: value}
            )
            self.assertEqual(control.returncode, 0,
                             f"override control {variable} failed: {control.stderr}")
            if overrides_are_compiled_in:
                self.assertRegex(control.stdout, r"AI AGENTS\s+14\b",
                                 f"override {variable} must be effective for an unbundled CLI")
                self.assertIn("Grok CLI", control.stdout)
            else:
                self.assertRegex(control.stdout, r"AI AGENTS\s+2\b",
                                 f"override {variable} must be compiled out of this build")

        # Healthy payload: the app's own two entries must be what the scan reports.
        healthy, healthy_bundle = self.cli_app_and_bundle("Agent Lens Override Probe")
        registry_file_in_app(healthy).write_text(
            json.dumps(custom_two_detector_registry(), indent=2), encoding="utf-8"
        )
        healthy_cli = healthy / "Contents" / "MacOS" / "agent-lens"
        healthy_link = self.cli_link(iso, "override probe link", healthy_cli)
        for variable, value in overrides:
            for label, executable in (("direct", healthy_cli), ("external symlink", healthy_link)):
                proc = self.run_isolated_cli(
                    executable, iso, ["scan", "--offline"], extra_environment={variable: value}
                )
                context = f"debug override {variable} ({label})"
                self.assertEqual(proc.returncode, 0, f"{context}: scan failed: {proc.stderr}")
                self.assertEqual(proc.stderr.strip(), "", f"{context}: wrote to stderr")
                self.assertRegex(proc.stdout, r"AI AGENTS\s+2\b",
                                 f"{context}: the app's own payload must be authoritative")
                self.assertNotIn("Grok CLI", proc.stdout,
                                 f"{context}: no build-product registry may be read")
        self.assertTrue(healthy_bundle.is_dir())

        # Missing payload against the same override: a refusal, direct and linked.
        damaged, damaged_bundle = self.cli_app_and_bundle("Agent Lens Override Missing Bundle")
        shutil.rmtree(damaged_bundle)
        damaged_cli = damaged / "Contents" / "MacOS" / "agent-lens"
        damaged_link = self.cli_link(iso, "missing bundle link", damaged_cli)
        for variable, value in overrides:
            for label, executable in (("direct", damaged_cli), ("external symlink", damaged_link)):
                proc = self.run_isolated_cli(
                    executable, iso, ["scan", "--offline"], extra_environment={variable: value}
                )
                self.assert_clean_cli_refusal(
                    proc, "declared resource bundle is missing",
                    f"debug override {variable} ({label})",
                )

        # Broken or absent declarations: the packaged CLI never falls back, so each is a refusal
        # in the app-resource vocabulary, and the app's own preflight is unaffected.
        no_name, _ = self.cli_app_and_bundle("Agent Lens No Name Marker")
        no_name_metadata = self.cli_app_metadata(no_name)
        no_name_metadata.pop("AgentLensCoreResourceBundleName")
        self.write_cli_app_metadata(no_name, no_name_metadata)
        self.assert_clean_cli_refusal(
            self.run_isolated_cli(no_name / "Contents" / "MacOS" / "agent-lens", iso,
                                  ["scan", "--offline"]),
            "incomplete marker pair",
            "missing name marker",
        )

        no_markers, _ = self.cli_app_and_bundle("Agent Lens No Markers")
        no_markers_metadata = self.cli_app_metadata(no_markers)
        no_markers_metadata.pop("AgentLensCoreResourceBundleName")
        no_markers_metadata.pop("AgentLensCoreResourceBundlePath")
        self.write_cli_app_metadata(no_markers, no_markers_metadata)
        self.assert_clean_cli_refusal(
            self.run_isolated_cli(no_markers / "Contents" / "MacOS" / "agent-lens", iso,
                                  ["scan", "--offline"]),
            "app registry resource: packaged app declares no registry bundle markers",
            "no declared markers",
        )

        no_plist, _ = self.cli_app_and_bundle("Agent Lens No Info Plist")
        (no_plist / "Contents" / "Info.plist").unlink()
        link = self.cli_link(iso, "no plist link", no_plist / "Contents" / "MacOS" / "agent-lens")
        self.assert_clean_cli_refusal(
            self.run_isolated_cli(link, iso, ["scan", "--offline"]),
            "app metadata is unreadable",
            "missing Info.plist through a link",
        )

        # The app's primary-executable declaration, read on the CLI branch: an absent or
        # non-string value is invalid metadata, and a value naming this same CLI is misleading.
        # Both are refused in their own vocabulary instead of being believed or ignored.
        absent_executable, _ = self.cli_app_and_bundle("Agent Lens No Primary Executable")
        absent_metadata = self.cli_app_metadata(absent_executable)
        absent_metadata.pop("CFBundleExecutable")
        self.write_cli_app_metadata(absent_executable, absent_metadata)
        self.assert_clean_cli_refusal(
            self.run_isolated_cli(
                absent_executable / "Contents" / "MacOS" / "agent-lens", iso, ["scan", "--offline"]
            ),
            "CFBundleExecutable is missing",
            "absent primary executable metadata",
        )

        typed_executable, _ = self.cli_app_and_bundle("Agent Lens Non String Primary Executable")
        typed_metadata = self.cli_app_metadata(typed_executable)
        typed_metadata["CFBundleExecutable"] = 17
        self.write_cli_app_metadata(typed_executable, typed_metadata)
        self.assert_clean_cli_refusal(
            self.run_isolated_cli(
                typed_executable / "Contents" / "MacOS" / "agent-lens", iso, ["scan", "--offline"]
            ),
            "CFBundleExecutable must be a non-empty string",
            "non-string primary executable metadata",
        )

    def test_16_packaged_cli_provenance_is_the_real_app_not_the_link_owner(self):
        """M17-A: a link inside ANOTHER app still resolves to the app the CLI really lives in."""
        iso = self.make_cli_isolation(name="cli-isolation-provenance")
        real = self.cli_relocated_copy("Agent Lens Provenance Target")

        # A foreign app with a complete, valid layout and its own valid declaration pointing at
        # its own payload. If provenance followed the invoked path instead of the real location,
        # this payload would be the one read.
        foreign = self.packaging_dir / "foreign app" / "Foreign Actor.app"
        if foreign.exists():
            shutil.rmtree(foreign)
        foreign_macos = foreign / "Contents" / "MacOS"
        foreign_bundle = foreign / "Contents" / "Resources" / (
            self.cli_app_metadata(self.app_path)["AgentLensCoreResourceBundleName"] + ".bundle"
        )
        foreign_macos.mkdir(parents=True)
        foreign_bundle.mkdir(parents=True)
        (foreign_bundle / "DefaultDetectors.json").write_text(
            json.dumps({
                "schemaVersion": 2,
                "detectors": [{
                    "id": "foreign-only",
                    "displayName": "Foreign Only",
                    "executableName": "foreign-only",
                    "extraSearchRoots": [],
                    "category": "aiAgent",
                    "packages": [],
                    "versionQuery": {"arguments": ["--version"], "stream": "stdout", "line": "first"},
                }],
            }, indent=2),
            encoding="utf-8",
        )
        self.write_cli_app_metadata(foreign, self.cli_app_metadata(self.app_path))

        link = foreign_macos / "agent-lens"
        link.symlink_to(real / "Contents" / "MacOS" / "agent-lens")
        self.assertIn(" ", str(link), "The link path must contain a space")

        proc = self.run_isolated_cli(link, iso, ["scan", "--offline"])
        self.assertEqual(proc.returncode, 0, f"Foreign-link scan failed: {proc.stderr}")
        self.assertEqual(proc.stderr.strip(), "", f"Foreign-link scan wrote to stderr: {proc.stderr}")
        self.assert_isolated_fixture_scan(proc.stdout, iso, 14)
        self.assertNotIn("Foreign Only", proc.stdout,
                         "The link's own app must never supply the registry")

        # Discriminating change: only the REAL app's payload is rewritten, so the count can only
        # follow the app the executable physically lives in.
        registry_file_in_app(real).write_text(
            json.dumps(custom_two_detector_registry(), indent=2), encoding="utf-8"
        )
        discriminating = self.run_isolated_cli(link, iso, ["scan", "--offline"])
        self.assertEqual(discriminating.returncode, 0,
                         f"Discriminating scan failed: {discriminating.stderr}")
        self.assertRegex(discriminating.stdout, r"AI AGENTS\s+2\b")
        self.assertNotIn("Grok CLI", discriminating.stdout)
        self.assertNotIn("Foreign Only", discriminating.stdout)

    def test_17_mutable_metadata_and_extension_case_cannot_mask_the_payload(self):
        """M17-A rev 2/3: the bypasses Astra reproduced, and the single rule that closes them.

        (1) Rewriting ONLY `CFBundleExecutable` to `agent-lens` in a linked app whose override
            named the real build products directory read 14 entries, because the CLI had been
            recognised by that mutable key.
        (2) Renaming the same app `My Lens.APP` reproduced both failures, because the `.app`
            suffix test was case-sensitive and the CLI fell through to `Bundle.main`.

        A packaged CLI is identified by its literal physical file name alone, so no declaration can
        promote it into the app's own branch: the mutation is refused on EVERY invocation — direct
        or linked, with a healthy payload or none, with its markers removed, under both overrides
        and with the build tree denied — instead of only through a link. A renamed app is still
        that app, so its own two-entry payload is read with the build tree readable and the
        override set.
        """
        built_bundle = self.built_core_bundle()
        overrides = self.debug_override_values(built_bundle)

        # (1) A declaration that claims the CLI is the app's own executable.
        mutated_iso = self.make_cli_isolation(
            name="cli-isolation-mutated-executable", deny_build_tree=False
        )
        mutated, mutated_bundle = self.cli_app_and_bundle("Agent Lens Mutated Executable")
        mutated_metadata = self.cli_app_metadata(mutated)
        mutated_metadata["CFBundleExecutable"] = "agent-lens"
        self.write_cli_app_metadata(mutated, mutated_metadata)
        registry_file_in_app(mutated).write_text(
            json.dumps(custom_two_detector_registry(), indent=2), encoding="utf-8"
        )
        mutated_cli = mutated / "Contents" / "MacOS" / "agent-lens"
        mutated_link = self.cli_link(mutated_iso, "mutated executable link", mutated_cli)

        for label, executable in (("direct", mutated_cli), ("external symlink", mutated_link)):
            for variable, value in overrides:
                self.assert_clean_cli_refusal(
                    self.run_isolated_cli(
                        executable, mutated_iso, ["scan", "--offline"],
                        extra_environment={variable: value},
                    ),
                    "app metadata has an invalid primary executable",
                    f"mutated CFBundleExecutable ({label}), override {variable}",
                )
        self.assertTrue(mutated_bundle.is_dir(), "the refusal must not depend on a missing payload")

        # The combined shape that read 14 entries with an accessible build tree and trapped with a
        # denied one when a direct run believed the claim: the declaration is mutated, BOTH marker
        # keys are gone and the resource bundle is removed. Direct and linked, both overrides, in
        # both access modes — always the same named exit-1 refusal.
        for access, deny_build_tree in (("accessible", False), ("denied", True)):
            iso = self.make_cli_isolation(
                name=f"cli-isolation-stripped-{access}", deny_build_tree=deny_build_tree
            )
            if deny_build_tree:
                self.assert_build_tree_denial_is_real(iso)
            stripped, stripped_bundle = self.cli_app_and_bundle(f"Agent Lens Mutated Stripped {access}")
            stripped_metadata = self.cli_app_metadata(stripped)
            stripped_metadata["CFBundleExecutable"] = "agent-lens"
            stripped_metadata.pop("AgentLensCoreResourceBundleName")
            stripped_metadata.pop("AgentLensCoreResourceBundlePath")
            self.write_cli_app_metadata(stripped, stripped_metadata)
            shutil.rmtree(stripped_bundle)
            stripped_cli = stripped / "Contents" / "MacOS" / "agent-lens"
            stripped_link = self.cli_link(iso, f"stripped {access}", stripped_cli)
            for label, executable in (("direct", stripped_cli),
                                      ("external symlink", stripped_link)):
                for variable, value in overrides:
                    self.assert_clean_cli_refusal(
                        self.run_isolated_cli(
                            executable, iso, ["scan", "--offline"],
                            extra_environment={variable: value},
                        ),
                        "app metadata has an invalid primary executable",
                        f"mutated, markers and bundle removed ({label}, {access} build tree), "
                        f"override {variable}",
                    )

        # (2) Renamed app extension.
        renamed_iso = self.make_cli_isolation(
            name="cli-isolation-renamed-app", deny_build_tree=False
        )
        renamed = self.cli_renamed_copy("Agent Lens Rename Source", "My Lens.APP")
        self.assertEqual(renamed.name, "My Lens.APP")
        registry_file_in_app(renamed).write_text(
            json.dumps(custom_two_detector_registry(), indent=2), encoding="utf-8"
        )
        renamed_cli = renamed / "Contents" / "MacOS" / "agent-lens"
        renamed_link = self.cli_link(renamed_iso, "renamed app link", renamed_cli)
        for variable, value in overrides:
            for label, executable in (("direct", renamed_cli), ("external symlink", renamed_link)):
                proc = self.run_isolated_cli(
                    executable, renamed_iso, ["scan", "--offline"],
                    extra_environment={variable: value},
                )
                context = f"renamed app extension, override {variable} ({label})"
                self.assertEqual(proc.returncode, 0, f"{context}: scan failed: {proc.stderr}")
                self.assertRegex(proc.stdout, r"AI AGENTS\s+2\b",
                                 f"{context}: the renamed app's own payload must be read")
                self.assertNotIn("Grok CLI", proc.stdout, f"{context}: no build-product registry")

        # The renamed app with its payload removed refuses, direct and linked.
        renamed_stripped = self.cli_renamed_copy("Agent Lens Rename Source", "My Lens Stripped.APP")
        renamed_plist = self.cli_app_metadata(renamed_stripped)
        shutil.rmtree(renamed_stripped / renamed_plist["AgentLensCoreResourceBundlePath"])
        renamed_stripped_cli = renamed_stripped / "Contents" / "MacOS" / "agent-lens"
        renamed_stripped_link = self.cli_link(
            renamed_iso, "stripped renamed link", renamed_stripped_cli
        )
        for variable, value in overrides:
            for label, executable in (("direct", renamed_stripped_cli),
                                      ("external symlink", renamed_stripped_link)):
                self.assert_clean_cli_refusal(
                    self.run_isolated_cli(
                        executable, renamed_iso, ["scan", "--offline"],
                        extra_environment={variable: value},
                    ),
                    "declared resource bundle is missing",
                    f"renamed and stripped, override {variable} ({label})",
                )

    def test_18_linked_info_plist_is_refused_before_it_is_read(self):
        """A plist that is a symlink is refused, not followed to a declaration elsewhere.

        The link names a complete, valid app declaration with a healthy payload, so a process
        that followed it would succeed silently instead of refusing. `lstat` decides, before any
        read, that the metadata path itself is not a regular file.
        """
        iso = self.make_cli_isolation(name="cli-isolation-linked-plist", deny_build_tree=False)
        app, _ = self.cli_app_and_bundle("Agent Lens Linked Plist")
        plist = app / "Contents" / "Info.plist"
        redirected = self.packaging_dir / "plist redirection" / "Redirected Info.plist"
        redirected.parent.mkdir(parents=True, exist_ok=True)
        redirected.write_bytes(plist.read_bytes())
        plist.unlink()
        plist.symlink_to(redirected)
        self.assertTrue(plist.is_symlink())

        cli = app / "Contents" / "MacOS" / "agent-lens"
        link = self.cli_link(iso, "linked plist", cli)
        for label, executable in (("direct", cli), ("external symlink", link)):
            self.assert_clean_cli_refusal(
                self.run_isolated_cli(executable, iso, ["scan", "--offline"]),
                "app metadata is unreadable",
                f"linked Info.plist ({label})",
            )

    def test_19_packaged_bundle_carries_no_build_absolute_paths(self):
        """M18-A: the shipped bundle must not name the repository, build tree or account home.

        The release candidate is built with `-debug-info-format none`, so the Darwin linker never
        writes the debug map whose symbol string table used to repeat this checkout, the scratch
        tree and the producing account's home. Every file in that bundle must be clean.

        The debug bundle is a local development artifact that is never shipped, and it keeps its
        default debug information so the debug configuration stays a debuggable target. Its two
        Mach-O images may repeat those paths only in debug carriers (__LINKEDIT and any __debug_*
        section), or inside the one LC_RPATH SwiftPM records for the package-framework directory it
        creates in the build tree. This package declares no external package dependency, so that
        directory is empty and its entry resolves nothing; it is matched as an exact string inside
        the build tree, never by prefix. Any other absolute path, in either configuration, is a
        leak — which is what keeps the allowance a statement about debug metadata rather than a
        debug build silently excusing the defect.

        One further debug-only literal is generated rather than authored: the native SwiftPM
        accessor compiles an absolute fallback to the built Core bundle into each DEBUG image, as
        the NUL-terminated `let buildPath = "<build tree>/<bundle>"` C string. That is a
        debuggable build's own pointer to the tree that produced it, so exactly those bytes are
        excused, and only in a debug Mach-O image. The literal must be byte-identical to
        `built_core_bundle()` and bounded by NUL terminators on both sides; a release bundle gets
        no allowance at all, and a match that merely shares the literal's prefix, runs past its
        last byte or reaches back before its first is still reported.

        The bundle's mandatory regular files are asserted positively, in either SwiftPM resource
        layout, instead of being inferred from a file count: the count changes with the layout,
        the four named files do not.
        """
        if self.app_path.name == "AgentLensApp-release.app":
            configuration = "release"
        elif self.app_path.name == "AgentLensApp-debug.app":
            configuration = "debug"
        else:
            self.fail(
                "the packaged app must keep the builder's configuration name, "
                "AgentLensApp-release.app or AgentLensApp-debug.app, "
                f"not {self.app_path.name!r}"
            )

        build_tree = self.swiftpm_dir.resolve()
        # The producing account's home comes from the password database, not $HOME: an isolated
        # probe sets a disposable HOME, and the bundle must still never name the real account.
        candidates = [
            ("repository", self.repo_root.resolve()),
            ("build tree", build_tree),
            ("scratch root", self.root.resolve()),
            ("producing account home", pwd.getpwuid(os.getuid()).pw_dir),
            ("probe home", pathlib.Path.home()),
        ]
        prefixes = []
        seen = set()
        for label, value in candidates:
            text = str(value) if value else ""
            if len(text) < 2 or text == "/" or text in seen:
                continue
            seen.add(text)
            prefixes.append((text, label))
        self.assertTrue(
            {str(self.repo_root.resolve()), str(build_tree)} <= seen,
            "the repository and build-tree prefixes must always be scanned",
        )

        # The bundle must carry exactly these four regular files, in either SwiftPM resource
        # layout: the main declaration, the app image, the CLI image and the registry. The
        # registry is resolved through the same helper the rest of the suite uses, which finds the
        # structured layout (Contents/Resources/DefaultDetectors.json beside the nested bundle's
        # own Info.plist) and the flat layout (DefaultDetectors.json at the bundle root, with no
        # nested declaration) exactly, instead of a file count standing in for them all.
        main_plist_path = self.app_path / "Contents" / "Info.plist"
        with open(main_plist_path, "rb") as fp:
            main_plist = plistlib.load(fp)
        mandatory_files = [
            ("main Info.plist", main_plist_path),
            ("app executable",
             self.app_path / "Contents" / "MacOS" / main_plist["CFBundleExecutable"]),
            ("bundled CLI", self.app_path / "Contents" / "MacOS" / "agent-lens"),
            ("bundled registry", registry_file_in_app(self.app_path)),
        ]

        # The native SwiftPM accessor compiles its absolute fallback to the build tree's real Core
        # product bundle into DEBUG images only; a release image never gets this allowance.
        native_accessor_path = (
            str(self.built_core_bundle()).encode("utf-8") if configuration == "debug" else None
        )

        scanned_files = set()
        images = 0
        leaks = []
        for entry in sorted(self.app_path.rglob("*")):
            relative = entry.relative_to(self.app_path)
            if entry.is_symlink():
                target = os.readlink(entry)
                leaks.extend(
                    (relative, label, 0, "symlink target")
                    for prefix, label in prefixes
                    if target.startswith(prefix)
                )
                continue
            if not entry.is_file():
                continue
            scanned_files.add(relative)
            data = entry.read_bytes()
            permitted = []
            if is_macho(entry):
                images += 1
                if configuration == "debug":
                    permitted, rpaths = macho_layout(entry)
                    for value in rpaths:
                        if not (value.startswith(str(build_tree) + "/")
                                and value.endswith("/PackageFrameworks")):
                            continue
                        encoded = value.encode("utf-8")
                        cursor = 0
                        while True:
                            start = data.find(encoded, cursor)
                            if start < 0:
                                break
                            cursor = start + 1
                            permitted.append((start, start + len(encoded)))
                    if native_accessor_path is not None:
                        cursor = 0
                        while True:
                            start = data.find(native_accessor_path, cursor)
                            if start < 0:
                                break
                            cursor = start + 1
                            end = start + len(native_accessor_path)
                            # Exact: the complete NUL-terminated C string the accessor compiled,
                            # not a substring of a longer path.
                            if (start == 0 or data[start - 1] == 0) and data[end:end + 1] == b"\x00":
                                permitted.append((start, end))
            for prefix, label in prefixes:
                needle = prefix.encode("utf-8")
                cursor = 0
                while True:
                    offset = data.find(needle, cursor)
                    if offset < 0:
                        break
                    cursor = offset + 1
                    if any(low <= offset and offset + len(needle) <= high
                           for low, high in permitted):
                        continue
                    leaks.append((relative, label, offset, ""))

        for label, path in mandatory_files:
            inside = self.app_path in path.parents
            self.assertTrue(
                inside and path.is_file(),
                f"the bundle must ship its {label} as a regular file inside the bundle: {path}",
            )
            relative = path.relative_to(self.app_path)
            self.assertIn(
                relative, scanned_files,
                f"the bundle's {label} at {relative} must be a non-symlink regular file the leak "
                f"scan visits",
            )
        self.assertEqual(
            images, 2, "the bundle must ship exactly the app executable and the bundled CLI"
        )
        if leaks:
            detail = "\n".join(
                f"  {name} [{label}] at byte {offset}{f' ({note})' if note else ''}"
                for name, label, offset, note in leaks[:12]
            )
            self.fail(
                f"the {configuration} bundle embeds {len(leaks)} absolute producing-machine "
                f"path(s) outside debug metadata:\n{detail}"
            )

def parse_args():
    parser = argparse.ArgumentParser(description="Test development macOS app bundle packaging and preflight.")
    parser.add_argument("--app", required=True, type=pathlib.Path, help="Path to the built .app bundle.")
    args, remaining = parser.parse_known_args()
    return args, remaining

if __name__ == "__main__":
    args, remaining = parse_args()
    APP_PATH = args.app
    unittest.main(argv=[sys.argv[0]] + remaining)
