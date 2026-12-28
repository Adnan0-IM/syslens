# SysLens

SysLens is a native [Blood](https://bloodlang.dev) command-line tool for inspecting Linux CPU, memory, filesystem, and process activity. It reads Linux procfs directly and uses one libc FFI symbol (`statvfs`) for filesystem capacity.

## Requirements

- Linux with procfs mounted at `/proc`
- Blood `0.0.25` or newer on `PATH`
- The compiled binary has no runtime dependencies beyond libc

## Build and verify

```sh
export PATH="$HOME/.blood/bin:$PATH"

blood check
blood test
blood lint
blood build --release
```

The release binary is written to `./syslens`. Run the end-to-end smoke test with:

```sh
./scripts/smoke.sh ./syslens
```

The smoke test needs `python3` to validate JSON output; the SysLens binary itself does not.

## Releases

GitHub Actions runs `blood check`, `blood lint`, `blood test`, a release build, and the smoke test on every push and pull request. A tag matching `v*` runs the same checks and publishes:

- `syslens-v<version>-linux-x86_64.tar.gz`
- `syslens-v<version>-linux-x86_64.tar.gz.sha256`

Release binaries are built on Ubuntu 24.04. The v0.1.0 build requires glibc 2.34 or newer, so it runs on systems such as Ubuntu 22.04+, Debian 12+, and current Fedora/Arch.

To publish a release:

1. Update the version in `package.blood` and `command.blood`.
2. Commit the change.
3. Tag and push:

```sh
git tag v0.1.0
git push origin v0.1.0
```

Install from a release archive:

```sh
curl -LO https://github.com/Adnan0-IM/syslens/releases/download/v0.1.0/syslens-v0.1.0-linux-x86_64.tar.gz
curl -LO https://github.com/Adnan0-IM/syslens/releases/download/v0.1.0/syslens-v0.1.0-linux-x86_64.tar.gz.sha256
sha256sum -c syslens-v0.1.0-linux-x86_64.tar.gz.sha256
tar -xzf syslens-v0.1.0-linux-x86_64.tar.gz
sudo install -m 0755 syslens-v0.1.0-linux-x86_64/syslens /usr/local/bin/syslens
```

## Commands

```text
syslens [--json] cpu [--sample-ms MS]
syslens [--json] memory
syslens [--json] disk
syslens [--json] processes [OPTIONS]
syslens [--json] process <PID> [--sample-ms MS]
```

`--json` is a global option and can be placed before or after the subcommand.

### `cpu`

Samples system CPU counters over an interval.

- `--sample-ms MS`: sampling interval from `50` to `60000`; default `250`.
- Reports overall and per-logical-CPU user/system/steal/idle percentages, load averages, model when available, and warnings.

### `memory`

Reads `/proc/meminfo` and reports total, used, and available memory plus swap usage. If `MemAvailable` is absent, the available value is estimated and marked accordingly.

### `disk`

Reads `/proc/self/mountinfo`, skips known pseudo-filesystems, and queries capacity with `statvfs` for each remaining mount.

- Missing or inaccessible mounts become warnings while other mounts are still shown.
- `used_percent` uses `used / (used + available)`, matching `df` semantics that exclude reserved blocks from the denominator.

### `processes`

Reads and samples `/proc/<pid>/stat`, `/proc/<pid>/status`, and `/proc/uptime`.

- `--sort pid|rss|name|cpu`: sort order; default `pid`.
- `--limit N`: show at most `N` processes; `N` must be at least `1`.
- `--sample-ms MS`: sampling interval from `50` to `60000`; default `250`.
- `--state C`: exact single printable ASCII process state character.
- `--user UID`: numeric user ID.
- `--name NAME`: exact process name; must not be empty.

Filters are applied before sorting and limiting. Vanished or malformed processes are skipped with warnings; fatal `/proc` failures exit with an error.

### `process <PID>`

Shows one process with state, ownership, CPU, start time, elapsed time, memory, command line, executable, working directory, and open file descriptor count when available. `<PID>` must be positive.

- `--sample-ms MS`: sampling interval from `50` to `60000`; default `250`.

## Output and exit behavior

- Normal text and JSON reports are written to stdout.
- Warnings are written to stderr as `syslens: warning: ...`; the command still exits `0`. `cpu`, `memory`, `disk`, and `processes` JSON reports also include a `warnings` array, empty when there are none. `process` detail JSON has no `warnings` field.
- Operational errors are written to stderr as `syslens: error: ...` and exit `1`.
- Command-line parse errors (unknown options, missing arguments, malformed numbers) are reported by the Blood CLI and exit `2`.
- In JSON mode, errors produce no partial JSON on stdout, and each successful report is one compact JSON object followed by a newline.

## JSON reference

Percent fields are JSON numbers in percentage units: `12.5` means 12.5%. Byte fields are integer byte counts. Durations are integer seconds unless the field name ends in `_ms`. Timestamps are RFC 3339 UTC strings.

### `cpu`

```json
{
  "logical_cpus": 4,
  "sample_ms": 250,
  "model": "Example CPU",
  "overall": {
    "used_percent": 12.5,
    "user_percent": 9.0,
    "system_percent": 3.0,
    "steal_percent": 0.5,
    "idle_percent": 87.5
  },
  "cores": [
    {
      "id": 0,
      "usage": {
        "used_percent": 10.0,
        "user_percent": 7.0,
        "system_percent": 2.5,
        "steal_percent": 0.5,
        "idle_percent": 90.0
      }
    }
  ],
  "load_average": {
    "one_minute": 0.42,
    "five_minutes": 1.23,
    "fifteen_minutes": 4.56
  },
  "warnings": []
}
```

`model` is `null` when unavailable.

### `memory`

```json
{
  "total_bytes": 8589934592,
  "available_bytes": 4294967296,
  "used_bytes": 4294967296,
  "swap_total_bytes": 1073741824,
  "swap_used_bytes": 536870912,
  "available_estimated": true,
  "warnings": []
}
```

### `disk`

```json
{
  "filesystems": [
    {
      "mount_point": "/",
      "fs_type": "ext4",
      "source": "/dev/sda1",
      "total_bytes": 1000,
      "used_bytes": 250,
      "available_bytes": 750,
      "used_percent": 25.0
    }
  ],
  "warnings": []
}
```

Path strings are UTF-8 when valid. Non-UTF-8 pathname bytes use the display escaping form with `\xNN` sequences.

### `processes`

```json
{
  "sample_ms": 250,
  "processes": [
    {
      "pid": 1234,
      "ppid": 1,
      "uid": 1000,
      "state": "S",
      "name": "worker",
      "cpu_percent": 12.5,
      "rss_bytes": 5242880,
      "elapsed_seconds": 75,
      "started_at": "2023-11-14T22:13:20Z"
    }
  ],
  "warnings": []
}
```

`cpu_percent` is CPU time used during the sample interval relative to one CPU; multithreaded processes can exceed 100%. `started_at` is the process start time derived from `/proc/uptime` and the current wall clock.

### `process`

```json
{
  "sample_ms": 250,
  "pid": 42,
  "ppid": 1,
  "uid": 1000,
  "gid": 2000,
  "state": "S",
  "name": "worker",
  "threads": 3,
  "cpu_percent": 12.5,
  "rss_bytes": 1048576,
  "vm_size_bytes": 10485760,
  "elapsed_seconds": 75,
  "started_at": "2023-11-14T22:13:20Z",
  "command_line": "worker --flag a b",
  "exe": "/usr/bin/worker",
  "cwd": "/home/user/project",
  "open_fds": 4
}
```

`exe`, `cwd`, and `open_fds` are `null` when unavailable. `command_line` is an empty string for kernel threads or processes with an empty argv.
