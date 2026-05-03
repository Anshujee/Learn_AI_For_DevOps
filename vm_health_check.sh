#!/usr/bin/env bash

# Thresholds
CPU_WARN=70
CPU_CRIT=90
MEM_WARN=75
MEM_CRIT=90
DISK_WARN=75
DISK_CRIT=90
LOAD_WARN=2.0
LOAD_CRIT=4.0

EXPLAIN=false
[[ "$1" == "explain" ]] && EXPLAIN=true

RED=$'\033[0;31m'
YELLOW=$'\033[1;33m'
GREEN=$'\033[0;32m'
CYAN=$'\033[0;36m'
BOLD=$'\033[1m'
RESET=$'\033[0m'

OVERALL_STATUS="HEALTHY"
ISSUES=()

# ── helpers ───────────────────────────────────────────────────────────────────

status_label() {
    local val=$1 warn=$2 crit=$3
    if (( $(echo "$val >= $crit" | bc -l) )); then echo "CRITICAL"
    elif (( $(echo "$val >= $warn" | bc -l) )); then echo "WARNING"
    else echo "OK"
    fi
}

color_for() {
    case $1 in
        CRITICAL) printf '%s' "${RED}"    ;;
        WARNING)  printf '%s' "${YELLOW}" ;;
        *)        printf '%s' "${GREEN}"  ;;
    esac
}

bump_overall() {
    local s=$1
    [[ $s == "CRITICAL" ]] && OVERALL_STATUS="CRITICAL" && return
    [[ $s == "WARNING" && $OVERALL_STATUS != "CRITICAL" ]] && OVERALL_STATUS="WARNING"
}

print_metric() {
    local label=$1 value=$2 unit=$3 status=$4
    local col; col=$(color_for "$status")
    printf "  %-28s %s%s %s${RESET}  [%s%s${RESET}]\n" \
        "$label" "$col" "$value" "$unit" "$col" "$status"
}

hr() { printf '%s\n' "────────────────────────────────────────────────────────────"; }

# ── collectors ────────────────────────────────────────────────────────────────

collect_cpu() {
    if [[ -f /proc/stat ]]; then
        # Linux: two snapshots 500ms apart for accurate reading
        local s1; s1=$(awk '/^cpu /{print $2,$3,$4,$5,$6,$7,$8,$9}' /proc/stat)
        sleep 0.5
        local s2; s2=$(awk '/^cpu /{print $2,$3,$4,$5,$6,$7,$8,$9}' /proc/stat)
        local u1 n1 sy1 id1 wa1 hi1 si1 st1
        local u2 n2 sy2 id2 wa2 hi2 si2 st2
        read u1 n1 sy1 id1 wa1 hi1 si1 st1 <<< "$s1"
        read u2 n2 sy2 id2 wa2 hi2 si2 st2 <<< "$s2"
        local total=$(( (u2+n2+sy2+id2+wa2+hi2+si2+st2) - (u1+n1+sy1+id1+wa1+hi1+si1+st1) ))
        local idle=$(( id2 - id1 ))
        CPU_USAGE=$(echo "scale=1; 100 - ($idle * 100 / $total)" | bc)
    else
        # macOS: parse two samples from top, take the last idle reading
        local idle_pct
        idle_pct=$(top -l 2 -s 1 | grep "CPU usage" | tail -1 \
            | sed 's/.*,//' | tr -d ' %' | tr -d 'idle' | xargs)
        CPU_USAGE=$(echo "scale=1; 100 - ${idle_pct:-0}" | bc)
    fi
    CPU_STATUS=$(status_label "$CPU_USAGE" $CPU_WARN $CPU_CRIT)
    bump_overall "$CPU_STATUS"
    [[ $CPU_STATUS != "OK" ]] && ISSUES+=("CPU usage at ${CPU_USAGE}%  (warn≥${CPU_WARN}% crit≥${CPU_CRIT}%)")
}

