#!/usr/bin/env python3
"""Run the Docker item collectors against synthetic, local Unix-socket evidence."""

import argparse
from collections import Counter
import csv
import datetime
from http.server import BaseHTTPRequestHandler, HTTPServer
import json
import os
from pathlib import Path
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
from urllib.parse import urlsplit
import xml.etree.ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
CONTAINER = "a" * 64
NETWORK = "b" * 64
IMAGE = "sha256:" + "c" * 64
NAME = "audit-lab-app"
ZONE = datetime.timezone(datetime.timedelta(hours=9))


def evidence(weak, rootless=False, empty=False, device_only=False):
    health = None if weak else {"Test": ["CMD", "true"], "Interval": 30000000000}
    summary = {"Id": CONTAINER, "Names": ["/" + NAME], "Image": "audit-lab:local",
               "ImageID": IMAGE, "State": "running", "Status": "Up", "Ports": [],
               "NetworkSettings": {"Networks": {"bridge": {"NetworkID": NETWORK}}}}
    inspect = {
        "Id": CONTAINER, "Name": "/" + NAME,
        "Config": {"Hostname": NAME, "Image": "audit-lab:local", "Healthcheck": health},
        "State": {"Running": True, "Health": None if weak else {"Status": "healthy"}},
        "Mounts": ([{"Type": "bind", "Source": "/var/run/docker.sock",
                     "Destination": "/var/run/docker.sock", "RW": True, "Propagation": "rprivate"}]
                   if weak else [{"Type": "volume", "Name": "audit-lab-data",
                                  "Source": "/var/lib/docker/volumes/audit-lab-data/_data",
                                  "Destination": "/var/lib/audit-lab", "RW": True}]),
        "HostConfig": {
            "Privileged": weak, "ReadonlyRootfs": not weak,
            "SecurityOpt": ["no-new-privileges:false", "seccomp=unconfined"] if weak else ["no-new-privileges:true"],
            "CapAdd": [], "CapDrop": ["ALL"],
            "Devices": ([{"PathOnHost": "/dev/null", "PathInContainer": "/dev/audit-null",
                          "CgroupPermissions": "r"}] if device_only else []),
            "Memory": 0 if weak else 134217728, "PidsLimit": 0 if weak else 128,
            "CgroupParent": "", "Ulimits": [], "NetworkMode": "bridge",
            "PidMode": "", "IpcMode": "private", "UTSMode": "", "UsernsMode": "",
            "RestartPolicy": {"Name": "no" if weak else "unless-stopped", "MaximumRetryCount": 0},
        },
    }
    network = {"Id": NETWORK, "Name": "bridge", "Driver": "bridge", "Scope": "local",
               "Options": {"com.docker.network.bridge.default_bridge": "true",
                           "com.docker.network.bridge.enable_icc": str(weak).lower()}}
    version = {"Version": "28.5.2", "ApiVersion": "1.51", "MinAPIVersion": "1.41",
               "Experimental": weak, "Os": "linux", "Arch": "amd64"}
    insecure_cidrs = ["127.0.0.0/8"]
    if weak:
        insecure_cidrs.append("192.0.2.0/24")
    info = {"Name": "audit-lab", "Driver": "aufs" if weak else "overlay2",
            "ExperimentalBuild": weak,
            "LoggingDriver": "json-file" if weak else "syslog",
            "SecurityOptions": ["name=seccomp,profile=builtin"], "LiveRestoreEnabled": not weak,
            "CgroupDriver": "systemd", "CgroupVersion": "2",
            "RegistryConfig": {"InsecureRegistryCIDRs": insecure_cidrs}}
    if rootless:
        info["SecurityOptions"].append("name=rootless")
    routes = {"/version": version, "/info": info, "/containers/json": [] if empty else [summary],
            "/networks": [network], f"/networks/{NETWORK}": network,
            f"/networks/{NETWORK[:12]}": network, "/networks/bridge": network,
            "/images/audit-lab:local/json": {"Id": IMAGE, "Config": {"Healthcheck": health}}}
    if not empty:
        for container_id in (CONTAINER, CONTAINER[:12]):
            routes[f"/containers/{container_id}/json"] = inspect
    return routes


