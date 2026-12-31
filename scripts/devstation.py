#!/opt/devstation/bin/python -I
"""Single-user DevStation diagnostics and Remote Control recovery."""
import argparse
import json
import os
import re
import shutil
import stat
import subprocess
import sys
import threading
import time
from http.server import BaseHTTPRequestHandler, HTTPServer
from pathlib import Path
from urllib.request import urlopen

from websockets.exceptions import WebSocketException
from websockets.sync.client import unix_connect

home = Path.home()
codex = Path(os.environ.get("CODEX_HOME", home / ".codex"))
intent = codex / ".agent-devstation-remote-control-enabled"
socket = codex / "app-server-control/app-server-control.sock"
monitor_dir = Path("/run/agent-devstation/monitor")
heartbeat = monitor_dir / "heartbeat"
lib = Path("/usr/local/lib/agent-devstation")
native_codex = "/opt/codex/packages/standalone/current/bin/codex"
cluster_tools = "kubectl helm kustomize kubectx kubens argocd talosctl yq jq".split()
usage = {
    "status": "status",
    "doctor": "doctor",
    "cleanup": "cleanup",
    "sdk": "sdk list | install NAME VERSION | remove NAME | reset NAME\n"
           "               NAME = python, node, dotnet, java, go, rust",
    "tools": "tools list | install docker|ffmpeg",
    "codex": "codex status | start | stop | restart",
    "claude": "claude status",
    "update": "update [--check]",
    "repos": "repos [list] [--paths]                (alias: devstation projects)\n"
             "devstation repos clone URL|OWNER/REPO [NAME]\n"
             "devstation repos open NAME [COMMAND ...]\n"
             "devstation repos path NAME",
    "worktree": "worktree REPO BRANCH",
    "validate": "validate CHART [helm flags...]",
    "checkpoint": "checkpoint PROJECT SUMMARY",
    "resume": "resume [PROJECT]",
    "verify": "verify PROJECT OWNER/REPO PR ARGO_APP NAMESPACE DEPLOYMENT HTTPS_URL",
    "retry": "retry PROJECT",
}


def remote_status():
    try:
        # Path.is_socket() also returns False when the directory is unreadable.
        if not stat.S_ISSOCK(socket.stat().st_mode):
            return "offline"
        with unix_connect(str(socket), open_timeout=3, close_timeout=1) as client:
            client.send(json.dumps({"id": 1, "method": "initialize", "params": {
                "clientInfo": {"name": "devstation", "version": "1.0"},
                "capabilities": {"experimentalApi": True}}}))
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                reply = json.loads(client.recv(timeout=3))
                if "error" in reply:
                    return "unknown"
                if reply.get("id") == 1:
                    client.send(json.dumps({"method": "initialized"}))
                    client.send(json.dumps({"method": "remoteControl/status/read", "id": 2}))
                elif reply.get("id") == 2:
                    status = reply["result"]["status"]
                    return status if status in ("connected", "connecting", "disabled", "errored") else "unknown"
    except (FileNotFoundError, ConnectionRefusedError):
        return "offline"
    except (OSError, WebSocketException, ValueError, KeyError, TypeError, AttributeError):
        return "unknown"
    return "unknown"


