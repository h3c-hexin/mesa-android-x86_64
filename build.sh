#!/bin/bash
# Mesa Android 16 x86-64 (Intel iris + anv) 一键构建脚本
# 使用方法: ./build.sh [26.0.4|25.3.6]
#
# 前提条件:
#   1. Android NDK r29 已安装在 ~/Android/Sdk/ndk/android-ndk-r29/
#   2. NDK libc++ ABI 已修改（__ndk1 -> __1），见 BUILD_GUIDE.md
#   3. sysroot/ 目录存在（设备库+头文件+pkgconfig）
#   4. 主机已安装: python3, pip3(meson/ninja/patchelf), wget, unzip, pkg-config

set -e

MESA_VERSION="${1:-26.0.4}"
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SYSROOT="$SCRIPT_DIR/sysroot"
NDK_PATH="$HOME/Android/Sdk/ndk/android-ndk-r29"
TOOLCHAIN="$NDK_PATH/toolchains/llvm/prebuilt/linux-x86_64"
WORK_DIR="$SCRIPT_DIR/build-work"
RELEASE_DIR="$SCRIPT_DIR/releases/$MESA_VERSION"

echo "============================================"
echo "  Mesa $MESA_VERSION for Android 16 x86-64"
echo "============================================"

# ---- 检查前提条件 ----
echo "[1/8] 检查前提条件..."
for cmd in meson ninja patchelf wget unzip pkg-config python3; do
    command -v $cmd >/dev/null 2>&1 || { echo "错误: 缺少 $cmd"; exit 1; }
done
[ -d "$NDK_PATH" ] || { echo "错误: NDK 不存在: $NDK_PATH"; exit 1; }
[ -d "$SYSROOT/lib" ] || { echo "错误: sysroot 不存在: $SYSROOT/lib"; exit 1; }
[ -d "$SYSROOT/include" ] || { echo "错误: sysroot headers 不存在: $SYSROOT/include"; exit 1; }

# 检查 NDK ABI 修改
ABI_NS=$(grep "_LIBCPP_ABI_NAMESPACE" "$TOOLCHAIN/sysroot/usr/include/c++/v1/__config_site" | awk '{print $3}')
if [ "$ABI_NS" != "__1" ]; then
    echo "错误: NDK libc++ ABI 未修改 (当前: $ABI_NS, 需要: __1)"
    echo "请执行: sed -i 's/__ndk1/__1/' $TOOLCHAIN/sysroot/usr/include/c++/v1/__config_site"
    exit 1
fi
echo "  前提条件检查通过"

# ---- 安装主机构建依赖 (LLVM等) ----
echo "[2/8] 安装主机构建依赖..."
LOCAL_ROOT="/tmp/local-root"
if [ ! -f "$LOCAL_ROOT/usr/lib/llvm-20/bin/llvm-config" ]; then
    echo "  下载 LLVM/Clang 开发包..."
    mkdir -p /tmp/local-deps
    cd /tmp/local-deps
    apt-get download llvm-20-dev llvm-20 libllvm20 libclc-20-dev libclc-20 \
        libpolly-20-dev libclang-20-dev libclang-cpp20-dev libclang-cpp20 \
        clang-20 spirv-tools libllvmspirvlib-20-dev libllvmspirvlib20.1 \
        libclang-common-20-dev bison flex libfl-dev m4 libelf-dev libelf1t64 2>/dev/null
    for f in *.deb; do dpkg-deb -x "$f" "$LOCAL_ROOT/"; done

    # 修复 pkg-config 路径
    sed -i "s|prefix=/usr|prefix=$LOCAL_ROOT/usr|" \
        "$LOCAL_ROOT/usr/lib/pkgconfig/libclc.pc" \
        "$LOCAL_ROOT/usr/lib/x86_64-linux-gnu/pkgconfig/LLVMSPIRVLib.pc" 2>/dev/null
    sed -i "s|prefix=/usr|prefix=$LOCAL_ROOT/usr|; s|libdir=\${prefix}/lib$|libdir=\${prefix}/lib/x86_64-linux-gnu|" \
        "$LOCAL_ROOT/usr/lib/x86_64-linux-gnu/pkgconfig/LLVMSPIRVLib.pc" 2>/dev/null
    sed -i "s|prefix=/usr|prefix=$LOCAL_ROOT/usr|" \
        "$LOCAL_ROOT/usr/lib/x86_64-linux-gnu/pkgconfig/SPIRV-Tools.pc" 2>/dev/null
    cd "$SCRIPT_DIR"
