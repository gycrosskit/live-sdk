#!/usr/bin/env python3
"""轻量检查产品边界与锁校验器；Swift 行为另由真实 Pod Simulator 测试执行。"""
from pathlib import Path
import re
import os
import sys
import hashlib
import json
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]


def verify_remote_source(text, tag, commit):
    assert re.fullmatch(r"native-\d+\.\d+\.\d+(?:-rc\.\d+)?", tag), tag
    assert re.fullmatch(r"[a-f0-9]{40}", commit), "Expected exact release commit"
    pods = text.split("PODS:\n", 1)[1].split("\n\n", 1)[0]
    versions = re.findall(r"^  - GycLiveNative(?:/(?:Core|Renderer))? \(([^)]+)\)", pods, re.M)
    assert versions and set(versions) == {tag.removeprefix("native-")}, "Pod version differs from Native tag"
    options = text.split("CHECKOUT OPTIONS:\n", 1)[1].split("\n\n", 1)[0]
    component = options.split("  GycLiveNative:\n", 1)[1].split("\n  OpenKuikly", 1)[0]
    assert re.search(r"^    :tag: " + re.escape(tag) + r"$", component, re.M), "Wrong Native tag"
    assert re.search(r"^    :git: https://github\.com/gycrosskit/live-sdk\.git$", component, re.M), "Wrong Native repository"
    recorded = re.search(r"^    :commit: (.+)$", component, re.M)
    if recorded:
        assert recorded.group(1) == commit, "Wrong optional commit"
    assert ":path:" not in text, "Remote proof must not use local Pod paths"


def verify_tag_refs(text, tag, commit):
    refs = dict(line.split()[::-1] for line in text.splitlines())
    ref = "refs/tags/" + tag
    assert ref in refs, "Native tag does not exist"
    assert refs.get(ref + "^{}", refs[ref]) == commit, "Remote tag moved from frozen checkout"


def verify_installed_swift(installed, expected, required):
    files = {path.relative_to(installed).as_posix(): path.read_bytes()
             for path in installed.rglob("*.swift")}
    assert files and required and required <= files.keys(), "Product Swift sources missing"
    for name, content in files.items():
        assert name in expected and content == expected[name], "Installed Swift differs: " + name
    return {name: hashlib.sha256(content).hexdigest() for name, content in sorted(files.items())}


def verify_remote_checkout(lock, product):
    tag, commit = os.environ["LIVE_NATIVE_TAG"], os.environ["LIVE_NATIVE_COMMIT"]
    verify_remote_source(lock.read_text(), tag, commit)
    def git(*args):
        return subprocess.check_output(["git", *args], cwd=ROOT)
    assert git("rev-parse", "HEAD").decode().strip() == commit, "Checkout is not frozen release commit"
    refs = git("ls-remote", "--tags", "https://github.com/gycrosskit/live-sdk.git",
               "refs/tags/" + tag, "refs/tags/" + tag + "^{}").decode()
    verify_tag_refs(refs, tag, commit)
    tracked = git("ls-tree", "-r", "--name-only", commit).decode().splitlines()
    expected = {name: git("show", commit + ":" + name) for name in tracked if name.endswith(".swift")}
    required = {name for name in expected if name.startswith("ios/Sources/" + product + "/")}
    hashes = verify_installed_swift(lock.parent / "Pods/GycLiveNative", expected, required)
    proof = {"tag": tag, "podVersion": tag.removeprefix("native-"), "commit": commit, "product": product,
             "lockSha256": hashlib.sha256(lock.read_bytes()).hexdigest(), "installedSwiftSha256": hashes}
    (lock.parent / "native-source-proof.json").write_text(json.dumps(proof, indent=2) + "\n")
    print("Exact remote tag/SHA and installed Swift bytes verified:", tag, commit, len(hashes))


def verify_lock(text):
    pods = text.split("PODS:\n", 1)[1].split("\n\n", 1)[0]
    names = set(re.findall(r"^  - ([^ (]+)", pods, re.M))
    assert names == {"GycLiveNative/Renderer", "OpenKuiklyIOSRender"}, names
    assert "OpenKuiklyIOSRender (2.29.1)" in pods, "Host renderer version differs"
    assert ":tag: 2.29.1" in text, "Missing immutable renderer tag"


