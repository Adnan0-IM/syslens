#!/usr/bin/env bash
# End-to-end smoke test for a compiled SysLens binary.
# Requires python3 (used only to validate the JSON output).
set -euo pipefail

bin="${1:-./syslens}"
if [[ ! -x "$bin" ]]; then
    echo "smoke: binary not found or not executable: $bin" >&2
    exit 1
fi
bin="$(cd "$(dirname "$bin")" && pwd)/$(basename "$bin")"

exec python3 - "$bin" <<'PY'
import json
import os
import re
import subprocess
import sys
import time

binary = sys.argv[1]
TIMESTAMP = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}Z$")


def fail(message):
    raise SystemExit(f"smoke: {message}")


def run(*args):
    result = subprocess.run([binary, *args], text=True, capture_output=True)
    return result


def check_warning_only_stderr(stderr, context):
    for line in stderr.splitlines():
        if not line.startswith("syslens: warning: "):
            fail(f"{context}: unexpected stderr line: {line!r}")


def expect_ok(*args):
    result = run(*args)
    if result.returncode != 0:
        fail(f"{' '.join(args)}: exit {result.returncode}: {result.stderr!r}")
    check_warning_only_stderr(result.stderr, " ".join(args))
    return result


def parse_json(*args):
    result = expect_ok(*args)
    if not result.stdout.endswith("\n"):
        fail(f"{' '.join(args)}: JSON output lacks a trailing newline")
    lines = result.stdout.splitlines()
    if len(lines) != 1:
        fail(f"{' '.join(args)}: expected one JSON line, found {len(lines)}")
    try:
        value = json.loads(lines[0])
    except json.JSONDecodeError as error:
        fail(f"{' '.join(args)}: invalid JSON: {error}")
    if not isinstance(value, dict):
        fail(f"{' '.join(args)}: top-level JSON value is not an object")
    return value


def expect_exact_keys(value, keys, context):
    actual = set(value.keys())
    expected = set(keys)
    if actual != expected:
        fail(f"{context}: keys {sorted(actual)} != {sorted(expected)}")


def require(condition, context):
    if not condition:
        fail(context)


def expect_error(*args, exit_code, contains):
    result = run(*args)
    if result.returncode != exit_code:
        fail(f"{' '.join(args)}: exit {result.returncode}, expected {exit_code}")
    if result.stdout != "":
        fail(f"{' '.join(args)}: error produced stdout: {result.stdout!r}")
    if contains not in result.stderr:
        fail(f"{' '.join(args)}: stderr missing {contains!r}: {result.stderr!r}")


def check_percent(value, context):
    require(
        isinstance(value, (int, float)) and not isinstance(value, bool),
        f"{context}: not a number",
    )
    require(0.0 <= value <= 100.0, f"{context}: out of range: {value}")


# Help, version, and command-line failures.
version = expect_ok("--version")
require(version.stdout.strip() == "syslens 0.1.0", "unexpected --version output")

help_text = expect_ok("--help").stdout
for word in ("cpu", "memory", "disk", "processes", "process", "--json"):
    require(word in help_text, f"help output missing {word!r}")
for subcommand, option in (
    ("cpu", "--sample-ms"),
    ("processes", "--sort"),
    ("processes", "--limit"),
    ("processes", "--state"),
    ("processes", "--user"),
    ("processes", "--name"),
    ("process", "--sample-ms"),
):
    sub_help = expect_ok(subcommand, "--help").stdout
    require(option in sub_help, f"{subcommand} help missing {option!r}")
    require("--json" in sub_help, f"{subcommand} help missing --json")

expect_error("bogus", exit_code=2, contains="unrecognized subcommand")
expect_error("cpu", "--sample-ms", "10", exit_code=1, contains="--sample-ms")
expect_error("processes", "--limit", "0", exit_code=1, contains="--limit")
expect_error("process", "999999999", exit_code=1, contains="cannot read /proc/999999999")

# Human-readable reports.
cpu_text = expect_ok("cpu", "--sample-ms", "50").stdout
require(cpu_text.startswith("CPU  "), "cpu text output missing overall line")
require("Load average" in cpu_text, "cpu text output missing load average")

memory_text = expect_ok("memory").stdout
require(memory_text.startswith("Memory"), "memory text output missing header")
require("Swap" in memory_text, "memory text output missing swap")

