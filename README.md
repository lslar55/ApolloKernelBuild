# Redmi K30S Ultra (`apollo`) MIUI 14 KernelSU Next 编译

本项目只针对 `V14.0.5.0.SJDCNXM`（Android 12），生成两份镜像：

1. `baseline`：相同第三方内核，但不包含 root。
2. `ksu`：在 baseline 上启用 KernelSU Next Legacy 手动 Hook。

必须先确认 baseline 能正常启动和使用，再测试 KSU。项目中的脚本不会自动
刷写手机。

## 固定范围

- 设备：Redmi K30S Ultra / Mi 10T，代号 `apollo`
- 原内核：`4.19.157-perf-g4388af90b0da`
- 原 boot SHA-256：
  `7c7b2fd1585459a67ed9a43f4b71cbbd1fa18cececc7986edb8d8fba00c7697c`
- 原 config SHA-256：
  `9116d7a74406149523da103d5bd91d539012958c0f4106adf5d395444b0e2a56`
- boot 格式：header v2、4096 字节页、未压缩 ARM64 `Image`、gzip
  ramdisk、独立 DTB、AVB footer

原 boot 头中的版本字段实际是 `11.0.0 / 2023-02`，虽然 MIUI 系统界面
显示 Android 12。脚本会原样保留这个字段。

小米没有公开这版 `4.19.157` 的精确源码。本项目固定使用
[`versions.env`](versions.env) 中记录的、支持 Apollo MIUI 的第三方
4.19.325 源码；它不是原厂内核的逐字节重编译。只有 baseline 真机测试
通过后，才能认为它与这台手机兼容。

## 编译电脑

使用 x86-64 Ubuntu 22.04 或 24.04，预留至少 25 GB：

```bash
sudo apt update
sudo apt install -y \
  bc bison build-essential curl flex git libelf-dev libssl-dev \
  make python3 rsync tar unzip xz-utils
```

如果你是复制整个项目目录，`input/` 已经包含本次提供的两个原始文件。
否则按下面的文件名放入，不要修改：

```bash
mkdir -p input
cp /path/to/boot.img input/boot.img
cp /path/to/.config input/stock.config
```

准备固定版本的源码、工具链、MagiskBoot 和管理器 APK：

```bash
bash ./scripts/prepare.sh
```

固定的 Clang 压缩包约 713 MiB。若已有兼容的解压目录，可跳过下载：

```bash
APOLLO_CLANG_DIR=/absolute/path/to/clang bash ./scripts/prepare.sh
```

这里从 Magisk APK 中提取的 `magiskboot` 仅用于拆包/回包，不会安装
Magisk，也不会用 Magisk 获取 root。

## 第一阶段：无 root 的 baseline

```bash
bash ./scripts/build.sh baseline
bash ./scripts/repack.sh baseline
```

产物：

```text
output/baseline/Image
output/baseline/boot.img
output/baseline/config
output/baseline/config.diff
output/baseline/manifest.txt
output/baseline/boot-manifest.txt
```

回包脚本会校验原 ramdisk 内容、DTB、命令行、header 元数据、镜像大小
上限以及 AVB footer 是否仍存在。替换内核必然使小米原 AVB 摘要失效，
因此只能在已解锁 bootloader 上测试；安装生成镜像后不要重新上锁。

先临时启动，不要直接刷写：

```bash
fastboot getvar product
fastboot getvar current-slot
fastboot boot output/baseline/boot.img
```

`product` 必须是 `apollo`。如果设备不支持 `fastboot boot`，先停止，不要
把永久刷写当作首次测试。

启动后至少检查：

- 触摸、亮度以及 144/120/90/60 Hz
- Wi-Fi、蓝牙、移动数据、通话和音频
- 前后相机和录像
- 指纹、距离和旋转传感器
- USB 数据、充电、息屏和唤醒
- 正常重启一次，确认能回到尚未修改的已安装系统

任一项目失败，都不要继续。

## 第二阶段：KernelSU Next

```bash
bash ./scripts/build.sh ksu
bash ./scripts/repack.sh ksu
adb install output/tools/KernelSU-Next-v3.3.0.apk
fastboot boot output/ksu/boot.img
```

KSU 构建会强制检查：

```text
CONFIG_KSU=y
CONFIG_KSU_MANUAL_HOOK=y
# CONFIG_KSU_KPROBES_HOOK is not set
# CONFIG_KPROBES is not set
```

这与原内核关闭 Kprobe 的配置一致。所选源码已经包含 Legacy 所需的五个
手动 Hook，脚本不会重复打补丁。

进入 Android 后打开 KernelSU Next，确认显示已安装。第一次只给一个临时
终端 root 权限，然后执行：

```sh
su -c id
```

输出应包含 `uid=0(root)`。

## 永久安装和回滚

只有两次临时启动都通过后，才重启到 bootloader，再次读取当前槽位：

```bash
fastboot getvar current-slot
```

只刷当前槽位；如果当前是 `b`，把下面的 `a` 改成 `b`：

```bash
fastboot flash boot_a output/ksu/boot.img
fastboot reboot
```

回滚时在同一个槽位刷回这次提供的原始镜像：

```bash
fastboot flash boot_a input/boot.img
fastboot reboot
```

不要同时刷两个槽位，也不要刷生成的 DTB、DTBO、`vbmeta` 或
`vendor_boot`；本项目刻意保留它们的原厂内容。MIUI OTA 可能覆盖
`boot`，更新前先恢复原 boot，更新后必须针对新版本重新制作。