collect_memory() {
    if [[ -f /proc/meminfo ]]; then
        local total avail
        total=$(awk '/^MemTotal/{print $2}' /proc/meminfo)
        avail=$(awk '/^MemAvailable/{print $2}' /proc/meminfo)
        local used=$(( total - avail ))
        MEM_TOTAL_MB=$(( total / 1024 ))
        MEM_USED_MB=$(( used  / 1024 ))
        MEM_FREE_MB=$(( avail / 1024 ))
        MEM_USAGE=$(echo "scale=1; $used * 100 / $total" | bc)
    else
        # macOS: vm_stat + sysctl
        local page_size; page_size=$(pagesize 2>/dev/null || echo 4096)
        local vm; vm=$(vm_stat)
        local free_p inactive_p specul_p
        free_p=$(echo    "$vm" | awk '/^Pages free/{gsub(/\./,""); print $3+0}')
        inactive_p=$(echo "$vm" | awk '/^Pages inactive/{gsub(/\./,""); print $3+0}')
        specul_p=$(echo  "$vm" | awk '/^Pages speculative/{gsub(/\./,""); print $3+0}')
        MEM_TOTAL_MB=$(( $(sysctl -n hw.memsize) / 1048576 ))
        MEM_FREE_MB=$(( (free_p + inactive_p + specul_p) * page_size / 1048576 ))
        MEM_USED_MB=$(( MEM_TOTAL_MB - MEM_FREE_MB ))
        MEM_USAGE=$(echo "scale=1; $MEM_USED_MB * 100 / $MEM_TOTAL_MB" | bc)
    fi
    MEM_STATUS=$(status_label "$MEM_USAGE" $MEM_WARN $MEM_CRIT)
    bump_overall "$MEM_STATUS"
    [[ $MEM_STATUS != "OK" ]] && ISSUES+=("Memory at ${MEM_USAGE}% — ${MEM_USED_MB}MB / ${MEM_TOTAL_MB}MB  (warn≥${MEM_WARN}% crit≥${MEM_CRIT}%)")
}

collect_disk() {
    # Build a temp file of: used_pct|mount|fstype
    DISK_TMP=$(mktemp)
    # -P gives POSIX-standard columns on both Linux and macOS:
    # $1=fs $2=1K-blocks $3=used $4=avail $5=use% $6=mountpoint
    df -P 2>/dev/null | awk 'NR>1 && /^\// {
        pct=$5; gsub(/%/,"",pct);
        if (pct+0 == pct && pct >= 0 && pct <= 100) printf "%s|%s|%s\n", pct, $6, $1
    }' > "$DISK_TMP"
    while IFS='|' read -r used_pct mount fs; do
        local status; status=$(status_label "$used_pct" $DISK_WARN $DISK_CRIT)
        bump_overall "$status"
        [[ $status != "OK" ]] && ISSUES+=("Disk $mount at ${used_pct}%  (warn≥${DISK_WARN}% crit≥${DISK_CRIT}%)")
    done < "$DISK_TMP"
}

collect_load() {
    if [[ -f /proc/loadavg ]]; then
        read LOAD1 LOAD5 LOAD15 _ < /proc/loadavg
    else
        local raw; raw=$(sysctl -n vm.loadavg | tr -d '{}')
        LOAD1=$(echo  $raw | awk '{print $1}')
        LOAD5=$(echo  $raw | awk '{print $2}')
        LOAD15=$(echo $raw | awk '{print $3}')
    fi
    LOAD_STATUS=$(status_label "${LOAD1:-0}" $LOAD_WARN $LOAD_CRIT)
    bump_overall "$LOAD_STATUS"
    [[ $LOAD_STATUS != "OK" ]] && ISSUES+=("Load avg (1m) ${LOAD1}  (warn≥${LOAD_WARN} crit≥${LOAD_CRIT})")
}

collect_uptime() {
    UPTIME_STR=$(uptime | sed 's/.*up //' | sed 's/,[[:space:]]*[0-9]* user.*//' | xargs)
}

collect_processes() {
    PROC_COUNT=$(ps -e 2>/dev/null | wc -l | tr -d ' ')
    PROC_COUNT=$(( PROC_COUNT - 1 ))   # subtract header
    ZOMBIE_COUNT=$(ps -eo stat 2>/dev/null | grep -c '^Z' | tr -d ' ')
    ZOMBIE_STATUS="OK"
    if [[ "${ZOMBIE_COUNT}" -gt 0 ]] 2>/dev/null; then
        ZOMBIE_STATUS="WARNING"
        bump_overall "WARNING"
        ISSUES+=("${ZOMBIE_COUNT} zombie process(es) detected")
    fi
}

collect_network() {
    if command -v ss &>/dev/null; then
        OPEN_CONNECTIONS=$(ss -t state established 2>/dev/null | tail -n +2 | wc -l | tr -d ' ')
    else
        OPEN_CONNECTIONS=$(netstat -an 2>/dev/null | grep -c ESTABLISHED | tr -d ' ')
    fi
}

# ── display ───────────────────────────────────────────────────────────────────

