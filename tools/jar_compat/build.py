#!/usr/bin/env python3
"""构建宿主 CatVod 基类兼容 dex（assets/jar_compat.dex）。

背景：市场 jar 插件（okhttp/gson/zxing + JarSpiderBridge）与受保护用户 jar 都只引用
`com.github.catvod.crawler.Spider` / `SpiderDebug` 而不定义它们，原版 CatVod 宿主会
随 APK 提供这两个类。DsPlayer 没有，导致真实爬虫类（如 DMmodu）加载时
NoClassDefFoundError。该 dex 运行时与解密 dex 拼进同一个 DexClassLoader，父链上的
插件加载器提供 okhttp3 等依赖，故编译期用 stubs/ 下的签名桩即可。

用法：python tools/jar_compat/build.py
产物：android/app/src/main/assets/jar_compat.dex
"""
import os
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parent.parent
OUT_DEX = ROOT / "android/app/src/main/assets/jar_compat.dex"
WORK = ROOT / "build/jar_compat"


def find_android_sdk() -> Path:
    for env in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        p = os.environ.get(env)
        if p and Path(p).is_dir():
            return Path(p)
    for cand in (Path("e:/trae/android-sdk"), Path.home() / "AppData/Local/Android/Sdk"):
        if cand.is_dir():
            return cand
    raise SystemExit("Android SDK not found")


def main() -> int:
    sdk = find_android_sdk()
    android_jar = sdk / "platforms/android-36/android.jar"
    if not android_jar.is_file():
        raise SystemExit(f"missing {android_jar}")
    build_tools = sorted((sdk / "build-tools").iterdir())[-1]
    d8_jar = build_tools / "lib/d8.jar"

    if WORK.exists():
        shutil.rmtree(WORK)
    classes = WORK / "classes"
    dexout = WORK / "dex"
    classes.mkdir(parents=True)
    dexout.mkdir(parents=True)

    sources = [str(p) for p in (HERE / "stubs").rglob("*.java")]
    sources += [str(p) for p in (HERE / "src").rglob("*.java")]
    javac = shutil.which("javac")
    if not javac:
        raise SystemExit("javac not found in PATH")
    subprocess.run(
        [javac, "-encoding", "UTF-8", "-source", "8", "-target", "8",
         "-cp", str(android_jar), "-d", str(classes)] + sources,
        check=True,
    )

    # 仅把 crawler 包打进 dex（okhttp3 stub 只用于编译，运行时由插件加载器提供）
    crawler_dir = classes / "com/github/catvod/crawler"
    jar_path = WORK / "compat.jar"
    with zipfile.ZipFile(jar_path, "w", zipfile.ZIP_DEFLATED) as z:
        for f in crawler_dir.glob("*.class"):
            z.write(f, f.relative_to(classes).as_posix())

    subprocess.run(
        ["java", "-cp", str(d8_jar), "com.android.tools.r8.D8",
         "--release", "--lib", str(android_jar), "--min-api", "24",
         "--output", str(dexout), str(jar_path)],
        check=True,
    )
    dex = dexout / "classes.dex"
    if not dex.is_file():
        raise SystemExit("d8 produced no classes.dex")
    OUT_DEX.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(dex, OUT_DEX)
    print(f"wrote {OUT_DEX} ({OUT_DEX.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
