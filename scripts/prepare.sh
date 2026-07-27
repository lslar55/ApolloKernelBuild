#!/usr/bin/env bash

set -euo pipefail
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "$SCRIPT_DIR/lib.sh"

for cmd in awk curl git make python3 readlink sha256sum tar unzip; do
    need_cmd "$cmd"
done

mkdir -p "$WORK_DIR" "$TOOLS_DIR" "$TOOLCHAINS_DIR" "$OUTPUT_DIR/tools"

checkout_exact "$KERNEL_REPO" "$KERNEL_COMMIT" "$KERNEL_DIR"

if git -C "$KERNEL_DIR/KernelSU-Next" rev-parse --is-inside-work-tree \
    >/dev/null 2>&1; then
    git -C "$KERNEL_DIR/KernelSU-Next" diff --quiet &&
        git -C "$KERNEL_DIR/KernelSU-Next" diff --cached --quiet ||
        die "refusing to overwrite local KernelSU Next changes"
fi
git -C "$KERNEL_DIR" submodule sync -- KernelSU-Next
git -C "$KERNEL_DIR" submodule update --init --depth 1 KernelSU-Next
checkout_exact "$KSU_REPO" "$KSU_COMMIT" "$KERNEL_DIR/KernelSU-Next"

[[ "$(readlink "$KERNEL_DIR/drivers/kernelsu")" == "../KernelSU-Next/kernel" ]] ||
    die "unexpected drivers/kernelsu link"

if [[ -n "${APOLLO_CLANG_DIR:-}" ]]; then
    [[ -x "$CLANG_DIR/bin/clang" ]] ||
        die "APOLLO_CLANG_DIR does not contain bin/clang: $CLANG_DIR"
else
    clang_archive="$TOOLCHAINS_DIR/$(basename "$CLANG_URL")"
    if [[ ! -x "$CLANG_DIR/bin/clang" ]]; then
        download_verified "$CLANG_URL" "$clang_archive" "$CLANG_SHA256"
        [[ "$(stat -c %s "$clang_archive")" == "$CLANG_SIZE" ]] ||
            die "unexpected Clang archive size"
        mkdir -p "$CLANG_DIR"
        tar -xzf "$clang_archive" -C "$CLANG_DIR"
    fi
fi

checkout_exact "$GCC_ARM_REPO" "$GCC_ARM_COMMIT" "$GCC_ARM_DIR"
checkout_exact "$GCC_AARCH64_REPO" "$GCC_AARCH64_COMMIT" "$GCC_AARCH64_DIR"

magisk_apk="$TOOLS_DIR/Magisk-$MAGISK_VERSION.apk"
download_verified "$MAGISK_APK_URL" "$magisk_apk" "$MAGISK_APK_SHA256"
unzip -p "$magisk_apk" lib/x86_64/libmagiskboot.so >"$TOOLS_DIR/magiskboot"
chmod 0755 "$TOOLS_DIR/magiskboot"

manager_apk="$OUTPUT_DIR/tools/KernelSU-Next-$KSU_MANAGER_VERSION.apk"
download_verified "$KSU_MANAGER_URL" "$manager_apk" "$KSU_MANAGER_SHA256"

activate_toolchains
printf 'kernel:  %s\n' "$(git -C "$KERNEL_DIR" rev-parse HEAD)"
printf 'ksu:     %s\n' "$(git -C "$KERNEL_DIR/KernelSU-Next" rev-parse HEAD)"
printf 'clang:  %s\n' "$(clang --version | head -n 1)"
printf 'manager: %s\n' "$manager_apk"