disk_text = expect_ok("disk").stdout
require(disk_text.startswith("MOUNT"), "disk text output missing header")
require("USE%" in disk_text and "SOURCE" in disk_text, "disk text output missing columns")

processes_text = expect_ok("processes", "--limit", "2", "--sample-ms", "50").stdout
process_lines = processes_text.splitlines()
require(process_lines and process_lines[0].startswith("PID"), "processes text header missing")
require(1 <= len(process_lines) - 1 <= 2, "processes --limit 2 returned wrong row count")

# Keep a live process whose command and name are known for process detail checks.
sleeper = subprocess.Popen(["sleep", "30"])
try:
    comm_path = f"/proc/{sleeper.pid}/comm"
    deadline = time.monotonic() + 2.0
    while time.monotonic() < deadline:
        try:
            with open(comm_path, encoding="utf-8") as comm_file:
                if comm_file.read().strip() == "sleep":
                    break
        except FileNotFoundError:
            pass
        time.sleep(0.01)
    else:
        fail("could not start a sleep process for detail checks")

    detail_text = expect_ok("process", str(sleeper.pid), "--sample-ms", "50").stdout
    require(f"PID      {sleeper.pid}" in detail_text, "process text output wrong PID")
    require("Name     sleep" in detail_text, "process text output wrong name")
    require("Command  sleep 30" in detail_text, "process text output wrong command")

    # JSON reports, with --json both before and after the subcommand.
    for args in (
        ("--json", "cpu", "--sample-ms", "50"),
        ("cpu", "--json", "--sample-ms", "50"),
    ):
        report = parse_json(*args)
        expect_exact_keys(
            report,
            ("logical_cpus", "sample_ms", "model", "overall", "cores", "load_average", "warnings"),
            "cpu",
        )
        logical = report["logical_cpus"]
        require(isinstance(logical, int) and logical > 0, "cpu: logical_cpus")
        require(report["sample_ms"] == 50, "cpu: sample_ms")
        require(report["model"] is None or isinstance(report["model"], str), "cpu: model")
        usage_keys = ("used_percent", "user_percent", "system_percent", "steal_percent", "idle_percent")
        expect_exact_keys(report["overall"], usage_keys, "cpu overall")
        for key in usage_keys:
            check_percent(report["overall"][key], f"cpu overall {key}")
        require(len(report["cores"]) == logical, "cpu: cores length")
        for index, core in enumerate(report["cores"]):
            expect_exact_keys(core, ("id", "usage"), "cpu core")
            require(core["id"] == index, "cpu: core id")
            expect_exact_keys(core["usage"], usage_keys, "cpu core usage")
            for key in usage_keys:
                check_percent(core["usage"][key], f"cpu core {index} {key}")
        expect_exact_keys(
            report["load_average"],
            ("one_minute", "five_minutes", "fifteen_minutes"),
            "cpu load_average",
        )
        for key in ("one_minute", "five_minutes", "fifteen_minutes"):
            require(
                isinstance(report["load_average"][key], (int, float))
                and not isinstance(report["load_average"][key], bool),
                f"cpu load_average {key}",
            )
        require(isinstance(report["warnings"], list), "cpu: warnings")

    memory_keys = (
        "total_bytes",
        "available_bytes",
        "used_bytes",
        "swap_total_bytes",
        "swap_used_bytes",
        "available_estimated",
        "warnings",
    )
    for args in (("--json", "memory"), ("memory", "--json")):
        report = parse_json(*args)
        expect_exact_keys(report, memory_keys, "memory")
        for key in ("total_bytes", "available_bytes", "used_bytes", "swap_total_bytes", "swap_used_bytes"):
            require(isinstance(report[key], int) and report[key] >= 0, f"memory: {key}")
        require(
            report["used_bytes"] + report["available_bytes"] == report["total_bytes"],
            "memory: total/used/available mismatch",
        )
        require(report["swap_used_bytes"] <= report["swap_total_bytes"], "memory: swap mismatch")
        require(isinstance(report["available_estimated"], bool), "memory: available_estimated")
        require(report["warnings"] == [], "memory: warnings should be empty")

    for args in (("--json", "disk"), ("disk", "--json")):
        report = parse_json(*args)
        expect_exact_keys(report, ("filesystems", "warnings"), "disk")
        require(isinstance(report["filesystems"], list), "disk: filesystems")
        require(len(report["filesystems"]) > 0, "disk: no filesystems reported")
        for fs in report["filesystems"]:
            expect_exact_keys(
                fs,
                (
                    "mount_point",
                    "fs_type",
                    "source",
                    "total_bytes",
                    "used_bytes",
                    "available_bytes",
                    "used_percent",
                ),
                "disk filesystem",
            )
            for key in ("mount_point", "fs_type", "source"):
                require(isinstance(fs[key], str), f"disk: {key}")
            for key in ("total_bytes", "used_bytes", "available_bytes"):
                require(isinstance(fs[key], int) and fs[key] >= 0, f"disk: {key}")
            check_percent(fs["used_percent"], "disk used_percent")
        require(isinstance(report["warnings"], list), "disk: warnings")

    process_row_keys = (
        "pid",
        "ppid",
        "uid",
        "state",
        "name",
        "cpu_percent",
        "rss_bytes",
        "elapsed_seconds",
        "started_at",
    )
    for args in (
        ("--json", "processes", "--limit", "3", "--sample-ms", "50"),
        ("processes", "--json", "--limit", "3", "--sample-ms", "50"),
    ):
        report = parse_json(*args)
        expect_exact_keys(report, ("sample_ms", "processes", "warnings"), "processes")
        require(report["sample_ms"] == 50, "processes: sample_ms")
        require(isinstance(report["processes"], list), "processes: processes")
        require(1 <= len(report["processes"]) <= 3, "processes: row count")
        for row in report["processes"]:
            expect_exact_keys(row, process_row_keys, "processes row")
            for key in ("pid", "ppid", "uid", "rss_bytes", "elapsed_seconds"):
                require(isinstance(row[key], int) and row[key] >= 0, f"processes: {key}")
            require(isinstance(row["state"], str) and len(row["state"]) == 1, "processes: state")
            require(isinstance(row["name"], str), "processes: name")
            require(
                isinstance(row["cpu_percent"], (int, float))
                and not isinstance(row["cpu_percent"], bool)
                and row["cpu_percent"] >= 0.0,
                "processes: cpu_percent",
            )
            require(TIMESTAMP.match(row["started_at"]), "processes: started_at")
        require(isinstance(report["warnings"], list), "processes: warnings")

    detail_keys = (
        "sample_ms",
        "pid",
        "ppid",
        "uid",
        "gid",
        "state",
        "name",
        "threads",
        "cpu_percent",
        "rss_bytes",
        "vm_size_bytes",
        "elapsed_seconds",
        "started_at",
        "command_line",
        "exe",
        "cwd",
        "open_fds",
    )
    for args in (
        ("--json", "process", str(sleeper.pid), "--sample-ms", "50"),
        ("process", str(sleeper.pid), "--json", "--sample-ms", "50"),
    ):
        report = parse_json(*args)
        expect_exact_keys(report, detail_keys, "process detail")
        require(report["sample_ms"] == 50, "process detail: sample_ms")
        require(report["pid"] == sleeper.pid, "process detail: pid")
        require(report["name"] == "sleep", "process detail: name")
        require(isinstance(report["state"], str) and len(report["state"]) == 1, "process detail: state")
        for key in ("ppid", "uid", "gid", "threads", "rss_bytes", "vm_size_bytes", "elapsed_seconds"):
            require(isinstance(report[key], int) and report[key] >= 0, f"process detail: {key}")
        require(
            isinstance(report["cpu_percent"], (int, float))
            and not isinstance(report["cpu_percent"], bool)
            and report["cpu_percent"] >= 0.0,
            "process detail: cpu_percent",
        )
        require(TIMESTAMP.match(report["started_at"]), "process detail: started_at")
        require(report["command_line"] == "sleep 30", "process detail: command_line")
        require(report["exe"] is None or isinstance(report["exe"], str), "process detail: exe")
        require(report["cwd"] is None or isinstance(report["cwd"], str), "process detail: cwd")
        require(
            report["open_fds"] is None
            or (isinstance(report["open_fds"], int) and report["open_fds"] >= 0),
            "process detail: open_fds",
        )
finally:
    sleeper.terminate()
    try:
        sleeper.wait(timeout=2)
    except subprocess.TimeoutExpired:
        sleeper.kill()
        sleeper.wait()

print(f"smoke: ok ({binary})")
PY
