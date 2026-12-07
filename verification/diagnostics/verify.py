#!/usr/bin/env python3
"""缓存依赖执行生产诊断模型/解码/Android IM listener；不启动 Android 或腾讯网络。"""
import os
from pathlib import Path
import re
import subprocess
from zipfile import ZipFile

root = Path(__file__).resolve().parents[2]
cache = Path(os.environ.get('GRADLE_USER_HOME', Path.home() / '.gradle')) / 'caches/modules-2/files-2.1'
output = root / 'build/diagnostics'
output.mkdir(parents=True, exist_ok=True)


def artifact(group, name, version, suffix='.jar'):
    matches = list((cache / group / name / version).glob(f'*/{name}-{version}{suffix}'))
    if len(matches) != 1:
        raise SystemExit(f'需要唯一已解析依赖 {group}:{name}:{version}，实际 {len(matches)} 个')
    return matches[0]


version = '2.2.21-1.0.0'
stdlib = artifact('org.jetbrains.kotlin', 'kotlin-stdlib', version)
annotations = artifact('org.jetbrains', 'annotations', '13.0')
compiler = [artifact('org.jetbrains.kotlin', name, version) for name in
            ('kotlin-compiler-embeddable', 'kotlin-script-runtime', 'kotlin-daemon-embeddable')]
compiler += [stdlib, annotations, artifact('org.jetbrains.kotlin', 'kotlin-reflect', '1.6.10'),
             artifact('org.jetbrains.kotlinx', 'kotlinx-coroutines-core-jvm', '1.8.0')]
runtime = [stdlib, annotations,
           artifact('org.jetbrains.kotlinx', 'kotlinx-coroutines-core-jvm', '1.10.2'),
           artifact('org.jetbrains.kotlin', 'kotlin-test', version),
           artifact('org.jetbrains.kotlin', 'kotlin-test-junit', version),
           artifact('junit', 'junit', '4.13.2'), artifact('org.hamcrest', 'hamcrest-core', '1.3')]
for group, name, release in [('com.tencent.kuikly-open', 'core-android', '2.29.1-2.0.21-ohos'),
                             ('com.tencent.imsdk', 'imsdk-plus', '9.1.7818')]:
    target = output / f'{name}.jar'
    with ZipFile(artifact(group, name, release, '.aar')) as archive:
        target.write_bytes(archive.read('classes.jar'))
    runtime.append(target)
core = root / 'live-core/src/commonMain/kotlin/io/github/gycrosskit/livesdk'
kuikly = root / 'live-kuikly/src/commonMain/kotlin/io/github/gycrosskit/livesdk'
sources = [core / name for name in ['LiveDiagnostic.kt', 'LiveNativeContracts.kt', 'AtomicAudienceContracts.kt', 'LiveImObserver.kt']]
sources += [kuikly / name for name in ['KuiklyLiveNativeEvents.kt', 'KuiklyLiveEventDecoding.kt']]
sources += [root / name for name in [
    'live-core/src/androidMain/kotlin/io/github/gycrosskit/livesdk/AndroidLiveImSource.kt',
    'live-core/src/commonTest/kotlin/io/github/gycrosskit/livesdk/LiveDiagnosticTest.kt',
    'live-kuikly/src/commonTest/kotlin/io/github/gycrosskit/livesdk/KuiklyLiveDiagnosticTest.kt',
    'live-core/src/androidUnitTest/kotlin/io/github/gycrosskit/livesdk/AndroidLiveImSourceTest.kt']]
classpath = os.pathsep.join(map(str, runtime))
subprocess.run(['java', '-cp', os.pathsep.join(map(str, compiler)), 'org.jetbrains.kotlin.cli.jvm.K2JVMCompiler',
                '-no-stdlib', '-no-reflect', '-jvm-target', '11', '-classpath', classpath,
                '-d', str(output / 'checks.jar'), *map(str, sources)], check=True)
result = subprocess.run(['java', '-cp', str(output / 'checks.jar') + os.pathsep + classpath,
                         'org.junit.runner.JUnitCore', 'io.github.gycrosskit.livesdk.LiveDiagnosticTest',
                         'io.github.gycrosskit.livesdk.KuiklyLiveDiagnosticTest',
                         'io.github.gycrosskit.livesdk.AndroidLiveImSourceTest'], capture_output=True, text=True)
text = result.stdout + result.stderr
(output / 'junit.log').write_text(text)
print(text, end='')
if result.returncode or not re.search(r'OK \([1-9][0-9]* tests?\)', text):
    raise SystemExit(result.returncode or 1)
