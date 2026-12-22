"""GitHub 的完整版。通过 scripts/make_release.sh 选择正式发行或本地演练。"""
import argparse
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile


BUNDLE_ID = "app.pomelo.cleaner"
AUTOMATION = Path("Resources/DeveloperID.entitlements")
WIDGET = Path("Resources/Widgets/DafeiyuWidgets.entitlements")
CLI_PATH = "Contents/Helpers/dafeiyu"
FAN_PATH = "Contents/Library/HelperTools/DafeiyuFanHelper"
WIDGET_PATH = "Contents/PlugIns/DafeiyuWidgets.appex"
# 内层先签。风扇服务和 App 通过 XPC 双向检查标识和 Team ID。
COMPONENTS = [
    (WIDGET_PATH, BUNDLE_ID + ".widgets", WIDGET),
    (CLI_PATH, BUNDLE_ID + ".cli", AUTOMATION),
    (FAN_PATH, BUNDLE_ID + ".fanhelper", None),
    (".", BUNDLE_ID, AUTOMATION),
]


def require(condition, message):
    if not condition:
        raise RuntimeError(message)


def run(*args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def output(*args, **kwargs):
    return run(*args, stdout=subprocess.PIPE, **kwargs).stdout


def info(bundle):
    return plistlib.loads((bundle / "Contents/Info.plist").read_bytes())


def select_identity(team):
    # 用指纹签名，避免同名、多个团队或证书更新时选错证书。
    listing = output("security", "find-identity", "-v", "-p", "codesigning").decode()
    matches = set(re.findall(
        rf'(?m)^\s*\d+\)\s+([0-9A-Fa-f]{{40}})\s+"Developer ID Application: [^"\n]+ \({team}\)"\s*$',
        listing,
    ))
    require(len(matches) == 1,
            f"团队 {team} 找到 {len(matches)} 个有效的 Developer ID Application 身份，需要且只能有一个。")
    return matches.pop()


def sign_app(app, identity):
    stamp = "--timestamp" if identity != "-" else "--timestamp=none"
    for path, identifier, entitlements in COMPONENTS:
        extra = ["--entitlements", entitlements] if entitlements else []
        run("codesign", "--force", "--sign", identity, stamp, "--options", "runtime",
            "--identifier", identifier, *extra, app / path)


def verify_app(app, team, version, build):
    for path, identifier, entitlements in COMPONENTS:
        component = app / path
        binary = component
        if component.suffix in (".app", ".appex"):
            metadata = info(component)
            require(metadata["CFBundleIdentifier"] == identifier
                    and metadata["CFBundleShortVersionString"] == version
                    and metadata["CFBundleVersion"] == build, f"{identifier} 的标识或版本不匹配")
            binary = component / "Contents/MacOS" / metadata["CFBundleExecutable"]
        require(os.access(binary, os.X_OK), f"不可执行：{binary}")
        require(set(output("lipo", "-archs", binary).split()) == {b"arm64", b"x86_64"},
                f"{identifier} 不是 Apple Silicon 和 Intel 通用版")
        for line in output("strings", "-a", binary).splitlines():
            require(b"/Users/" not in line or line.startswith(b"/Users/Shared"), f"{identifier} 含有本机路径")
        run("codesign", "--verify", "--strict", "--all-architectures", component)
        for arch in ("arm64", "x86_64"):
            desc = run("codesign", "--display", "--verbose=4", "--arch", arch, "--entitlements", "-",
                       "--xml", component, capture_output=True)
            signature = desc.stderr.decode()
            require(f"Identifier={identifier}" in signature.splitlines()
                    and re.search(r"(?m)^CodeDirectory .*flags=.*\bruntime\b", signature),
                    f"{identifier} ({arch}) 缺少强化运行时或标识错误")
            expected = plistlib.loads(entitlements.read_bytes()) if entitlements else {}
            actual = plistlib.loads(desc.stdout) if desc.stdout else {}
            require(actual == expected and "com.apple.security.get-task-allow" not in actual,
                    f"{identifier} ({arch}) 权限不匹配")
            if team:
                require(f"TeamIdentifier={team}" in signature.splitlines()
                        and "Authority=Developer ID Application:" in signature and "Timestamp=" in signature,
                        f"{identifier} ({arch}) 缺少目标开发者签名或可信时间戳")
            else:
                require("Signature=adhoc" in signature, f"{identifier} 演练必须使用临时签名")
        print(f"  {identifier}  arm64 + x86_64，签名和权限已验证", flush=True)
    run("codesign", "--verify", "--deep", "--strict", "--all-architectures", app)


def check_cli(app, version):
    cli = app / CLI_PATH
    require(json.loads(output(cli, "version", "--json", timeout=15))["version"] == version,
            "命令行版本与主程序不一致")
    requests = [
        {"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": {
            "protocolVersion": "2025-11-25", "capabilities": {},
            "clientInfo": {"name": "dafeiyu-self-test", "version": "1"}}},
        {"jsonrpc": "2.0", "method": "notifications/initialized"},
        {"jsonrpc": "2.0", "id": 2, "method": "tools/list"},
    ]
    data = "".join(json.dumps(item) + "\n" for item in requests).encode()
    hello, listing = map(json.loads, output(cli, "mcp", input=data, timeout=15).splitlines())
    tools = listing["result"]["tools"]
    require(hello["result"]["serverInfo"]["version"] == version and tools, "MCP 自检失败")
    print(f"命令行与 MCP 自检通过，列出 {len(tools)} 个工具", flush=True)


def notarize(archive, target, profile, logs):
    # 单独提交再等待，超时或中断后仍可凭 submission id 查询。只使用钥匙串配置名。
    kind = target.suffix[1:]
    command = ["xcrun", "notarytool"]
    auth = ["--keychain-profile", profile]

    def request(action, value):
        result = subprocess.run([*command, action, value, *auth, "--output-format", "json"],
                                stdout=subprocess.PIPE)
        (logs / f"{kind}-{action}.json").write_bytes(result.stdout)
        result.check_returncode()
        return json.loads(result.stdout)

    print(f"提交 {archive.name} 公证", flush=True)
    submission = request("submit", archive)["id"]
    print(f"等待 Apple 审核 {submission}", flush=True)
    try:
        result = request("wait", submission)
        require(result["status"] == "Accepted", f"公证未通过：{result['status']}，请检查 {logs}")
    finally:
        log = logs / f"{kind}-notary.json"
        if subprocess.run([*command, "log", submission, log, *auth]).returncode:
            print(f"公证日志暂不可用，稍后可用 notarytool log {submission} 查询", file=sys.stderr)
    run("xcrun", "stapler", "staple", target)
    run("xcrun", "stapler", "validate", target)


def package(stage, pending, logs, version, build, team, profile):
    identity = select_identity(team) if team else "-"
    print(f"构建 {version} ({build})，日志位于 {logs}", flush=True)
    with (logs / "build.log").open("wb") as log:
        run("./scripts/build_app.sh", "--assemble", stage,
            env=dict(os.environ, UNIVERSAL="1"), stdout=log, stderr=subprocess.STDOUT)
    app = stage / "Dafeiyu.app"
    sign_app(app, identity)
    verify_app(app, team, version, build)
    check_cli(app, version)
    if team:
        submission = stage / "submit.zip"
        run("ditto", "-c", "-k", "--keepParent", app, submission)
        notarize(submission, app, profile, logs)
        run("spctl", "--assess", "--type", "execute", "--verbose=2", app)

    # ZIP 本身不能 stapling。必须将附有票据的 App 重新装入最终的 ZIP 和 DMG。
    name = "Dafeiyu" if team else "Dafeiyu-PREFLIGHT"
    archive = pending / f"{name}.zip"
    disk = pending / f"{name}.dmg"
    run("ditto", "-c", "-k", "--keepParent", app, archive)
    restored = stage / "restored"
    run("ditto", "-x", "-k", archive, restored)
    verify_app(restored / app.name, team, version, build)
    if team:
        run("xcrun", "stapler", "validate", restored / app.name)

    source = stage / "image"
    source.mkdir()
    app.rename(source / app.name)
    (source / "Applications").symlink_to("/Applications")
    volume = f"大肥鱼管家 {version}" if team else f"Dafeiyu {version} PREFLIGHT"
    run("hdiutil", "create", "-volname", volume, "-srcfolder", source, "-format", "UDZO", disk)
    if team:
        run("codesign", "--sign", identity, "--timestamp", "--identifier", BUNDLE_ID + ".dmg", disk)
        run("codesign", "--verify", "--strict", disk)
        notarize(disk, disk, profile, logs)
        run("codesign", "--verify", "--strict", disk)
        run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature",
            "--verbose=2", disk)
    run("hdiutil", "verify", disk)
    sums = output("shasum", "-a", "256", disk.name, archive.name, cwd=pending)
    (pending / "SHA256SUMS.txt").write_bytes(sums)
    run("shasum", "-a", "256", "-c", "SHA256SUMS.txt", cwd=pending)