class UnixEvidenceServer(HTTPServer):
    address_family = socket.AF_UNIX

    def server_bind(self):
        self.socket.bind(self.server_address)
        self.server_name = "audit-lab"
        self.server_port = 0


class Handler(BaseHTTPRequestHandler):
    def log_message(self, *_):
        pass

    def send_evidence(self, include_body):
        path = re.sub(r"^/v[0-9.]+(?=/)", "", urlsplit(self.path).path)
        ping = path == "/_ping"
        known = ping or path in self.server.routes
        data = b"OK" if ping else json.dumps(
            self.server.routes.get(path, {"message": "Unsupported fixture read"})).encode()
        self.send_response(200 if known else 404)
        self.send_header("API-Version", "1.51")
        self.send_header("Content-Type", "text/plain" if ping else "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        if include_body:
            self.wfile.write(data)

    def do_GET(self):
        self.send_evidence(True)

    def do_HEAD(self):
        self.send_evidence(False)


COMMANDS = r"""#!/usr/bin/env bash
case "${0##*/}" in
  docker)
    if [[ "$1" == --host ]]; then
      [[ "$2" == "$DOCKER_HOST" ]] || exit 1
      shift 2
    fi
    case "$1 ${2:-}" in
      'context show') printf 'default\n' ;;
      'context inspect') printf '%s\n' "$DOCKER_HOST" ;;
      "exec $LAB_CONTAINER"| "exec ${LAB_CONTAINER:0:12}")
        [[ "$3" == cat && "$4" == /proc/1/status ]] || exit 1
        printf 'Uid:\t%s\t%s\t%s\t%s\n' "$LAB_UID" "$LAB_UID" "$LAB_UID" "$LAB_UID" ;;
      'ps '*|'version '*|'info '*|'inspect '*|'network ls'|'network inspect'|'image inspect')
        exec "$LAB_DOCKER" --host "$DOCKER_HOST" "$@" ;;
      *) exit 1 ;;
    esac ;;
  pgrep)
    [[ "$*" == '-x dockerd' ]] && printf '%s\n' "$LAB_PID" ;;
  ps)
    [[ "$*" == '-ef' ]] || exit 1
    printf 'root %s 1 0 00:00 ? 00:00:00 dockerd --icc=%s\n' "$LAB_PID" "$LAB_ICC" ;;
  ss)
    case "$*" in
      '-H -xlnp')
        printf 'u_str LISTEN 0 128 %s 1 * 0 users:(("dockerd",pid=%s,fd=3))\n' "$LAB_SOCKET" "$LAB_PID" ;;
      '-H -ltnp')
        printf 'LISTEN 0 128 127.0.0.1:%s 0.0.0.0:* users:(("dockerd",pid=%s,fd=4))\n' "$LAB_PORT" "$LAB_PID" ;;
      *) exit 1 ;;
    esac ;;
  stat)
    if [[ "$*" == "-c %u -- /proc/$LAB_PID" ]]; then
      printf '0\n'
    elif [[ "$1" == -Lc && "$2" == '%a|%u|%g|%U|%G|%F' ]]; then
      case "$4" in
        "$LAB_SOCKET") printf '660|0|999|root|docker|socket\n' ;;
        "$DOCKER_DAEMON_JSON") printf '%s|0|0|root|root|regular file\n' "$LAB_MODE" ;;
        "${DOCKER_DAEMON_JSON%/*}/") printf '755|0|0|root|root|directory\n' ;;
        *) exit 1 ;;
      esac
    else
      exec "$LAB_STAT" "$@"
    fi ;;
  cat)
    if [[ "$*" == "/proc/$LAB_PID/cgroup" ]]; then
      printf '0::/\n'
    else
      exec "$LAB_CAT" "$@"
    fi ;;
esac
"""


RUN_ITEMS = r"""
source "$1/collectors/docker/docker_env_common_v00.sh" || exit 1
source "$1/collectors/docker/docker_items.sh" || exit 1
source "$1/collectors/docker/docker_guidance.sh" || exit 1
docker_detect_environment
[[ "$docker_api_accessible" == true && "$running_containers" -eq "$LAB_EXPECTED_CONTAINERS" ]] || exit 1
RESULT_FILE="$2"
printf '<DOCKER_AUDIT_FIXTURE>\n' > "$RESULT_FILE"
while IFS=$'\t' read -r item prcc; do
    docker_run_item "$item" "$prcc" || exit 1
done < "$3"
docker_write_evidence_data || exit 1
printf '</DOCKER_AUDIT_FIXTURE>\n' >> "$RESULT_FILE"
"""


def run_profile(weak, work, output, commands, items, resolved, *,
                rootless=False, empty=False, device_only=False):
    name = work.name
    work.mkdir()
    config_path = work / "daemon.json"
    unix_path = str(work / "docker.sock")
    port = "2375" if weak else "2376"
    config = {"hosts": [f"unix://{unix_path}", f"tcp://127.0.0.1:{port}"],
              "log-level": "debug" if weak else "info", "icc": weak,
              "experimental": weak, "userland-proxy": weak}
    if not weak:
        config.update({"log-driver": "syslog", "log-opts": {"syslog-address": "tcp://192.0.2.10:514"},
                       "tlsverify": True})
        for option in ("tlscacert", "tlscert", "tlskey"):
            path = work / f"{option}.pem"
            path.write_text("Synthetic file-type evidence for audit test\n", encoding="utf-8")
            config[option] = str(path)
    config_path.write_text(json.dumps(config, indent=2), encoding="utf-8")
    config_path.chmod(0o600)
    env = os.environ.copy()
    for key in list(env):
        if key.startswith("DOCKER_") or key == "BASH_ENV":
            del env[key]
    env.update({"PATH": str(commands) + os.pathsep + env["PATH"],
                "DOCKER_CONFIG": str(work), "DOCKER_HOST": f"unix://{unix_path}",
                "DOCKER_DAEMON_JSON": str(config_path), "LAB_CONTAINER": CONTAINER,
                "LAB_UID": "0" if weak else "1000", "LAB_ICC": str(weak).lower(),
                "LAB_PORT": port, "LAB_MODE": "666" if weak else "644",
                "LAB_SOCKET": unix_path, "LAB_EXPECTED_CONTAINERS": "0" if empty else "1", **resolved})
    result = output / f"{name}-결과.xml"
    with UnixEvidenceServer(unix_path, Handler) as server, subprocess.Popen(
            ["dockerd-fixture", "-c", "import time; time.sleep(300)", f"--config-file={config_path}"],
            executable=sys.executable) as identity:
        server.routes = evidence(weak, rootless=rootless, empty=empty, device_only=device_only)
        env["LAB_PID"] = str(identity.pid)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            subprocess.run(["bash", "-c", RUN_ITEMS, "audit-lab", str(ROOT), str(result), str(items)],
                           cwd=work, env=env, check=True, timeout=120)
            if name == "양호설정":
                mounts = subprocess.check_output(
                    [resolved["LAB_DOCKER"], "--host", env["DOCKER_HOST"], "inspect",
                     "--type", "container", "--format",
                     '{{range .Mounts}}{{printf "%s -> %s\\n" .Source .Destination}}{{end}}', CONTAINER],
                    cwd=work, env=env, text=True, timeout=10,
                )
                (output / "docker-inspect-Mounts.txt").write_text(mounts, encoding="utf-8")
        finally:
            server.shutdown()
            worker.join()
            identity.terminate()
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    profiles = parser.add_mutually_exclusive_group()
    profiles.add_argument("--rootless", action="store_true", help="모의 Docker API에서 UCDOK05의 rootless 양호 분기만 검증")
    profiles.add_argument("--empty", action="store_true", help="컨테이너가 없는 모의 Docker 환경에서 검증")
    profiles.add_argument("--device-only", action="store_true", help="장치 매핑 한 건만 추가한 모의 환경에서 검증")
    args = parser.parse_args()
    output = (args.output or ROOT / "reports" / datetime.datetime.now(ZONE).strftime("audit_lab_%Y%m%d_%H%M%S_%f")).resolve()
    resolved = {f"LAB_{name.upper()}": shutil.which(name) for name in ("docker", "stat", "cat")}
    if not all(resolved.values()) or not shutil.which("jq"):
        parser.error("docker CLI, stat, cat, jq가 필요합니다.")
    with (ROOT / "manifests/docker-ucdok.tsv").open(encoding="utf-8") as source:
        items = [(row[3], row[4], row[5]) for row in csv.reader(source, delimiter="\t") if len(row) > 5 and row[2].isdigit()]
    if not items:
        parser.error("TSV에 검증할 진단 항목이 없습니다.")
    rootless_item = next((row for row in items if row[0] == "UCDOK05"), None)
    if args.rootless and rootless_item is None:
        parser.error("rootless 모의 검증에는 기준 TSV의 UCDOK05 항목이 필요합니다.")
    output.mkdir(parents=True, exist_ok=False)
    result_rows = []
    with tempfile.TemporaryDirectory(prefix="docker-audit-lab-") as temporary:
        scratch = Path(temporary)
        bin_dir = scratch / "bin"
        bin_dir.mkdir()
        shim = bin_dir / "fixture-command"
        shim.write_text(COMMANDS, encoding="utf-8")
        shim.chmod(0o700)
        for name in ("docker", "ps", "pgrep", "ss", "stat", "cat"):
            (bin_dir / name).symlink_to(shim.name)
        selected = scratch / "items.tsv"
        if args.rootless:
            code, prcc, _ = rootless_item
            selected.write_text(f"{code}\t{prcc}\n", encoding="utf-8")
            xml = run_profile(False, scratch / "rootless", output, bin_dir, selected, resolved, rootless=True)
            subprocess.run([sys.executable, ROOT / "tools/validate_docker_xml.py", xml, code, "--require-evidence"], check=True)
            item = ET.parse(xml).getroot().find(prcc)
            if item is None or (item.findtext("RESULT"), item.findtext("STATUS")) != ("Y", "100"):
                raise SystemExit("rootless 모의 증적의 UCDOK05 예상 판정 Y/100 불일치")
            print(item.findtext("RESULT_COMMENT"))
            print(xml)
            return
        selected.write_text("".join(f"{code}\t{prcc}\n" for code, prcc, _ in items), encoding="utf-8")
        codes = ",".join(code for code, _, _ in items)
        if args.empty or args.device_only:
            profile = "컨테이너없음" if args.empty else "장치연결"
            xml = run_profile(False, scratch / profile, output, bin_dir, selected, resolved,
                              empty=args.empty, device_only=args.device_only)
            subprocess.run([sys.executable, ROOT / "tools/validate_docker_xml.py", xml, codes,
                            "--require-evidence"], check=True)
            print(xml)
            return
        for weak, subdir in ((False, "양호설정"), (True, "취약설정")):
            xml = run_profile(weak, scratch / subdir, output, bin_dir, selected, resolved)
            subprocess.run([sys.executable, ROOT / "tools/validate_docker_xml.py", xml, codes, "--require-evidence"], check=True)
            result_rows.append({item.findtext("FILECODE").strip(): (
                item.findtext("RESULT").strip(), item.findtext("STATUS").strip(),
                item.findtext("RESULT_COMMENT").strip()) for item in ET.parse(xml).getroot()
                                if item.find("FILECODE") is not None})
    with (output / "항목별-판정.tsv").open("w", encoding="utf-8", newline="") as file:
        writer = csv.writer(file, delimiter="\t")
        writer.writerow(["항목", "PRCC", "점검명", "양호설정 RESULT", "STATUS", "결과 설명",
                         "취약설정 RESULT", "STATUS", "결과 설명"])
        for code, prcc, title in items:
            writer.writerow([code, prcc, title, *result_rows[0][code], *result_rows[1][code]])
    for title, results in zip(("양호설정", "취약설정"), result_rows):
        count = Counter(row[0] for row in results.values())
        print(f"{title}: 양호={count['Y']}, 취약={count['N']}, 인터뷰·기타={len(results) - count['Y'] - count['N']}")
    print(output)


if __name__ == "__main__":
    main()