def check(*command, timeout=10):
    try:
        return subprocess.run(command, timeout=timeout, stdin=subprocess.DEVNULL,
                              stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def volumes():
    for label, path in [("home", home), ("workspaces", home / "workspaces"),
                        ("cache", Path("/var/cache/devstation")), ("tmp", Path("/tmp"))]:
        try:
            usage = shutil.disk_usage(path)
        except OSError as error:
            # Running the image without the optional cache volume is supported.
            if label == "cache" and isinstance(error, FileNotFoundError):
                continue
            yield label, None
        else:
            yield label, usage.used / max(1, usage.used + usage.free)


def sandbox():
    return check("codex", "sandbox", "-c", 'sandbox_mode="read-only"', "/bin/true")


def kubectl_probe(*args):
    # Discovery and authorization only. Do not fetch objects or echo kubectl errors.
    try:
        result = subprocess.run(["kubectl", "--request-timeout=5s", *args], timeout=7,
                                stdin=subprocess.DEVNULL, capture_output=True, text=True, errors="replace")
    except (OSError, subprocess.TimeoutExpired):
        return "unavailable", ""
    if result.returncode == 0:
        return "ok", result.stdout
    # kubectl can return valid resource names even when another API group fails.
    if result.stdout.split()[:1] == ["no"] or "forbidden" in result.stderr.lower():
        return "denied", result.stdout
    return "unavailable", result.stdout


def optional_apis():
    discovery, names = kubectl_probe("api-resources", "--namespaced=true", "-o", "name")
    resources = set(names.splitlines())
    for label, resource, namespace in [
        ("Argo CD applications", "applications.argoproj.io", os.getenv("DEVSTATION_ARGOCD_NAMESPACE", "argocd")),
        ("Longhorn volumes", "volumes.longhorn.io", os.getenv("DEVSTATION_LONGHORN_NAMESPACE", "longhorn-system")),
    ]:
        if resource not in resources:
            yield label, "API not detected" if discovery == "ok" else f"discovery {discovery}"
        else:
            access, _ = kubectl_probe("auth", "can-i", "list", resource, f"--namespace={namespace}")
            detail = {"ok": "list allowed", "denied": "list denied", "unavailable": "permission check unavailable"}
            yield label, f"API detected, {detail[access]} in {namespace}"


def doctor():
    status = remote_status()
    print("Remote Control", status, "(requested)" if intent.exists() else "(optional)")
    good = not intent.exists() or status == "connected"
    for label, ratio in volumes():
        if ratio is None:
            print(f"{label:20} storage check failed")
            good = False
            continue
        print(f"{label:20} {ratio:.0%} used")
        good &= ratio < 0.9
    checks = {"Codex sandbox": sandbox(), "GitHub": check("gh", "auth", "status"),
              "Toolchain": all(shutil.which(x) for x in cluster_tools)}
    if os.getenv("KUBECONFIG") or (home / ".kube/config").exists():
        checks["Kubernetes"] = check("kubectl", "--request-timeout=5s", "get", "--raw=/version")
    for name in ("node", "pnpm", "python3", "uv", "gh"):
        print(f"{name:20}", shutil.which(name) or "missing")
    for label, passed in checks.items():
        print(f"{label:20}", "OK" if passed else "FAILED")
    if checks.get("Kubernetes"):
        for label, detail in optional_apis():
            print(f"{label:20}", detail, "(optional)")
    print("Checkpoints", home / ".local/state/devstation")
    return int(not (good and all(checks.values())))


def recover():
    # Invoke the native start so a concurrent user stop cannot recreate the intent file.
    try:
        result = subprocess.run([native_codex, "remote-control", "start"], capture_output=True,
                                text=True, timeout=45, errors="replace")
    except (OSError, subprocess.TimeoutExpired):
        return "runtime"
    if result.returncode == 0:
        return "started"
    message = (result.stdout + result.stderr).lower()
    for category, terms in {"quota": ("usage limit", "rate limit", "429"),
                            "authentication": ("login", "sign in", "unauthorized", "401"),
                            "storage": ("no space left", "disk full"),
                            "sandbox": ("bubblewrap", "user namespaces")}.items():
        if any(term in message for term in terms):
            return category
    return "runtime"


class MetricsHandler(BaseHTTPRequestHandler):
    timeout = 3

    def log_message(self, *args):
        pass  # Never log request paths or headers.

    def do_GET(self):
        if self.path != "/metrics":
            self.send_error(404)
            return
        body = self.server.payload
        self.send_response(200)
        self.send_header("Content-Type", "text/plain; version=0.0.4; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)


def metrics_server(address=("0.0.0.0", 9090)):
    if os.getenv("DEVSTATION_METRICS") != "true":
        return None
    try:
        server = HTTPServer(address, MetricsHandler)
        server.payload = b""
        threading.Thread(target=server.serve_forever, daemon=True).start()
        return server
    except OSError:
        print("Metrics listener unavailable, continuing Remote Control monitoring", file=sys.stderr, flush=True)
        return None


def metrics_payload(wanted, status, timestamp, sandbox_ready, retries, recoveries):
    # Only numerical values and fixed labels. Scrapes never invoke external commands.
    lines = []
    for name, value, description in (
        ("remote_requested", wanted, "Whether Codex Remote Control is requested."),
        ("remote_connected", None if status == "unknown" else status == "connected",
         "Whether Codex Remote Control is connected, when known."),
        ("remote_probe_error", status == "unknown", "Whether the Remote Control status check failed."),
        ("monitor_timestamp_seconds", timestamp, "Unix time of the last monitor update."),
        ("sandbox_ready", sandbox_ready, "Whether the last Codex sandbox check succeeded."),
        ("consecutive_retries", retries, "Recovery attempts since the last connection or stop."),
    ):
        lines.extend([f"# HELP devstation_{name} {description}", f"# TYPE devstation_{name} gauge"])
        if value is not None:
            lines.append(f"devstation_{name} {int(value)}")
    readings = list(volumes())
    lines.append("# HELP devstation_storage_probe_error Whether the filesystem usage check failed.")
    lines.append("# TYPE devstation_storage_probe_error gauge")
    for name, ratio in readings:
        lines.append(f'devstation_storage_probe_error{{volume="{name}"}} {int(ratio is None)}')
    lines.append("# HELP devstation_storage_used_ratio Fraction of available filesystem capacity in use.")
    lines.append("# TYPE devstation_storage_used_ratio gauge")
    for name, ratio in readings:
        if ratio is not None:
            lines.append(f'devstation_storage_used_ratio{{volume="{name}"}} {ratio:.5f}')
    for event, description in (
        ("last_run", "Unix time when the most recent cleanup attempt started."),
        ("next_run", "Unix time of the next scheduled cleanup."),
    ):
        metric = f"devstation_cleanup_{event}_timestamp_seconds"
        lines.extend([f"# HELP {metric} {description}", f"# TYPE {metric} gauge"])
        cutoff = timestamp if event == "next_run" else 0
        for cleanup in ("codex_packages", "docker_images", "cache"):
            try:
                marker = (monitor_dir / f"cleanup-{cleanup}-{event}").lstat()
            except OSError:
                continue
            if stat.S_ISREG(marker.st_mode) and marker.st_mtime > cutoff:
                lines.append(f'{metric}{{cleanup="{cleanup}"}} {int(marker.st_mtime)}')
    lines.append("# HELP devstation_recovery_total Remote Control recovery attempts by result.")
    lines.append("# TYPE devstation_recovery_total counter")
    for result, count in recoveries.items():
        lines.append(f'devstation_recovery_total{{result="{result}"}} {count}')
    return ("\n".join(lines) + "\n").encode()


def monitor():
    server = metrics_server()
    recoveries = dict.fromkeys(("started", "authentication", "quota", "storage", "sandbox", "runtime"), 0)
    next_probe = 0
    sandbox_ready = False
    failures = 0
    previous = None
    misses = 0
    next_retry = 0
    while True:
        now = time.monotonic()
        heartbeat.touch()
        wanted = intent.exists()
        status = remote_status()
        if status != previous:
            print("Remote Control", status, flush=True)
            previous = status
        misses = misses + 1 if wanted and status in ("offline", "errored", "disabled") else 0
        if not wanted or status == "connected":
            failures = next_retry = 0
        elif misses >= 2 and now >= next_retry and intent.exists():
            result = recover()
            recoveries[result] += 1
            failures += 1
            delay = min(1800, 30 * 2 ** min(failures, 6))
            if result in ("authentication", "quota"):
                delay = 1800
            next_retry = time.monotonic() + delay
            print(f"Remote recovery {result}, next retry in {delay}s if needed", flush=True)
        if server:
            if now >= next_probe:
                sandbox_ready = sandbox()
                next_probe = now + 600
            server.payload = metrics_payload(wanted, status, time.time(),
                                             sandbox_ready, failures, recoveries)
        time.sleep(30)


def run(*command, timeout=None):
    try:
        return subprocess.run(command, timeout=timeout).returncode
    except subprocess.TimeoutExpired:
        print(f"{command[0]} timed out", file=sys.stderr)
        return 124
    except OSError as exc:
        print(exc, file=sys.stderr)
        return 1


def codex_status():
    run("codex", "--version")
    print("Remote Control", remote_status(), "(requested)" if intent.exists() else "(optional)")


def checkouts(root):
    # A checkout is one project. Stop at its root instead of scanning its files.
    # Linked worktrees have a .git file rather than a directory.
    for directory, dirs, files in os.walk(root):
        folder = Path(directory)
        if folder != root and (".git" in dirs or ".git" in files):
            dirs.clear()
            name = str(folder.relative_to(root))
            if name.isprintable() and check("git", "-C", folder, "rev-parse", "--show-toplevel"):
                yield name, folder
        else:
            dirs[:] = [d for d in dirs if d not in (".git", "node_modules", ".venv", "lost+found")]


def repos(args):
    parser = argparse.ArgumentParser(prog="devstation repos", description="Manage Git checkouts in ~/workspaces.")
    parser.add_argument("--paths", action="store_true", help="Print only absolute paths")
    commands = parser.add_subparsers(dest="action")
    listing = commands.add_parser("list", help="List checkout names and absolute paths")
    listing.add_argument("--paths", action="store_true", default=argparse.SUPPRESS,
                         help="Print only absolute paths")
    clone = commands.add_parser("clone", help="Clone a Git URL or GitHub OWNER/REPO")
    clone.add_argument("source")
    clone.add_argument("name", nargs="?", help="Override the folder name")
    path = commands.add_parser("path", help="Print one checkout's absolute path")
    path.add_argument("name")
    launch = commands.add_parser("open", help="Start a shell or command in a checkout")
    launch.add_argument("name")
    launch.add_argument("command", nargs=argparse.REMAINDER)
    options = parser.parse_args(args)
    root = home / "workspaces"

    if options.action == "clone":
        source = options.source.rstrip("/")
        if re.fullmatch(r"[\w-]+/[\w.-]+", source):
            source = f"https://github.com/{source.removesuffix('.git')}.git"
        name = options.name if options.name is not None else source.rsplit("/", 1)[-1].removesuffix(".git")
        if (not name.isprintable() or not name.strip() or "/" in name or name.startswith("-")
                or name in (".", "..", ".git", ".worktrees", "node_modules", ".venv", "lost+found")):
            parser.error("Choose a single folder name under ~/workspaces.")
        folder = root / name
        # Reserve the name even for Git, which otherwise accepts an existing empty folder.
        try:
            folder.mkdir()
        except FileExistsError:
            parser.error(f"{folder} already exists. Choose another name.")
        except OSError as exc:
            parser.error(str(exc))
        result = run("git", "clone", "--", source, folder)
        if result:
            try:
                folder.rmdir()  # Never delete files left by a partial checkout.
            except OSError:
                pass
            return result
        print(folder)
        return 0

    folders = dict(sorted(checkouts(root), key=lambda item: item[0].casefold()))
    if options.action in (None, "list"):
        if options.paths:
            for folder in folders.values():
                print(folder)
        elif not folders:
            print("No repositories yet. Run devstation repos clone OWNER/REPO.")
        else:
            width = max(len("REPO"), max(map(len, folders)))
            print(f"{'REPO':<{width}}  PATH")
            for name, folder in folders.items():
                print(f"{name:<{width}}  {folder}")
        return 0

    folder = folders.get(options.name)
    if folder is None:
        parser.error(f"No checkout named {options.name}. Run devstation repos to list them.")
    if options.action == "path":
        print(folder)
        return 0
    command = options.command or ["bash"]
    try:
        os.chdir(folder)
        os.environ["PWD"] = str(folder)
        os.execvp(command[0], command)
    except OSError as exc:
        parser.error(str(exc))


def main(args):
    if args and args[0] == "help":
        args = [*args[1:], "--help"]
    if not args or args in (["--help"], ["-h"]):
        for line in usage.values():
            print("devstation", line)
        print("\nRun devstation COMMAND --help for command usage.")
        return 0
    # Let argparse handle repo help. A flag after 'open NAME' belongs to the launched program.
    if args and args[0] in ("repos", "projects"):
        return repos(args[1:])
    if args[0] in usage and any(arg in ("--help", "-h") for arg in args[1:]):
        print("devstation", usage[args[0]])
        return 0
    if args == ["monitor"]:
        return monitor()
    if args == ["doctor"]:
        return doctor()
    if args == ["status"]:
        print("Workstation", "ready" if check(lib / "healthcheck.sh", "--live") else "not ready")
        print("Editor", "enabled" if shutil.which("code-server") else "off")
        codex_status()
        run("claude", "--version")
        return run(lib / "install-sdks.sh", "list")
    if len(args) >= 2 and args[0] == "sdk" and args[1] in ("list", "install", "remove", "reset"):
        return run(lib / "install-sdks.sh", *args[1:])
    if args == ["tools", "list"]:
        for name in [*cluster_tools, "docker", "ffmpeg", "ffprobe", "gh", "uv", "code-server",
                     "dig", "ip", "nc", "openssl", "envsubst", "file", "lsof", "strace",
                     "magick", "pdfinfo", "tini"]:
            print(f"{name:16}", shutil.which(name) or "off")
        return 0
    if args == ["tools", "install", "ffmpeg"]:
        return run(lib / "install-ffmpeg.sh", "--enable-user")
    if args == ["tools", "install", "docker"]:
        if not check(lib / "cleanup-docker-images.sh", "--running"):
            print("Docker requires daily image cleanup. Set AGENT_DEVSTATION_DOCKER_CLI_ENABLED=true "
                  "and a dedicated DOCKER_HOST in the deployment, then recreate the workstation.", file=sys.stderr)
            return 2
        return run("env", "AGENT_DEVSTATION_DOCKER_CLI_ENABLED=true", lib / "install-docker-cli.sh")
    if args == ["codex", "status"]:
        codex_status()
        return 0
    if len(args) == 2 and args[0] == "codex" and args[1] in ("start", "stop", "restart"):
        if args[1] == "restart" and remote_status() != "offline":
            # Only an explicit stop should clear the user's recovery preference.
            result = run(native_codex, "remote-control", "stop", timeout=60)
            if result:
                return result
        action = "stop" if args[1] == "stop" else "start"
        return run("codex", "remote-control", action, timeout=60)
    if args == ["claude", "status"]:
        run("claude", "--version")
        return run("claude", "auth", "status", timeout=15)
    if args == ["cleanup"]:
        return run(lib / "cleanup-codex-packages.sh", "--once") or run(lib / "maintenance.sh", "--once")
    if args in (["update"], ["update", "--check"]):
        # The deployment owns the image. Never mount a Docker socket or edit the cluster.
        if args == ["update"]:
            result = run(lib / "install-sdks.sh", "update")
            if result:
                return result
        print("Image revision", os.getenv("DEVSTATION_REVISION", "local build"))
        print("Use docker compose up -d on the host or upgrade the Helm release to update the image.")
        try:
            with urlopen("https://api.github.com/repos/Sublevate/agent-devstation/commits/main", timeout=15) as response:
                upstream = json.load(response)["sha"]
        except (OSError, KeyError, ValueError) as error:
            print(f"Could not check upstream revision: {error}", file=sys.stderr)
            return 1
        print("Upstream main", upstream)
        return 0
    return run(lib / "gitops.sh", *args)


if __name__ == "__main__":
    if os.geteuid() == 0:
        os.execv("/usr/sbin/gosu" if Path("/usr/sbin/gosu").exists() else "/usr/bin/gosu",
                 ["gosu", "dev", "/usr/local/bin/devstation", *sys.argv[1:]])
    sys.stdout.reconfigure(line_buffering=True)
    sys.exit(main(sys.argv[1:]))
