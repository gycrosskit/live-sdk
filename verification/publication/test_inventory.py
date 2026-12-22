"""验证当前源码的完整发布集合；历史版本使用其不可变 Tag 中的脚本。"""
from pathlib import Path
import re
import runpy
import unittest

ROOT = Path(__file__).resolve().parents[2]
inventory = runpy.run_path(str(ROOT / "scripts/maven-publications.py"))


class PublicationInventoryTest(unittest.TestCase):
    def test_release_versions_match_each_channel(self):
        def version(path, pattern):
            matches = re.findall(pattern, (ROOT / path).read_text(), re.MULTILINE)
            self.assertEqual(len(matches), 1, path)
            return matches[0]

        maven = version("build.gradle.kts", r'^version\s*=.*\.orElse\("([^"]+)"\)')
        pod = version("GycLiveNative.podspec", r"^\s*s\.version\s*=\s*'([^']+)'")
        har = version("ohos/live-native/oh-package.json5", r'^\s*"version"\s*:\s*"([^"]+)"')
        app = version("ohos/AppScope/app.json5", r'^\s*"versionName"\s*:\s*"([^"]+)"')
        # 这次只升级鸿蒙原生包，宿主仍使用原有 Kotlin 和 iOS 制品。
        self.assertEqual("2.1.2", maven)
        self.assertEqual("2.1.2", pod)
        self.assertEqual("2.1.2", har)
        self.assertEqual(har, app)
        self.assertIn(f"`ohpm install @gycrosskit/live-native@{har}`", (ROOT / "README.md").read_text())
        self.assertIn(f"## {har}", (ROOT / "ohos/live-native/CHANGELOG.md").read_text().splitlines())
        self.assertIn(f"ohpm install @gycrosskit/live-native@{har}",
                      (ROOT / "ohos/live-native/README.md").read_text().splitlines())

    def test_room_candidate_and_future_versions_include_jvm_and_all_native_targets(self):
        for version in ("1.1.3-rc.1", "1.1.3", "1.1.10", "1.2.0", "2.0.0", "2.1.0", "2.1.1", "2.1.2"):
            with self.subTest(version=version):
                actual = inventory["publications"](version)
                self.assertEqual(19, len(set(actual)))
                self.assertEqual({"live-room-core", "live-room-core-android", "live-room-core-jvm", "live-room-core-iosarm64", "live-room-core-iosx64", "live-room-core-iossimulatorarm64", "live-room-core-ohosarm64"}, {name for name in actual if name.startswith("live-room-core")})

    def test_invalid_version_fails_closed(self):
        for version in ("latest", "1.1", "1.1.3/other"):
            with self.assertRaises(ValueError):
                inventory["publications"](version)


if __name__ == "__main__":
    unittest.main()
