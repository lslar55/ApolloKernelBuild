#!/usr/bin/env bash

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

usage() {
    printf 'usage: %s baseline|ksu\n' "$0" >&2
    exit 2
}

[[ $# -eq 1 ]] || usage
variant="$1"
[[ "$variant" == baseline || "$variant" == ksu ]] || usage

for cmd in awk git make nproc python3 sha256sum; do
    need_cmd "$cmd"
done
require_inputs
activate_toolchains

[[ "$(git -C "$KERNEL_DIR" rev-parse HEAD)" == "$KERNEL_COMMIT" ]] ||
    die "unexpected kernel source revision; run scripts/prepare.sh"
[[ "$(git -C "$KERNEL_DIR/KernelSU-Next" rev-parse HEAD)" == "$KSU_COMMIT" ]] ||
    die "unexpected KernelSU Next revision; run scripts/prepare.sh"

build_dir="$WORK_DIR/build/$variant"
artifact_dir="$OUTPUT_DIR/$variant"
mkdir -p "$build_dir" "$artifact_dir"

# Start with the source's Apollo device config, then overlay the exact stock
# configuration. New device-only symbols remain available while known stock
# behavior stays as close as this newer source permits.
kernel_make "$build_dir" apollo_defconfig
cp "$build_dir/.config" "$build_dir/apollo.base.config"
"$KERNEL_DIR/scripts/kconfig/merge_config.sh" -m -O "$build_dir" \
    "$build_dir/apollo.base.config" "$INPUT_CONFIG"

config_tool="$KERNEL_DIR/scripts/config"
# The selected source expects these two settings from its own common fragment.
# The stock config predates CPUSET_ASSIST and selects a MENU implementation
# that is incomplete in this source revision, so retain only the minimum
# source-required settings instead of importing the full tuning fragment.
"$config_tool" --file "$build_dir/.config" \
    --enable CPUSET_ASSIST \
    --set-str CPUSET_BG "0-3" \
    --set-str CPUSET_CAMERA "0-7" \
    --set-str CPUSET_FG "0-6" \
    --set-str CPUSET_RESTRICTED "0-3" \
    --set-str CPUSET_SYSTEM_BG "0-3" \
    --set-str CPUSET_TOP_APP "0-7" \
    --disable CPU_IDLE_GOV_MENU \
    --enable CPU_IDLE_GOV_TEO

if [[ "$variant" == baseline ]]; then
    "$config_tool" --file "$build_dir/.config" \
        --disable KSU \
        --disable KSU_MANUAL_HOOK \
        --disable KSU_KPROBES_HOOK \
        --disable KPROBES
else
    "$config_tool" --file "$build_dir/.config" \
        --enable KSU \
        --enable KSU_MANUAL_HOOK \
        --disable KSU_KPROBES_HOOK \
        --disable KPROBES
fi

kernel_make "$build_dir" olddefconfig

require_config() {
    grep -qxF "$1" "$build_dir/.config" ||
        die "generated config is missing: $1"
}

require_config 'CONFIG_BUILD_ARM64_UNCOMPRESSED_KERNEL=y'
require_config 'CONFIG_EXT4_FS=y'
require_config 'CONFIG_OVERLAY_FS=y'
require_config 'CONFIG_SECURITY_SELINUX=y'
require_config 'CONFIG_MACH_XIAOMI_APOLLO=y'
require_config 'CONFIG_CPUSET_ASSIST=y'
require_config '# CONFIG_CPU_IDLE_GOV_MENU is not set'
require_config 'CONFIG_CPU_IDLE_GOV_TEO=y'
require_config '# CONFIG_KPROBES is not set'
if [[ "$variant" == baseline ]]; then
    require_config '# CONFIG_KSU is not set'
else
    require_config 'CONFIG_KSU=y'
    require_config 'CONFIG_KSU_MANUAL_HOOK=y'
    require_config '# CONFIG_KSU_KPROBES_HOOK is not set'
fi

kernel_make "$build_dir" -j"$(nproc)" Image 2>&1 |
    tee "$artifact_dir/build.log"

image="$build_dir/arch/arm64/boot/Image"
[[ -s "$image" ]] || die "kernel Image was not produced"
cp "$image" "$artifact_dir/Image"
cp "$build_dir/.config" "$artifact_dir/config"

if [[ -x "$KERNEL_DIR/scripts/diffconfig" ]]; then
    "$KERNEL_DIR/scripts/diffconfig" "$INPUT_CONFIG" "$build_dir/.config" \
        >"$artifact_dir/config.diff" || true
fi

llvm-nm "$build_dir/vmlinux" >"$build_dir/vmlinux.nm"
if [[ "$variant" == ksu ]]; then
    grep -q 'ksu_handle_execveat' "$build_dir/vmlinux.nm" ||
        die "KernelSU symbols are missing from vmlinux"
else
    if grep -q 'ksu_handle_execveat' "$build_dir/vmlinux.nm"; then
        die "baseline unexpectedly contains KernelSU symbols"
    fi
fi

python3 "$SCRIPT_DIR/boot_info.py" --kernel "$artifact_dir/Image"

{
    printf 'variant=%s\n' "$variant"
    printf 'kernel_commit=%s\n' "$KERNEL_COMMIT"
    printf 'ksu_commit=%s\n' "$KSU_COMMIT"
    printf 'stock_config_sha256=%s\n' "$STOCK_CONFIG_SHA256"
    printf 'image_sha256=%s\n' "$(sha256_of "$artifact_dir/Image")"
    printf 'config_sha256=%s\n' "$(sha256_of "$artifact_dir/config")"
    printf 'clang=%s\n' "$(clang --version | head -n 1)"
} >"$artifact_dir/manifest.txt"

printf 'built %s: %s\n' "$variant" "$artifact_dir/Image"
