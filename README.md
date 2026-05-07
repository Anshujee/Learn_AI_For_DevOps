# Learn AI For DevOps

A repository for learning AI-assisted DevOps tooling, starting with a production-grade VM health monitoring script built using AI.

---

## Project: VM Health Check (`vm_health_check.sh`)

A cross-platform Bash script that collects and displays real-time health metrics for a virtual machine or local system. It works on both **Linux** and **macOS** and outputs a color-coded health report directly in the terminal.

---

## Features

- **CPU Usage** — Accurate sampling using two `/proc/stat` snapshots (Linux) or `top` (macOS)
- **Memory Usage** — Real-time RAM utilization via `/proc/meminfo` (Linux) or `vm_stat` + `sysctl` (macOS)
- **Disk Usage** — Per-mount filesystem usage using POSIX-compatible `df -P`
- **Load Average** — 1, 5, and 15-minute load averages from `/proc/loadavg` or `sysctl`
- **Uptime** — How long the system has been running
- **Process Count & Zombie Detection** — Total process count and detection of zombie processes
- **Network Connections** — Count of active TCP ESTABLISHED connections via `ss` or `netstat`
- **Explain Mode** — Pass `explain` as an argument for a detailed explanation of every metric

---

## Usage

```bash
# Make the script executable
chmod +x vm_health_check.sh

# Run the health check
./vm_health_check.sh

# Run with detailed metric explanations
./vm_health_check.sh explain
```

---

## Sample Output

```
────────────────────────────────────────────────────────────
  VM HEALTH REPORT  —  2026-05-07 10:30:00  —  Host: my-vm
  Overall Status: HEALTHY
────────────────────────────────────────────────────────────

  ▸ CPU
  CPU Usage                    15.3 %  [OK]

  ▸ Memory
  Memory Usage                 62.4 %  [OK]
  Used / Total                 9984 MB / 16000 MB  [OK]
  Free Memory                  6016 MB  [OK]

  ▸ Disk
  /                            45 %  [OK]

  ▸ Load Average
  1-min load avg               0.85   [OK]
  5-min load avg               0.72   [OK]
  15-min load avg              0.68   [OK]

  ▸ System
  Uptime                       3 days, 4:12  [OK]
  Total Processes              312   [OK]
  Zombie Processes             0   [OK]
  TCP ESTABLISHED              24   [OK]

  ✔  All metrics within healthy thresholds.
────────────────────────────────────────────────────────────
```

---

## Thresholds

| Metric        | WARNING | CRITICAL |
|---------------|---------|----------|
| CPU Usage     | ≥ 70%   | ≥ 90%    |
| Memory Usage  | ≥ 75%   | ≥ 90%    |
| Disk Usage    | ≥ 75%   | ≥ 90%    |
| Load Average  | ≥ 2.0   | ≥ 4.0    |

- **OK** — metric is within healthy range (green)
- **WARNING** — metric is approaching a critical level (yellow)
- **CRITICAL** — metric requires immediate attention (red)

The overall status shown at the top reflects the worst individual status across all metrics.

---

## How It Works

### Thresholds & Status Logic

Thresholds are defined as variables at the top of the script. The `status_label` function compares a metric value against the warn/critical thresholds using `bc` for floating-point comparison and returns `OK`, `WARNING`, or `CRITICAL`. The `bump_overall` function escalates the global `OVERALL_STATUS` — once `CRITICAL`, it cannot be downgraded.

### CPU Collection (`collect_cpu`)

**Linux:** Reads `/proc/stat` twice with a 500ms gap. Calculates CPU usage as:
```
CPU% = 100 - (idle_delta * 100 / total_delta)
```
This two-snapshot approach avoids the inaccuracy of a single reading.

**macOS:** Runs `top -l 2 -s 1`, takes the last CPU idle reading, and computes usage as `100 - idle%`.

### Memory Collection (`collect_memory`)

**Linux:** Reads `MemTotal` and `MemAvailable` from `/proc/meminfo`. `MemAvailable` (not `MemFree`) is used because it accounts for reclaimable cache, giving a more realistic view of available memory.

**macOS:** Uses `vm_stat` to get free, inactive, and speculative pages, and `sysctl hw.memsize` for total RAM. Free memory is calculated as:
```
free_MB = (free_pages + inactive_pages + speculative_pages) * page_size / 1048576
```

### Disk Collection (`collect_disk`)

Uses `df -P` (POSIX format) to ensure consistent column layout on both Linux and macOS. Filters only real filesystems (lines starting with `/`) and skips any entries with invalid percentages. Results are stored in a temp file so data can be reused during the display phase without running `df` twice.

### Load Average Collection (`collect_load`)

**Linux:** Reads directly from `/proc/loadavg`.

**macOS:** Uses `sysctl vm.loadavg` and parses the three values from its `{ 1m 5m 15m }` output format.

### Uptime Collection (`collect_uptime`)

Parses the output of the `uptime` command using `sed` to extract just the duration (e.g., `3 days, 4:12`), stripping user count and other noise.

### Process & Zombie Collection (`collect_processes`)

- Total processes: `ps -e | wc -l` minus the header line
- Zombie count: counts lines where process state starts with `Z` using `ps -eo stat`

### Network Collection (`collect_network`)

Prefers `ss` (modern Linux socket utility) over `netstat` for counting `ESTABLISHED` TCP connections. Falls back to `netstat -an | grep ESTABLISHED` when `ss` is unavailable (e.g., on macOS).

### Display

- `print_header` — prints timestamp, hostname, and color-coded overall status
- `print_metric` — prints a formatted metric row with aligned columns and color-coded value + status label
- `print_explain` — activated by the `explain` argument; prints a detailed human-readable explanation of every metric and what the thresholds mean operationally

---

## Requirements

| Tool  | Notes                                      |
|-------|--------------------------------------------|
| `bash`  | Version 3.2+ (compatible with macOS default) |
| `bc`    | For floating-point arithmetic              |
| `awk`   | Standard POSIX awk                         |
| `df`    | With `-P` (POSIX) support                  |
| `ps`    | With `-e` and `-eo` flags                  |
| `ss` or `netstat` | For network connection count     |
| `top`   | macOS only, for CPU sampling               |
| `vm_stat` / `sysctl` | macOS only, for memory stats  |

All tools are available by default on standard Linux distributions and macOS.

---

## Platform Compatibility

| Feature        | Linux | macOS |
|----------------|-------|-------|
| CPU Usage      | ✅ `/proc/stat` | ✅ `top` |
| Memory Usage   | ✅ `/proc/meminfo` | ✅ `vm_stat` + `sysctl` |
| Disk Usage     | ✅ `df -P` | ✅ `df -P` |
| Load Average   | ✅ `/proc/loadavg` | ✅ `sysctl vm.loadavg` |
| Uptime         | ✅ `uptime` | ✅ `uptime` |
| Processes      | ✅ `ps -e` | ✅ `ps -e` |
| Network        | ✅ `ss` | ✅ `netstat` |

---

## Repository Structure

```
Learn_AI_For_DevOps/
├── README.md             # This file
└── vm_health_check.sh    # Cross-platform VM health monitoring script
```

---

## Contributing

1. Fork the repository
2. Create a feature branch: `git checkout -b feature/your-feature`
3. Commit your changes: `git commit -m "Add your feature"`
4. Push to the branch: `git push origin feature/your-feature`
5. Open a Pull Request

---

## License

This project is open source and available under the [MIT License](LICENSE).