def verify_atomic_source(lock, tag):
    installed = lock.parent / "Pods/Local Podspecs/AtomicXCore.podspec.json"
    expected = ROOT / "ios/AtomicXCore.podspec.json"
    assert json.loads(installed.read_text()) == json.loads(expected.read_text()), "AtomicXCore spec drift"
    if tag:
        url = f"https://raw.githubusercontent.com/gycrosskit/live-sdk/{tag}/ios/AtomicXCore.podspec.json"
        assert f"  AtomicXCore:\n    :podspec: {url}\n" in lock.read_text(), "Wrong AtomicXCore Native tag"


def verify_core_lock(text):
    pods = text.split("PODS:\n", 1)[1].split("\n\n", 1)[0]
    assert "GycLiveNative/Core (" in pods, "Default consumer lost Core"
    assert "GycLiveNative/Renderer" not in pods and "OpenKuiklyIOSRender" not in pods
    assert "RTCRoomEngine" not in pods, "AtomicXCore 5.4 includes its own engine"
    for sdk in ("AtomicXCore (5.4.1)", "TXIMSDK_Plus_iOS_XCFramework (9.1.7834)",
                "TXLiteAVSDK_Professional (13.6.21648)"):
        assert sdk in pods, sdk


class RendererContractTest(unittest.TestCase):
    def test_renderer_only_lock_rejects_core_vendor_or_wrong_renderer(self):
        valid = "PODS:\n  - GycLiveNative/Renderer (0.2.1-rc.13):\n    - OpenKuiklyIOSRender (< 2.30.0, >= 2.28.0)\n  - OpenKuiklyIOSRender (2.29.1)\n\nEXTERNAL SOURCES:\n  OpenKuiklyIOSRender:\n    :tag: 2.29.1\n"
        verify_lock(valid)
        for invalid in (valid.replace("/Renderer", "/Core"),
                        valid.replace("\n\nEXTERNAL", "\n  - AtomicXCore (4.3.9)\n\nEXTERNAL"),
                        valid.replace("2.29.1", "2.28.0"),
                        valid.replace(":tag:", ":branch:")):
            with self.assertRaises(AssertionError):
                verify_lock(invalid)

    def test_default_core_lock_keeps_sdk_without_renderer(self):
        valid = "PODS:\n  - GycLiveNative/Core (2.0.0)\n  - AtomicXCore (5.4.1)\n  - TXIMSDK_Plus_iOS_XCFramework (9.1.7834)\n  - TXLiteAVSDK_Professional (13.6.21648)\n"
        verify_core_lock(valid)
        for invalid in (valid.replace("/Core", "/Renderer"), valid + "  - OpenKuiklyIOSRender (2.29.1)\n",
                        valid.replace("9.1.7834", "9.1.0"), valid.replace("5.4.1", "5.3.6"),
                        valid + "  - RTCRoomEngine/Professional (4.3.9)\n"):
            with self.assertRaises(AssertionError):
                verify_core_lock(invalid)

    def test_tag_only_lock_accepts_no_commit_and_rejects_wrong_source(self):
        commit = 'a' * 40
        # CocoaPods tag sources record git/tag, without a synthetic commit field.
        valid = "PODS:\n  - GycLiveNative/Renderer (0.2.1-rc.15):\n    - OpenKuiklyIOSRender (< 2.30.0, >= 2.28.0)\n  - OpenKuiklyIOSRender (2.29.1)\n\nCHECKOUT OPTIONS:\n  GycLiveNative:\n    :git: https://github.com/gycrosskit/live-sdk.git\n    :tag: native-0.2.1-rc.15\n"
        verify_remote_source(valid, 'native-0.2.1-rc.15', commit)
        for invalid in (valid.replace('rc.15', 'rc.150'), valid.replace('Renderer (0.2.1-rc.15)', 'Renderer (0.2.1-rc.14)'),
                        valid.replace('live-sdk.git', 'wrong.git'),
                        valid + ':path: /tmp/source', valid + '    :commit: ' + 'b' * 40 + '\n'):
            with self.assertRaises(AssertionError):
                verify_remote_source(invalid, 'native-0.2.1-rc.15', commit)

    def test_remote_tag_must_match_frozen_commit_for_lightweight_and_annotated(self):
        tag, commit = 'native-0.2.1-rc.15', 'a' * 40
        plain = commit + '\trefs/tags/' + tag + '\n'
        annotated = 'b' * 40 + '\trefs/tags/' + tag + '\n' + plain.rstrip() + '^{}\n'
        verify_tag_refs(plain, tag, commit)
        verify_tag_refs(annotated, tag, commit)
        for invalid in (plain.replace(commit, 'b' * 40), plain.replace('rc.15', 'rc.150'), ''):
            with self.assertRaises(AssertionError):
                verify_tag_refs(invalid, tag, commit)

    def test_installed_swift_rejects_missing_extra_and_modified_files(self):
        name = 'ios/Sources/GycLiveRenderer/View.swift'
        expected = {name: b'public class Renderer {}\n'}
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            file = root / name
            file.parent.mkdir(parents=True)
            with self.assertRaises(AssertionError):
                verify_installed_swift(root, expected, {name})
            file.write_bytes(expected[name])
            self.assertEqual(set(verify_installed_swift(root, expected, {name})), {name})
            file.write_bytes(b'modified')
            with self.assertRaises(AssertionError):
                verify_installed_swift(root, expected, {name})
            file.write_bytes(expected[name])
            (root / 'Extra.swift').write_text('extra')
            with self.assertRaises(AssertionError):
                verify_installed_swift(root, expected, {name})


    def test_renderer_consumes_ci_target_without_device_operations(self):
        script = (ROOT / 'scripts/verify-live-renderer-ios.sh').read_text()
        block = script.split('# CI 负责专有设备的创建与清理，组件只消费已注入的目标。\n', 1)[1].split('\nxcodebuild -workspace', 1)[0]
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            xcrun = root / 'xcrun'
            xcrun.write_text('#!/bin/sh\necho unexpected-device-operation >&2\nexit 77\n')
            xcrun.chmod(0o700)
            expected = '11111111-2222-3333-4444-555555555555'
            env = dict(os.environ, PATH=str(root) + os.pathsep + os.environ['PATH'], KUIKLY_MODULE_SIMULATOR=expected)
            result = subprocess.run(['bash','-euc',block+'\nprintf "%s" "$device"'], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(result.stdout, expected)
            env['KUIKLY_MODULE_SIMULATOR'] = 'invalid-device'
            result = subprocess.run(['bash','-euc',block], env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertIn('Invalid Renderer Simulator target', result.stderr)

    def test_renderer_pods_raise_only_unsupported_deployment_targets(self):
        ruby = r"""
require 'ostruct'
class Probe
  attr_reader :hook
  def platform(*) end
  def source(*) end
  def use_frameworks!(*) end
  def target(*) yield end
  def pod(*) end
  def post_install(&block) @hook = block end
end
probe = Probe.new
file = ARGV.fetch(0)
probe.instance_eval(File.read(file), file)
configs = ['12.0', '15.0', '18.2'].map { |value| OpenStruct.new(build_settings: {'IPHONEOS_DEPLOYMENT_TARGET' => value}) }
probe.hook.call(OpenStruct.new(pods_project: OpenStruct.new(targets: [OpenStruct.new(build_configurations: configs)])))
raise 'Invalid deployment normalization' unless configs.map { |c| c.build_settings['IPHONEOS_DEPLOYMENT_TARGET'] } == ['15.0', '15.0', '18.2']
"""
        subprocess.run(['ruby', '-e', ruby, str(ROOT / 'verification/renderer-ios/Podfile')], check=True)

    def test_pod_default_keeps_core_and_renderer_does_not_depend_on_core(self):
        spec = (ROOT / "GycLiveNative.podspec").read_text()
        self.assertIn("s.default_subspecs = 'Core'", spec)
        core = spec.split("s.subspec 'Core' do |core|", 1)[1].split("\n  end", 1)[0]
        renderer = spec.split("s.subspec 'Renderer' do |renderer|", 1)[1].split("\n  end", 1)[0]
        self.assertIn("ios/Sources/GycLiveNative/*.swift", core)
        self.assertEqual(re.findall(r"core.dependency '([^']+)', '([^']+)'", core), [
            ("AtomicXCore", "5.4.1"), ("TXIMSDK_Plus_iOS_XCFramework", "9.1.7834"),
            ("TXLiteAVSDK_Professional", "13.6.21648")])
        self.assertEqual(re.findall(r"(?:s|renderer).dependency '([^']+)'", spec), ["OpenKuiklyIOSRender"])
        self.assertIn("renderer.dependency 'OpenKuiklyIOSRender', '>= 2.29.1', '< 3.0'", renderer)
        self.assertIn("ios/Sources/GycLiveRenderer/*.swift", renderer)

    def test_atomic_spec_is_bound_to_core_and_tencent_download(self):
        spec = json.loads((ROOT / "ios/AtomicXCore.podspec.json").read_text())
        self.assertEqual(spec["name"], "AtomicXCore")
        self.assertIn(f"core.dependency 'AtomicXCore', '{spec['version']}'",
                      (ROOT / "GycLiveNative.podspec").read_text())
        self.assertTrue(spec["source"]["http"].startswith("https://liteav.sdk.qcloud.com/"))
        self.assertRegex(spec["source"]["sha256"], r"^[a-f0-9]{64}$")
        self.assertEqual(set(spec["dependencies"]), {"TXIMSDK_Plus_iOS_XCFramework", "TXLiteAVSDK_Professional"})

    def test_atomic_source_rejects_another_release_or_modified_metadata(self):
        with tempfile.TemporaryDirectory() as folder:
            lock = Path(folder) / "Podfile.lock"
            installed = lock.parent / "Pods/Local Podspecs/AtomicXCore.podspec.json"
            installed.parent.mkdir(parents=True)
            installed.write_bytes((ROOT / "ios/AtomicXCore.podspec.json").read_bytes())
            lock.write_text("  AtomicXCore:\n    :podspec: https://raw.githubusercontent.com/gycrosskit/live-sdk/native-2.0.0/ios/AtomicXCore.podspec.json\n")
            verify_atomic_source(lock, "native-2.0.0")
            with self.assertRaisesRegex(AssertionError, "Native tag"):
                verify_atomic_source(lock, "native-2.0.1")
            installed.write_text("{}")
            with self.assertRaisesRegex(AssertionError, "spec drift"):
                verify_atomic_source(lock, None)

    def test_native_renderer_does_not_import_kotlin_or_host(self):
        source = (ROOT / "ios/Sources/GycLiveRenderer/GycLiveRendererView.swift").read_text()
        self.assertEqual(re.findall(r"^import (.+)$", source, re.M), ["UIKit", "OpenKuiklyIOSRender"])
        self.assertIn("@objc(setCss_liveEvent:)", source)
        self.assertNotIn("as? KuiklyRenderCallback", source)
        adapter = (ROOT / "live-kuikly/ios/GycLiveView.swift").read_text()
        self.assertIn("class GycLiveView: GycLiveRendererView", adapter)
        self.assertIn("import GycLiveNative", adapter)
        self.assertIn("public var likeReporter: LiveLikeReporter?", adapter)
        self.assertNotIn("pendingEvents", adapter)


if __name__ == "__main__":
    if len(sys.argv) == 3 and os.environ.get("LIVE_NATIVE_TAG"):
        product = "GycLiveNative" if sys.argv[1] == "--core-lock" else "GycLiveRenderer"
        verify_remote_checkout(Path(sys.argv[2]), product)
    if len(sys.argv) == 3 and sys.argv[1] == "--core-lock":
        verify_core_lock(Path(sys.argv[2]).read_text())
        verify_atomic_source(Path(sys.argv[2]), os.environ.get("LIVE_NATIVE_TAG"))
        print("Default Pod lock: Core SDK dependencies retained, no Renderer")
    elif len(sys.argv) == 3 and sys.argv[1] == "--lock":
        verify_lock(Path(sys.argv[2]).read_text())
        print("Renderer-only Pod lock: 2.29.1, no Core/vendor/KMP dependency")
    else:
        unittest.main()
