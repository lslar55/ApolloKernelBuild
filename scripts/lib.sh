#!/usr/bin/env bash

set -euo pipefail

PROJECT_ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
# shellcheck source=../versions.env
source "$PROJECT_ROOT/versions.env"

WORK_DIR="$PROJECT_ROOT/.work"
KERNEL_DIR="$WORK_DIR/kernel"
TOOLS_DIR="$WORK_DIR/tools"
TOOLCHAINS_DIR="$WORK_DIR/toolchains"
CLANG_DIR="${APOLLO_CLANG_DIR:-$TOOLCHAINS_DIR/clang}"
GCC_ARM_DIR="$TOOLCHAINS_DIR/arm-linux-androideabi-4.9"
GCC_AARCH64_DIR="$TOOLCHAINS_DIR/aarch64-linux-android-4.9"
INPUT_BOOT="$PROJECT_ROOT/input/boot.img"
INPUT_CONFIG="$PROJECT_ROOT/input/stock.config"
OUTPUT_DIR="$PROJECT_ROOT/output"

die() {
    printf 'error: %s\n' "$*" >&2
    exit 1
}

need_cmd() {
    command -v "$1" >/dev/null 2>&1 || die "missing command: $1"
}

sha256_of() {
    sha256sum "$1" | awk '{print $1}'
}

require_hash() {
    local file="$1"
    local expected="$2"
    [[ -f "$file" ]] || die "missing file: $file"
    local actual
    actual="$(sha256_of "$file")"
    [[ "$actual" == "$expected" ]] ||
        die "SHA-256 mismatch for $file (expected $expected, got $actual)"
}

require_inputs() {
    require_hash "$INPUT_BOOT" "$STOCK_BOOT_SHA256"
    require_hash "$INPUT_CONFIG" "$STOCK_CONFIG_SHA256"
}

download_verified() {
    local url="$1"
    local destination="$2"
    local expected_sha256="$3"

    mkdir -p "$(dirname "$destination")"
    if [[ ! -f "$destination" ]] ||
        [[ "$(sha256_of "$destination")" != "$expected_sha256" ]]; then
        rm -f "$destination" "$destination.part"
        curl -fL --retry 3 --output "$destination.part" "$url"
        mv "$destination.part" "$destination"
    fi
    require_hash "$destination" "$expected_sha256"
}

checkout_exact() {
    local repo="$1"
    local commit="$2"
    local destination="$3"
    local fresh_checkout=0

    if ! git -C "$destination" rev-parse --is-inside-work-tree \
        >/dev/null 2>&1; then
        [[ ! -e "$destination" ]] ||
            die "$destination exists but is not a Git checkout"
        mkdir -p "$destination"
        git -C "$destination" init --quiet
        git -C "$destination" remote add origin "$repo"
        fresh_checkout=1
    fi

    [[ "$(git -C "$destination" remote get-url origin)" == "$repo" ]] ||
        die "unexpected origin in $destination"
    # A prior --no-checkout clone has an empty index and reports every HEAD
    # file as deleted even though no user files were changed.
    if [[ -z "$(git -C "$destination" ls-files)" ]]; then
        fresh_checkout=1
    fi
    if [[ "$fresh_checkout" -eq 0 ]]; then
        git -C "$destination" diff --quiet --ignore-submodules=all &&
            git -C "$destination" diff --cached --quiet \
                --ignore-submodules=all ||
            die "refusing to overwrite local changes in $destination"
    fi
    git -C "$destination" fetch --depth 1 origin "$commit"
    git -C "$destination" checkout --detach "$commit"
    [[ "$(git -C "$destination" rev-parse HEAD)" == "$commit" ]] ||
        die "failed to check out $commit in $destination"
}

kernel_make() {
    make -C "$KERNEL_DIR" \
        O="$1" \
        ARCH=arm64 \
        SUBARCH=arm64 \
        CC=clang \
        HOSTCC=gcc \
        LD=ld.lld \
        AS=llvm-as \
        AR=llvm-ar \
        NM=llvm-nm \
        OBJCOPY=llvm-objcopy \
        OBJDUMP=llvm-objdump \
        STRIP=llvm-strip \
        LLVM=1 \
        LLVM_IAS=1 \
        "${@:2}"
}

activate_toolchains() {
    [[ -x "$CLANG_DIR/bin/clang" ]] ||
        die "Clang is not prepared; run scripts/prepare.sh"
    export PATH="$CLANG_DIR/bin:$GCC_AARCH64_DIR/bin:$GCC_ARM_DIR/bin:$PATH"
    export ARCH=arm64
    export SUBARCH=arm64
    export CROSS_COMPILE=aarch64-linux-gnu-
    export CROSS_COMPILE_ARM32=arm-linux-gnueabi-
    export CROSS_COMPILE_COMPAT=arm-linux-gnueabi-
    export KBUILD_BUILD_USER="${KBUILD_BUILD_USER:-apollo}"
    export KBUILD_BUILD_HOST="${KBUILD_BUILD_HOST:-kernel-builder}"
}