print_header() {
    local col
    case $OVERALL_STATUS in
        CRITICAL) col=$RED    ;;
        WARNING)  col=$YELLOW ;;
        *)        col=$GREEN  ;;
    esac
    echo
    hr
    printf "  ${BOLD}VM HEALTH REPORT${RESET}  —  $(date '+%Y-%m-%d %H:%M:%S')  —  Host: $(hostname)\n"
    printf "  Overall Status: ${col}${BOLD}%s${RESET}\n" "$OVERALL_STATUS"
    hr
}

print_section() { printf "\n  ${CYAN}${BOLD}▸ %s${RESET}\n" "$1"; }

print_disk_section() {
    print_section "Disk"
    while IFS='|' read -r used_pct mount fs; do
        local status; status=$(status_label "$used_pct" $DISK_WARN $DISK_CRIT)
        print_metric "$mount" "$used_pct" "%" "$status"
    done < "$DISK_TMP"
    rm -f "$DISK_TMP"
}

print_explain() {
    echo
    hr
    printf "  ${BOLD}DETAILED EXPLANATION${RESET}\n"
    hr
    cat <<'EOF'

  CPU Usage
  ─────────
  Percentage of CPU cycles consumed. Sustained usage above 90% (CRITICAL)
  indicates runaway processes or an under-provisioned VM. Brief spikes are
  normal; persistent highs degrade all workloads on the host.

  Memory Usage
  ────────────
  Proportion of physical RAM in use. Once exhausted the OS swaps to disk,
  causing severe latency. Above 90% (CRITICAL) risks OOM kills of running
  processes — consider upgrading RAM or tuning memory-hungry services.

  Disk Usage (per mount)
  ──────────────────────
  How full each filesystem is. A completely full disk prevents ALL writes,
  instantly crashing applications. At 90%+ (CRITICAL), free space or
  expand the volume before the drive fills entirely.

  Load Average
  ────────────
  Average number of processes waiting for CPU over 1 / 5 / 15 minutes.
  Values consistently above the CPU core count mean the system is
  saturated. WARNING >= 2.0, CRITICAL >= 4.0 (tune to core count).

  Uptime
  ──────
  How long the VM has been running without a reboot. Unexpectedly low
  uptime may indicate a kernel panic, hardware fault, or forced restart.

  Process Count & Zombies
  ───────────────────────
  Total processes provide a baseline — a sudden spike can signal a
  fork-bomb or runaway service. Zombie processes (state Z) are dead
  processes awaiting parent cleanup; many zombies indicate a buggy parent.

  Network Connections (TCP ESTABLISHED)
  ──────────────────────────────────────
  Active established TCP connections. An unusually high count can signal
  a connection leak, DDoS traffic, or a service failing to close sockets.

EOF
    hr
}

# ── main ──────────────────────────────────────────────────────────────────────

collect_cpu
collect_memory
collect_disk      # must run before print_disk_section
collect_load
collect_uptime
collect_processes
collect_network

print_header

print_section "CPU"
print_metric "CPU Usage" "$CPU_USAGE" "%" "$CPU_STATUS"

print_section "Memory"
print_metric "Memory Usage" "$MEM_USAGE" "%" "$MEM_STATUS"
print_metric "Used / Total" "${MEM_USED_MB} MB / ${MEM_TOTAL_MB} MB" "" "OK"
print_metric "Free Memory" "$MEM_FREE_MB" "MB" "OK"

print_disk_section

print_section "Load Average"
print_metric "1-min load avg" "${LOAD1:-N/A}" "" "$LOAD_STATUS"
print_metric "5-min load avg" "${LOAD5:-N/A}" "" "OK"
print_metric "15-min load avg" "${LOAD15:-N/A}" "" "OK"

print_section "System"
print_metric "Uptime" "$UPTIME_STR" "" "OK"
print_metric "Total Processes" "$PROC_COUNT" "" "OK"
print_metric "Zombie Processes" "$ZOMBIE_COUNT" "" "$ZOMBIE_STATUS"
print_metric "TCP ESTABLISHED" "$OPEN_CONNECTIONS" "" "OK"

echo
hr

if [[ ${#ISSUES[@]} -gt 0 ]]; then
    printf "\n  ${BOLD}Issues Detected:${RESET}\n"
    for issue in "${ISSUES[@]}"; do
        printf "  ${RED}✖${RESET}  %s\n" "$issue"
    done
    echo
else
    printf "\n  ${GREEN}✔  All metrics within healthy thresholds.${RESET}\n\n"
fi

hr
echo

$EXPLAIN && print_explain

exit 0
