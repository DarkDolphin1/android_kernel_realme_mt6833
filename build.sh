#!/usr/bin/env bash
set -euo pipefail

# Kernel & out-of-tree directories (keep all build artifacts & toolchains outside kernel source root)
KERNEL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PARENT_DIR="$(dirname "${KERNEL_DIR}")"
OUT_DIR="${OUT_DIR:-${PARENT_DIR}/out}"
TOOLCHAIN_DIR="${TOOLCHAIN_DIR:-${PARENT_DIR}/toolchain}"

CLANG_DIR="${TOOLCHAIN_DIR}/clang-r383902"
CLANG_URL="https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/refs/heads/android11-release/clang-r383902.tar.gz"

GCC_NAME="arm-gnu-toolchain-14.2.rel1-x86_64-aarch64-none-linux-gnu"
GCC_DIR="${TOOLCHAIN_DIR}/${GCC_NAME}"
GCC_TARBALL="${TOOLCHAIN_DIR}/${GCC_NAME}.tar.xz"
GCC_URL="https://developer.arm.com/-/media/Files/downloads/gnu/14.2.rel1/binrel/${GCC_NAME}.tar.xz"

DEFCONFIG="${DEFCONFIG:-k6833v1_64_k419_defconfig}"
JOBS="${JOBS:-$(nproc)}"

mkdir -p "${TOOLCHAIN_DIR}" "${OUT_DIR}"

download_file() {
    local url="$1"
    local dest="$2"
    if command -v curl >/dev/null 2>&1; then
        curl -fL --retry 3 -o "${dest}" "${url}"
    elif command -v wget >/dev/null 2>&1; then
        wget -O "${dest}" "${url}"
    else
        echo "Error: neither curl nor wget is installed." >&2
        exit 1
    fi
}

# 1. Ensure AOSP clang-r383902 (Clang 11.0.1, per build.config.mtk.aarch64)
if [ ! -x "${CLANG_DIR}/bin/clang" ]; then
    echo "==> Downloading clang-r383902 to ${CLANG_DIR}..."
    clang_tgz="${TOOLCHAIN_DIR}/clang-r383902.tar.gz"
    download_file "${CLANG_URL}" "${clang_tgz}"
    mkdir -p "${CLANG_DIR}"
    tar -xzf "${clang_tgz}" -C "${CLANG_DIR}"
    rm -f "${clang_tgz}"
fi

# 2. Ensure Arm GNU Toolchain (aarch64-none-linux-gnu)
if [ ! -x "${GCC_DIR}/bin/aarch64-none-linux-gnu-elfedit" ]; then
    echo "==> Setting up ${GCC_NAME} in ${GCC_DIR}..."
    if [ ! -f "${GCC_TARBALL}" ]; then
        download_file "${GCC_URL}" "${GCC_TARBALL}"
    fi
    tar -xf "${GCC_TARBALL}" -C "${TOOLCHAIN_DIR}"
fi

# 3. Configure environment
export PATH="${CLANG_DIR}/bin:${GCC_DIR}/bin:${PATH}"
export LD_LIBRARY_PATH="${CLANG_DIR}/lib64:${LD_LIBRARY_PATH:-}"
export ARCH=arm64
export CROSS_COMPILE=aarch64-none-linux-gnu-

MAKE_ARGS=(
    -C "${KERNEL_DIR}"
    "O=${OUT_DIR}"
    "ARCH=arm64"
    "LLVM=1"
    "LLVM_IAS=1"
    "CROSS_COMPILE=aarch64-none-linux-gnu-"
    "HOSTCFLAGS=-DOPENSSL_ENGINE_STUBS"
    "KCFLAGS=-Wno-missing-braces -Wframe-larger-than=8192 -I${KERNEL_DIR}/drivers/misc/mediatek/scp/include"
    "CFLAGS_dpi_core.o=-Wno-missing-braces"
)

echo "==> Toolchain:"
clang --version | head -n 1
aarch64-none-linux-gnu-ld --version | head -n 1
echo "==> Output directory: ${OUT_DIR}"

# 4. Generate .config (with optional .config fragments passed as args)
if [ "$#" -gt 0 ]; then
    echo "==> Configuring ${DEFCONFIG} + fragments: $*"
    ARCH=arm64 "${KERNEL_DIR}/scripts/kconfig/merge_config.sh" -O "${OUT_DIR}" \
        "${KERNEL_DIR}/arch/arm64/configs/${DEFCONFIG}" "$@"
else
    echo "==> Configuring ${DEFCONFIG}..."
    make "${MAKE_ARGS[@]}" "${DEFCONFIG}"
fi

# 5. Build kernel Image.gz and loadable modules
echo "==> Building Image.gz and modules (-j${JOBS})..."
make "${MAKE_ARGS[@]}" -j"${JOBS}" Image.gz modules

# 6. Collect modules into ../out/modules_install
MOD_INSTALL_DIR="${OUT_DIR}/modules_install"
echo "==> Installing stripped modules to ${MOD_INSTALL_DIR}..."
make "${MAKE_ARGS[@]}" "INSTALL_MOD_PATH=${MOD_INSTALL_DIR}" INSTALL_MOD_STRIP=1 modules_install

echo ""
echo "==> Build complete!"
echo "    Kernel Image:    ${OUT_DIR}/arch/arm64/boot/Image"
echo "    Kernel Image.gz: ${OUT_DIR}/arch/arm64/boot/Image.gz"
echo "    Modules dir:     ${MOD_INSTALL_DIR}/lib/modules"
