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

for cmd in mktemp python3 sha256sum; do
    need_cmd "$cmd"
done
require_hash "$INPUT_BOOT" "$STOCK_BOOT_SHA256"

image="$OUTPUT_DIR/$variant/Image"
[[ -s "$image" ]] || die "missing $image; run scripts/build.sh $variant"
magiskboot="$TOOLS_DIR/magiskboot"
[[ -x "$magiskboot" ]] || die "missing magiskboot; run scripts/prepare.sh"

mkdir -p "$WORK_DIR/repack" "$OUTPUT_DIR/$variant"
repack_dir="$(mktemp -d "$WORK_DIR/repack/$variant.XXXXXXXX")"
candidate="$OUTPUT_DIR/$variant/boot.img"

cp "$INPUT_BOOT" "$repack_dir/stock-boot.img"
(
    cd "$repack_dir"
    "$magiskboot" unpack stock-boot.img
    [[ -f kernel && -f ramdisk.cpio && -f dtb ]] ||
        die "magiskboot did not extract the expected v2 boot components"
    cp "$image" kernel
    "$magiskboot" repack stock-boot.img "$candidate"
    "$magiskboot" cleanup
)

python3 "$SCRIPT_DIR/boot_info.py" "$candidate" \
    --compare "$INPUT_BOOT" \
    --expect-kernel "$image"

{
    printf 'variant=%s\n' "$variant"
    printf 'stock_boot_sha256=%s\n' "$STOCK_BOOT_SHA256"
    printf 'kernel_image_sha256=%s\n' "$(sha256_of "$image")"
    printf 'repacked_boot_sha256=%s\n' "$(sha256_of "$candidate")"
    printf 'note=AVB structures are preserved but their OEM digest is not valid after kernel replacement\n'
} >"$OUTPUT_DIR/$variant/boot-manifest.txt"

printf 'repacked %s boot: %s\n' "$variant" "$candidate"