fi

# glslangValidator
if [ ! -f "/tmp/glslang-bin/bin/glslangValidator" ]; then
    echo "  下载 glslangValidator..."
    wget -q "https://github.com/KhronosGroup/glslang/releases/download/main-tot/glslang-main-linux-Release.zip" -O /tmp/glslang.zip
    unzip -qo /tmp/glslang.zip -d /tmp/glslang-bin
    chmod +x /tmp/glslang-bin/bin/glslangValidator
fi

echo "  主机依赖就绪"

# ---- 设置环境变量 ----
export PATH="$LOCAL_ROOT/usr/bin:/tmp/glslang-bin/bin:$LOCAL_ROOT/usr/lib/llvm-20/bin:$PATH"
export PKG_CONFIG_PATH="$LOCAL_ROOT/usr/lib/pkgconfig:$LOCAL_ROOT/usr/lib/x86_64-linux-gnu/pkgconfig"
export LD_LIBRARY_PATH="$LOCAL_ROOT/usr/lib/llvm-20/lib:$LOCAL_ROOT/usr/lib/x86_64-linux-gnu"
export LIBRARY_PATH="$LD_LIBRARY_PATH"
export C_INCLUDE_PATH="$LOCAL_ROOT/usr/include:$LOCAL_ROOT/usr/lib/llvm-20/include"
export CPLUS_INCLUDE_PATH="$C_INCLUDE_PATH"
export BISON_PKGDATADIR="$LOCAL_ROOT/usr/share/bison"
export M4="$LOCAL_ROOT/usr/bin/m4"

# ---- 下载 Mesa 源码 ----
echo "[3/8] 准备 Mesa $MESA_VERSION 源码..."
MESA_DIR="$SCRIPT_DIR/mesa-$MESA_VERSION"
if [ ! -d "$MESA_DIR" ]; then
    TARBALL="$SCRIPT_DIR/mesa-$MESA_VERSION.tar.xz"
    if [ ! -f "$TARBALL" ]; then
        echo "  下载 mesa-$MESA_VERSION.tar.xz..."
        wget -q "https://archive.mesa3d.org/mesa-$MESA_VERSION.tar.xz" -O "$TARBALL"
    fi
    echo "  解压..."
    tar xf "$TARBALL" -C "$SCRIPT_DIR"
fi

# 应用 patch
PATCH_FILE="$SCRIPT_DIR/patches/mesa-$MESA_VERSION-fix-u_gralloc-deps.patch"
if [ -f "$PATCH_FILE" ]; then
    echo "  应用 patch..."
    cd "$MESA_DIR"
    patch -p1 -N < "$PATCH_FILE" 2>/dev/null || echo "  (patch 已应用或不需要)"
    cd "$SCRIPT_DIR"
fi

# ---- 构建 mesa_clc ----
MESA_CLC="/tmp/mesa-compiler-$MESA_VERSION"
echo "[4/8] 构建 mesa_clc 编译器..."
if [ ! -f "$MESA_CLC/bin/mesa_clc" ]; then
    cd "$MESA_DIR"
    rm -rf build-compiler
    meson setup build-compiler \
        -Dprefix="$MESA_CLC" \
        -Dbuildtype=release \
        -Dstrip=true \
        -Dplatforms= \
        -Dgallium-drivers= \
        -Dvulkan-drivers= \
        -Dmesa-clc=enabled \
        -Dinstall-mesa-clc=true \
        -Dmesa-clc-bundle-headers=enabled
    meson compile -C build-compiler
    meson install -C build-compiler
    cd "$SCRIPT_DIR"
fi
export PATH="$MESA_CLC/bin:$PATH"
echo "  mesa_clc 就绪: $(which mesa_clc)"

# ---- 配置交叉编译文件 ----
echo "[5/8] 配置交叉编译..."
CROSS_FILE="$HOME/.local/share/meson/cross/android-x86_64"
mkdir -p "$(dirname "$CROSS_FILE")"
cat > "$CROSS_FILE" << CROSSEOF
[constants]
ndk_path = '$NDK_PATH'
toolchain = ndk_path / 'toolchains/llvm/prebuilt/linux-x86_64'