def main():
    parser = argparse.ArgumentParser(prog="./scripts/make_release.sh", allow_abbrev=False,
                                     description="无参数沿用本地打包方式，不执行公证。")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--preflight", action="store_true", help="临时签名演练，不使用开发者身份，不提交公证")
    mode.add_argument("--developer-id", action="store_true", help="正式签名并公证，需设置 TEAM_ID 和 NOTARY_PROFILE")
    args = parser.parse_args()
    team = profile = None
    if args.developer_id:
        team = os.getenv("TEAM_ID", "")
        profile = os.getenv("NOTARY_PROFILE", "").strip()
        if not re.fullmatch(r"[A-Z0-9]{10}", team) or not profile or profile.startswith("-"):
            parser.error("请设置 10 位 TEAM_ID 和 notarytool 的钥匙串配置名 NOTARY_PROFILE。")

    metadata = plistlib.loads(Path("Resources/Info.plist").read_bytes())
    version = metadata["CFBundleShortVersionString"]
    build = metadata["CFBundleVersion"]
    root = Path("build") / ("developer-id" if team else "developer-id-preflight")
    root.mkdir(parents=True, exist_ok=True)
    workspace = Path(tempfile.mkdtemp(prefix=f"{version}-{build}-", dir=root)).resolve()
    logs = workspace / "logs"
    logs.mkdir()
    pending = workspace / ".pending"
    final = workspace / ("release" if team else "check")
    try:
        pending.mkdir()
        with tempfile.TemporaryDirectory(dir=workspace) as stage:
            package(Path(stage), pending, logs, version, build, team, profile)
        pending.rename(final)
    except Exception as error:
        (logs / "failure.txt").write_text(str(error) + "\n")
        sys.exit(f"打包失败：{error}\n日志：{logs}")
    print("正式签名及公证完成" if team else "演练通过（临时签名，未经公证，请勿发布）")
    print(final)


if __name__ == "__main__":
    main()
