import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("REX_SQUAD_TEST_BASH", "bash")


class InstallTests(unittest.TestCase):
    def test_install_independent_dirs_with_spaces_and_symlink_execution(self):
        with tempfile.TemporaryDirectory(prefix="rex-squad-install-") as directory:
            base = Path(directory)
            bin_dir = base / "bin space"
            lib_dir = base / "separate lua lib"
            skill_dir = base / "skills space"
            # Pre-seed removed legacy modules to verify install.sh cleans them up.
            lib_dir.mkdir(parents=True, exist_ok=True)
            (lib_dir / "spawn.lua").write_text("legacy")
            (lib_dir / "surface.lua").write_text("legacy")

            cmd = [
                BASH, str(ROOT / "install.sh"),
                "--bin-dir", str(bin_dir),
                "--lib-dir", str(lib_dir),
                "--skill-dir", str(skill_dir),
            ]
            subprocess.run(cmd, check=True, capture_output=True)
            executable = bin_dir / "rex-squad"
            self.assertTrue(os.access(executable, os.X_OK))
            for mod in ("ls.lua", "watch.lua"):
                self.assertEqual((lib_dir / mod).read_bytes(), (ROOT / "lib" / mod).read_bytes())
            self.assertFalse((lib_dir / "spawn.lua").exists())
            self.assertFalse((lib_dir / "surface.lua").exists())
            self.assertTrue((skill_dir / "rex-squad/SKILL.md").is_file())
            self.assertTrue((skill_dir / "rex-squad/agents/openai.yaml").is_file())

            # Execute both the installed binary and a symlink to it with a stub rex
            # to verify it resolves the independent --lib-dir at runtime.
            stub_dir = base / "stub-bin"
            stub_dir.mkdir()
            trace = base / "trace.jsonl"
            rex_stub = stub_dir / "rex"
            rex_stub.write_text(
                "#!/usr/bin/env python3\n"
                "import json, os, pathlib, sys\n"
                "pathlib.Path(os.environ['TRACE']).open('a').write(json.dumps(sys.argv[1:]) + '\\n')\n"
                "print(json.dumps({'blocks': {}, 'empty': True}))\n"
            )
            rex_stub.chmod(0o755)
            link = base / "link-dir" / "rex-squad-link"
            link.parent.mkdir()
            link.symlink_to(executable)

            env = {
                **os.environ,
                "PATH": str(stub_dir) + os.pathsep + os.environ["PATH"],
                "TRACE": str(trace),
                "REX_BLOCK": "block:orch",
            }
            for entry in (executable, link):
                trace.unlink(missing_ok=True)
                res = subprocess.run([BASH, str(entry), "ls", "--json"], cwd=base, env=env, capture_output=True, text=True)
                self.assertEqual(res.returncode, 0, res.stderr)
                self.assertEqual(json.loads(res.stdout), {"blocks": []})
                recorded = json.loads(trace.read_text().splitlines()[0])
                self.assertIn(str((lib_dir / "ls.lua").resolve()), recorded)

            # Re-running install updates cleanly.
            executable.write_text("stale")
            subprocess.run(cmd, check=True, capture_output=True)
            self.assertIn(str(lib_dir.resolve()), executable.read_text())

    def test_no_skill_skips_skill_dir(self):
        with tempfile.TemporaryDirectory(prefix="rex-squad-install-") as directory:
            root = Path(directory)
            subprocess.run(
                [BASH, str(ROOT / "install.sh"),
                 "--bin-dir", str(root / "bin"),
                 "--lib-dir", str(root / "lib"),
                 "--skill-dir", str(root / "skills"),
                 "--no-skill"],
                check=True, capture_output=True,
            )
            self.assertTrue((root / "bin/rex-squad").is_file())
            self.assertTrue((root / "lib/watch.lua").is_file())
            self.assertFalse((root / "skills").exists())

    def test_missing_or_flag_like_option_value_fails(self):
        for args in (("--bin-dir",), ("--bin-dir", "--no-skill"), ("--lib-dir", "")):
            with self.subTest(args=args):
                result = subprocess.run([BASH, str(ROOT / "install.sh"), *args], capture_output=True)
                self.assertEqual(result.returncode, 2)


if __name__ == "__main__":
    unittest.main()