[binaries]
ar = toolchain / 'bin/llvm-ar'
c = [toolchain / 'bin/x86_64-linux-android35-clang']
cpp = [toolchain / 'bin/x86_64-linux-android35-clang++', '-fno-exceptions', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables', '-L$SYSROOT/lib']
c_ld = 'lld'
cpp_ld = 'lld'
strip = toolchain / 'bin/llvm-strip'
pkg-config = '/usr/bin/pkg-config'

[built-in options]
pkg_config_path = '$SYSROOT/pkgconfig'

[host_machine]
system = 'android'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
CROSSEOF

# ---- 交叉编译 Mesa ----
echo "[6/8] 交叉编译 Mesa $MESA_VERSION..."
cd "$MESA_DIR"
rm -rf build-android-x86_64
meson setup build-android-x86_64 \
    --cross-file android-x86_64 \
    -Dbuildtype=release \
    -Dplatforms=android \
    -Dplatform-sdk-version=36 \
    -Dandroid-stub=false \
    -Dandroid-libbacktrace=disabled \
    -Degl=enabled \
    -Dgles1=enabled \
    -Dgles2=enabled \
    -Dglx=disabled \
    -Dgallium-drivers=iris \
    -Dvulkan-drivers=intel \
    -Dallow-fallback-for=libdrm \
    -Dmesa-clc=system \
    -Dintel-elk=false \
    -Dspirv-tools=disabled \
    -Dexpat=disabled \
    -Dcpp_link_args="-lc++"

meson compile -C build-android-x86_64
cd "$SCRIPT_DIR"

# ---- 打包 ----
echo "[7/8] 打包..."
BUILD="$MESA_DIR/build-android-x86_64"
NDK_STRIP="$TOOLCHAIN/bin/llvm-strip"
mkdir -p "$RELEASE_DIR"

cp "$BUILD/src/egl/libEGL.so"                     "$RELEASE_DIR/libEGL_mesa.so"
cp "$BUILD/src/mesa/glapi/es1api/libGLESv1_CM.so"  "$RELEASE_DIR/libGLESv1_CM_mesa.so"
cp "$BUILD/src/mesa/glapi/es2api/libGLESv2.so"     "$RELEASE_DIR/libGLESv2_mesa.so"
cp "$BUILD/src/intel/vulkan/libvulkan_intel.so"    "$RELEASE_DIR/vulkan.intel.so"
cp "$BUILD/src/gallium/targets/dri/libgallium_dri.so" "$RELEASE_DIR/libgallium_dri.so"

$NDK_STRIP "$RELEASE_DIR"/*.so
for f in "$RELEASE_DIR"/*.so; do
    patchelf --remove-rpath "$f"
done

# ---- 验证 ----
echo "[8/8] 验证..."
FAIL=0
for f in "$RELEASE_DIR"/*.so; do
    name=$(basename "$f")
    # 检查 libz.so.1
    if readelf -d "$f" 2>/dev/null | grep -q "libz.so.1"; then
        echo "  FAIL: $name 链接了 libz.so.1"
        FAIL=1
    fi
    # 检查 RUNPATH
    if readelf -d "$f" 2>/dev/null | grep -q "RUNPATH\|RPATH"; then
        echo "  FAIL: $name 包含 RUNPATH"
        FAIL=1
    fi
    # 检查架构
    if ! file "$f" | grep -q "x86-64"; then
        echo "  FAIL: $name 架构错误"
        FAIL=1
    fi
done

if [ $FAIL -eq 0 ]; then
    echo ""
    echo "============================================"
    echo "  构建成功！产物在: $RELEASE_DIR/"
    echo "============================================"
    ls -lh "$RELEASE_DIR/"
    echo ""
    echo "部署到设备:"
    echo "  adb root && adb remount"
    echo "  adb push $RELEASE_DIR/libEGL_mesa.so /vendor/lib64/egl/"
    echo "  adb push $RELEASE_DIR/libGLESv1_CM_mesa.so /vendor/lib64/egl/"
    echo "  adb push $RELEASE_DIR/libGLESv2_mesa.so /vendor/lib64/egl/"
    echo "  adb push $RELEASE_DIR/vulkan.intel.so /vendor/lib64/hw/"
    echo "  adb push $RELEASE_DIR/libgallium_dri.so /vendor/lib64/"
    echo "  adb reboot"
else
    echo "构建验证失败！"
    exit 1
fi
