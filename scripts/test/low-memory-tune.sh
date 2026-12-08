#!/bin/bash
# Host-side checks of low-memory-tune and steam-low-mem-env.
set -euo pipefail
REPO=$(cd "$(dirname "$0")/../.." && pwd)
TUNE=$REPO/guest/layer/usr/lib/steamac/low-memory-tune
ENV_HOOK=$REPO/guest/layer/usr/lib/steamac/steam-low-mem-env

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT

# 1. low-memory-tune: steamac.low_mem=1 configures zram0 and VM sysctls
mkdir -p "$T/sys" "$T/vm" "$T/bin"
printf 'console=hvc0 steamac.low_mem=1\n' > "$T/cmdline"
printf 'MemTotal:        3670016 kB\n' > "$T/meminfo"
printf 'Filename\tType\tSize\tUsed\tPriority\n' > "$T/swaps"
: > "$T/zram0"
printf 'lzo lz4 [zstd]\n' > "$T/sys/comp_algorithm"
printf '0\n' > "$T/sys/disksize"
printf '0\n' > "$T/sys/reset"
for s in swappiness page-cluster vfs_cache_pressure watermark_scale_factor; do
    printf '0\n' > "$T/vm/$s"
done
cat > "$T/bin/mkswap" <<EOF
#!/bin/sh
echo "mkswap \$*" >> "$T/calls"
EOF
cat > "$T/bin/swapon" <<EOF
#!/bin/sh
echo "swapon \$*" >> "$T/calls"
EOF
chmod +x "$T/bin/mkswap" "$T/bin/swapon"

STEAMAC_CMDLINE="$T/cmdline" \
STEAMAC_MEMINFO="$T/meminfo" \
STEAMAC_SWAPS="$T/swaps" \
STEAMAC_SYSCTL_DIR="$T/vm" \
STEAMAC_ZRAM_DEV="$T/zram0" \
STEAMAC_ZRAM_SYS="$T/sys" \
STEAMAC_MKSWAP="$T/bin/mkswap" \
STEAMAC_SWAPON="$T/bin/swapon" \
STEAMAC_ALLOW_FAKE_ZRAM=1 \
bash "$TUNE"

[[ $(cat "$T/sys/comp_algorithm") == zstd ]]
[[ $(cat "$T/sys/disksize") == 1879048192 ]]
[[ $(cat "$T/vm/swappiness") == 120 ]]
[[ $(cat "$T/vm/page-cluster") == 0 ]]
[[ $(cat "$T/vm/vfs_cache_pressure") == 200 ]]
[[ $(cat "$T/vm/watermark_scale_factor") == 200 ]]
grep -q "mkswap -L steamac-zram $T/zram0" "$T/calls"
grep -q "swapon -p 100 $T/zram0" "$T/calls"
echo "PASS low-memory-tune enables zram and sysctls under steamac.low_mem=1"

# 2. steamac.low_mem=0 skips tuning even when MemTotal <= 4.5 GiB
printf 'console=hvc0 steamac.low_mem=0\n' > "$T/cmdline"
printf '60\n' > "$T/vm/swappiness"
rm -f "$T/calls"
STEAMAC_CMDLINE="$T/cmdline" \
STEAMAC_MEMINFO="$T/meminfo" \
STEAMAC_SWAPS="$T/swaps" \
STEAMAC_SYSCTL_DIR="$T/vm" \
STEAMAC_ZRAM_DEV="$T/zram0" \
STEAMAC_ZRAM_SYS="$T/sys" \
STEAMAC_MKSWAP="$T/bin/mkswap" \
STEAMAC_SWAPON="$T/bin/swapon" \
STEAMAC_ALLOW_FAKE_ZRAM=1 \
bash "$TUNE"
[[ $(cat "$T/vm/swappiness") == 60 ]]
[[ ! -e $T/calls ]]
echo "PASS low-memory-tune respects steamac.low_mem=0"

# 3. steam-low-mem-env sets DXVK_CONFIG only when unset, and unsets only its marker value
cat > "$T/bin/systemctl" <<'EOF'
#!/bin/sh
state="$TEST_ENV_FILE"
shift # --user
cmd=$1; shift
case "$cmd" in
    show-environment) cat "$state" 2>/dev/null || true ;;
    set-environment)
        for kv in "$@"; do
            k=${kv%%=*}
            grep -v "^$k=" "$state" 2>/dev/null > "$state.tmp" || true
            printf '%s\n' "$kv" >> "$state.tmp"
            mv "$state.tmp" "$state"
        done
        ;;
    unset-environment)
        for k in "$@"; do
            grep -v "^$k=" "$state" 2>/dev/null > "$state.tmp" || true
            mv "$state.tmp" "$state"
        done
        ;;
esac
EOF
chmod +x "$T/bin/systemctl"
export TEST_ENV_FILE="$T/user-env"
: > "$TEST_ENV_FILE"

printf 'console=hvc0 steamac.low_mem=1\n' > "$T/cmdline"
STEAMAC_CMDLINE="$T/cmdline" STEAMAC_MEMINFO="$T/meminfo" STEAMAC_STATE_DIR="$T/state" STEAMAC_SYSTEMCTL="$T/bin/systemctl" \
bash "$ENV_HOOK"
grep -qx 'DXVK_CONFIG=dxvk.numCompilerThreads = 1;' "$TEST_ENV_FILE"
[[ -f $T/state/low-mem-dxvk ]]

printf 'console=hvc0 steamac.low_mem=0\n' > "$T/cmdline"
STEAMAC_CMDLINE="$T/cmdline" STEAMAC_MEMINFO="$T/meminfo" STEAMAC_STATE_DIR="$T/state" STEAMAC_SYSTEMCTL="$T/bin/systemctl" \
bash "$ENV_HOOK"
! grep -q '^DXVK_CONFIG=' "$TEST_ENV_FILE"
[[ ! -e $T/state/low-mem-dxvk ]]

printf 'DXVK_CONFIG=dxvk.hud=fps\n' > "$TEST_ENV_FILE"
printf 'console=hvc0 steamac.low_mem=1\n' > "$T/cmdline"
STEAMAC_CMDLINE="$T/cmdline" STEAMAC_MEMINFO="$T/meminfo" STEAMAC_STATE_DIR="$T/state" STEAMAC_SYSTEMCTL="$T/bin/systemctl" \
bash "$ENV_HOOK"
grep -qx 'DXVK_CONFIG=dxvk.hud=fps' "$TEST_ENV_FILE"
echo "PASS steam-low-mem-env sets, preserves, and cleans up DXVK_CONFIG"
