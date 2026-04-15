# Mesa Android 16 x86-64 (Intel GPU) 交叉编译指南

## 概述

本文档记录了在 Linux 主机上为 Android 16 (API 36) x86-64 平台交叉编译 Mesa 图形驱动（Intel iris + anv）的完整流程，包括遇到的问题和解决方案。

**目标硬件**: Intel Panther Lake (Lunar Lake) GPU (PCI ID 0x8086:0xb090)，xe 内核驱动  
**目标系统**: Android 16 (API level 36), x86-64  
**Mesa 版本**: 26.0.4（最新稳定版），25.3.6（同分支 bugfix 版本）  
**驱动**: iris (Gallium/OpenGL ES) + intel/anv (Vulkan)  
**功能**: EGL, GLES 1/2/3, Vulkan 1.4, Intel Ray Tracing  

## 目录结构

```
/home/hexin/tmp/mesa/
├── mesa-26.0.4/                # Mesa 26.0.4 源码（含修改）
├── mesa-25.3.6/                # Mesa 25.3.6 源码（含修改）
├── android-sysroot/            # Android 系统库和头文件（从设备提取）
│   ├── lib/                    # 从设备拉取的 .so 文件
│   ├── include/                # AOSP 头文件
│   └── pkgconfig/              # pkg-config 文件
├── releases/
│   ├── original-25.3.2/        # 设备原始 Mesa 库备份
│   ├── 25.3.6/                 # 编译好的 Mesa 25.3.6
│   └── 26.0.4/                 # 编译好的 Mesa 26.0.4
├── android-x86_64              # Meson 交叉编译文件
├── patches/                    # Celadon 参考 patches
└── BUILD_GUIDE.md              # 本文档
```

---

## 前置依赖

### 主机工具

```bash
# Python 包（如无 sudo 权限，使用 --break-system-packages）
pip3 install --break-system-packages meson ninja patchelf

# 从 GitHub 下载 glslangValidator
wget -q "https://github.com/KhronosGroup/glslang/releases/download/main-tot/glslang-main-linux-Release.zip" -O /tmp/glslang.zip
unzip /tmp/glslang.zip -d /tmp/glslang-bin
chmod +x /tmp/glslang-bin/bin/glslangValidator
export PATH="/tmp/glslang-bin/bin:$PATH"
```

### LLVM/Clang 开发包（用于构建 mesa_clc）

由于无 sudo 权限，手动下载 deb 包并解压到 `/tmp/local-root/`：

```bash
mkdir -p /tmp/local-deps /tmp/local-root
cd /tmp/local-deps
apt-get download llvm-20-dev llvm-20 libllvm20 libclc-20-dev libclc-20 \
    libpolly-20-dev libclang-20-dev libclang-cpp20-dev libclang-cpp20 \
    clang-20 spirv-tools libllvmspirvlib-20-dev libllvmspirvlib20.1 \
    libclang-common-20-dev bison flex libfl-dev m4 libelf-dev libelf1t64
for f in *.deb; do dpkg-deb -x "$f" /tmp/local-root/; done
```

**重要**：需修复 pkg-config 文件中的路径，将 `prefix=/usr` 改为 `prefix=/tmp/local-root/usr`：
- `/tmp/local-root/usr/lib/pkgconfig/libclc.pc`
- `/tmp/local-root/usr/lib/x86_64-linux-gnu/pkgconfig/SPIRV-Tools.pc`
- `/tmp/local-root/usr/lib/x86_64-linux-gnu/pkgconfig/LLVMSPIRVLib.pc`

### Android NDK r29

```bash
wget -q https://dl.google.com/android/repository/android-ndk-r29-linux.zip -O /tmp/android-ndk-r29-linux.zip
unzip -q /tmp/android-ndk-r29-linux.zip -d ~/Android/Sdk/ndk/
```

NDK r29 的 clang wrapper 最高到 API 35 (`x86_64-linux-android35-clang`)，但通过 `-Dplatform-sdk-version=36` 可以让 Mesa 内部使用 API 36 特性。

### NDK libc++ ABI 修改（关键！）

NDK 的 libc++ 使用 `__ndk1` ABI 命名空间，但 Android 设备系统库使用 `__1`。必须修改：

```bash
# 修改 NDK 的 __config_site
sed -i 's/#define _LIBCPP_ABI_NAMESPACE __ndk1/#define _LIBCPP_ABI_NAMESPACE __1/' \
    ~/Android/Sdk/ndk/android-ndk-r29/toolchains/llvm/prebuilt/linux-x86_64/sysroot/usr/include/c++/v1/__config_site
```

**不修改会导致**：链接时 `std::__ndk1::vector` 与设备 `libui.so` 中的 `std::__1::vector` 不匹配，产生 undefined symbol 错误。

---

## 从设备提取 Android 系统库和头文件

### 核心思路

Mesa 官方文档推荐使用 `android-stub=true` 进行交叉编译，但这会导致 **fallback gralloc**（`DRM_FORMAT_MOD_INVALID`），在 Intel Lunar Lake (xe 驱动) 上造成**显示花屏**。

**根本原因**：`android-stub` 模式下 Mesa 无法通过 IMapper5/GraphicBufferMapper 与设备 gralloc 通信，无法获取正确的 buffer tiling/modifier 信息。

**解决方案**：从设备提取真实的 Android 系统库，使用 `android-stub=false` 构建，启用 IMapper5 gralloc 集成。

### 提取设备库

```bash
mkdir -p android-sysroot/lib
adb root && adb remount

# 基础库
for lib in libcutils liblog libsync libnativewindow libhardware libz; do
    adb pull /system/lib64/${lib}.so android-sysroot/lib/
done

# IMapper5/gralloc 相关库
for lib in libui libgralloctypes libhidlbase libbinder_ndk libvndksupport \
           libutils libbase "libc++" libdrm libdrm_intel; do
    adb pull /system/lib64/${lib}.so android-sysroot/lib/ 2>/dev/null || \
    adb pull /vendor/lib64/${lib}.so android-sysroot/lib/ 2>/dev/null
done

# AIDL/HIDL 库
adb pull /system/lib64/android.hardware.graphics.allocator-V2-ndk.so android-sysroot/lib/
adb pull /system/lib64/android.hardware.graphics.mapper@4.0.so android-sysroot/lib/
adb pull /system/lib64/android.hardware.graphics.common-V6-ndk.so android-sysroot/lib/
```

### 下载 AOSP 头文件

头文件无法从设备获取，需要从 AOSP 仓库下载。使用以下脚本：

```bash
download_aosp() {
  local repo="$1" path="$2" dest="$3"
  mkdir -p "$(dirname "$dest")"
  curl -sL "https://android.googlesource.com/platform/$repo/+/refs/heads/main/$path?format=TEXT" \
    | base64 -d > "$dest"
}

INCLUDE="android-sysroot/include"

# hardware headers (注意: 从 include_all/ 路径下载)
for f in gralloc.h hardware.h gralloc1.h fb.h; do
    download_aosp "hardware/libhardware" "include_all/hardware/$f" "$INCLUDE/hardware/$f"
done

# cutils headers
download_aosp "system/core" "libcutils/include/cutils/trace.h" "$INCLUDE/cutils/trace.h"
download_aosp "system/core" "libcutils/include/cutils/native_handle.h" "$INCLUDE/cutils/native_handle.h"
download_aosp "system/core" "libcutils/include/cutils/properties.h" "$INCLUDE/cutils/properties.h"
download_aosp "system/core" "libcutils/include/cutils/compiler.h" "$INCLUDE/cutils/compiler.h"

# system headers
download_aosp "system/core" "libsystem/include/system/graphics.h" "$INCLUDE/system/graphics.h"
download_aosp "system/core" "libsystem/include/system/graphics-base-v1.0.h" "$INCLUDE/system/graphics-base-v1.0.h"
download_aosp "system/core" "libsystem/include/system/graphics-base-v1.1.h" "$INCLUDE/system/graphics-base-v1.1.h"
download_aosp "system/core" "libsystem/include/system/graphics-base-v1.2.h" "$INCLUDE/system/graphics-base-v1.2.h"

# vndk headers
download_aosp "frameworks/native" "libs/nativewindow/include/vndk/hardware_buffer.h" "$INCLUDE/vndk/hardware_buffer.h"
download_aosp "frameworks/native" "libs/nativewindow/include/vndk/window.h" "$INCLUDE/vndk/window.h"

# vndksupport
download_aosp "frameworks/native" "libs/vndksupport/include/vndksupport/linker.h" "$INCLUDE/vndksupport/linker.h"
```

### 需要手动创建的头文件

某些头文件是 AIDL 自动生成的，无法直接从 AOSP 仓库下载，需要手动创建最小化版本。详见 `android-sysroot/include/` 中的以下文件：

- `aidl/android/hardware/graphics/common/BufferUsage.h` — enum class
- `aidl/android/hardware/graphics/common/ChromaSiting.h` — enum class
- `aidl/android/hardware/graphics/common/Dataspace.h` — enum class（注意使用 `V1_2` 命名空间）
- `aidl/android/hardware/graphics/common/ExtendableType.h` — struct
- `aidl/android/hardware/graphics/common/PlaneLayout.h` — struct
- `aidl/android/hardware/graphics/common/PlaneLayoutComponent.h` — struct
- `aidl/android/hardware/graphics/common/PlaneLayoutComponentType.h` — struct
- `ui/GraphicBufferMapper.h` — 最小化声明（见下方）
- `system/window.h` — 最小化 ANativeWindowBuffer 定义
- `system/graphics-base.h` — 包含 v1.0/v1.1/v1.2
- `log/log.h` — 包装 android/log.h + log/log_main.h
- `sync/sync.h` — 内联 sync_wait() 实现
- `hardware/hwvulkan.h` — 最小化 hwvulkan 定义
- `apex/window.h` — 空 stub

### GraphicBufferMapper.h 最小化头文件（关键）

```cpp
#pragma once
#include <cstdint>
#include <vector>
#include <optional>
#include <mutex>
#include <cutils/native_handle.h>
#include <aidl/android/hardware/graphics/common/PlaneLayout.h>
#include <aidl/android/hardware/graphics/common/ChromaSiting.h>
#include <aidl/android/hardware/graphics/common/ExtendableType.h>
#include <aidl/android/hardware/graphics/common/Dataspace.h>

namespace android {
typedef int32_t status_t;
constexpr status_t OK = 0;

namespace hardware::graphics::common::V1_2 {
    // Forward declaration
}

template <typename TYPE>
class Singleton {
public:
    static TYPE& getInstance() {
        std::call_once(sOnce, []{ sInstance = new TYPE(); });
        return *sInstance;
    }
    static bool hasInstance();
protected:
    Singleton() {}
    static std::mutex sLock;
    static TYPE* sInstance;
    static std::once_flag sOnce;
};
template <typename TYPE> TYPE* Singleton<TYPE>::sInstance = nullptr;
template <typename TYPE> std::mutex Singleton<TYPE>::sLock;
template <typename TYPE> std::once_flag Singleton<TYPE>::sOnce;

class GraphicBufferMapper : public Singleton<GraphicBufferMapper> {
public:
    enum Version { GRALLOC_2 = 2, GRALLOC_3, GRALLOC_4, GRALLOC_5 };
    static inline GraphicBufferMapper& get() { return getInstance(); }
    Version getMapperVersion() const { return GRALLOC_5; }
    status_t getPixelFormatFourCC(buffer_handle_t handle, uint32_t* out);
    status_t getPixelFormatModifier(buffer_handle_t handle, uint64_t* out);
    status_t getPlaneLayouts(buffer_handle_t handle,
        std::vector<aidl::android::hardware::graphics::common::PlaneLayout>* out);
    status_t getChromaSiting(buffer_handle_t handle,
        aidl::android::hardware::graphics::common::ChromaSiting* out);
    status_t getDataspace(buffer_handle_t handle,
        hardware::graphics::common::V1_2::Dataspace* out);
private:
    friend class Singleton<GraphicBufferMapper>;
    GraphicBufferMapper();
};
} // namespace android
```

**关键点**：
- `get()` 必须是内联的，因为设备的 `libui.so` 没有导出这个符号（它通过 Singleton 模板内联）
- `getMapperVersion()` 也需要内联，返回 `GRALLOC_5`
- `getDataspace()` 的第二个参数必须是 `hardware::graphics::common::V1_2::Dataspace*`（不是 `void*`），否则 mangled name 不匹配

### pkg-config 文件

在 `android-sysroot/pkgconfig/` 目录下创建以下 `.pc` 文件：

```ini
# cutils.pc
prefix=/path/to/android-sysroot
libdir=${prefix}/lib
includedir=${prefix}/include
Name: cutils
Version: 36
Libs: -L${libdir} -lcutils
Cflags: -I${includedir}

# hardware.pc, log.pc, sync.pc, nativewindow.pc — 类似格式

# ui.pc (关键 - IMapper5 集成)
Name: ui
Version: 36
Libs: -L${libdir} -lui -lgralloctypes -lhidlbase -lbinder_ndk -lvndksupport -lutils -lbase -lc++
Cflags: -I${includedir}

# android.hardware.graphics.mapper.pc
Name: android.hardware.graphics.mapper
Version: 4.0
Libs: -L${libdir} -landroid.hardware.graphics.mapper@4.0 -lhidlbase
Cflags: -I${includedir}

# zlib.pc (必须指向设备的 libz.so，不能用主机的！)
Name: zlib
Version: 1.3.1
Libs: -L${libdir} -lz
Cflags: -I<ndk-sysroot>/usr/include
```

---

## 构建步骤

### 第1步：构建 mesa_clc 编译器（本地）

mesa_clc 是 Mesa 的 OpenCL C 编译器，交叉编译时需要先本地构建。

```bash
export PATH="/tmp/glslang-bin/bin:/tmp/local-root/usr/lib/llvm-20/bin:/tmp/local-root/usr/bin:$PATH"
export PKG_CONFIG_PATH="/tmp/local-root/usr/lib/pkgconfig:/tmp/local-root/usr/lib/x86_64-linux-gnu/pkgconfig"
export LD_LIBRARY_PATH="/tmp/local-root/usr/lib/llvm-20/lib:/tmp/local-root/usr/lib/x86_64-linux-gnu"
export LIBRARY_PATH="$LD_LIBRARY_PATH"
export C_INCLUDE_PATH="/tmp/local-root/usr/include:/tmp/local-root/usr/lib/llvm-20/include"
export CPLUS_INCLUDE_PATH="$C_INCLUDE_PATH"

cd mesa-26.0.4  # 或 mesa-25.3.6
meson setup build-compiler \
    -Dprefix=/tmp/mesa-compiler \
    -Dbuildtype=release \
    -Dstrip=true \
    -Dplatforms= \
    -Dgallium-drivers= \
    -Dvulkan-drivers= \
    -Dmesa-clc=enabled \
    -Dinstall-mesa-clc=true \
    -Dmesa-clc-bundle-headers=enabled   # 关键！捆绑 OpenCL 头文件

meson compile -C build-compiler
meson install -C build-compiler
export PATH="/tmp/mesa-compiler/bin:$PATH"
```

### 第2步：应用源码修改

Mesa 上游的 `src/util/u_gralloc/meson.build` 有两个 bug 需要修复：

```diff
--- a/src/util/u_gralloc/meson.build
+++ b/src/util/u_gralloc/meson.build
@@ -22,6 +22,7 @@
   c_args_for_u_gralloc += '-DUSE_IMAPPER4_METADATA_API'
   cpp_args_for_u_gralloc += '-DUSE_IMAPPER4_METADATA_API'
   options_for_u_gralloc += 'cpp_std=c++17'
+  deps_for_u_gralloc += dep_android_ui       # Bug fix 1: 缺少 dep_android_ui
 elif dep_android_mapper4.found()

@@ -47,4 +48,7 @@
   dependencies: deps_for_u_gralloc,
 )
 
-idep_u_gralloc = declare_dependency(link_with: _libmesa_u_gralloc)
+idep_u_gralloc = declare_dependency(          # Bug fix 2: 传递动态库依赖
+  link_with: _libmesa_u_gralloc,
+  dependencies: deps_for_u_gralloc,
+)
```

**不修复会导致**：`libvulkan_intel.so` 链接时找不到 `GraphicBufferMapper` 等 `libui.so` 的符号。

### 第3步：交叉编译

#### Meson 交叉编译文件

保存为 `~/.local/share/meson/cross/android-x86_64`：

```ini
[constants]
ndk_path = '/home/hexin/Android/Sdk/ndk/android-ndk-r29'
toolchain = ndk_path / 'toolchains/llvm/prebuilt/linux-x86_64'

[binaries]
ar = toolchain / 'bin/llvm-ar'
c = [toolchain / 'bin/x86_64-linux-android35-clang']
cpp = [toolchain / 'bin/x86_64-linux-android35-clang++', '-fno-exceptions', '-fno-unwind-tables', '-fno-asynchronous-unwind-tables', '-L/path/to/android-sysroot/lib']
c_ld = 'lld'
cpp_ld = 'lld'
strip = toolchain / 'bin/llvm-strip'
pkg-config = '/usr/bin/pkg-config'

[built-in options]
pkg_config_path = '/path/to/android-sysroot/pkgconfig'

[host_machine]
system = 'android'
cpu_family = 'x86_64'
cpu = 'x86_64'
endian = 'little'
```

**注意**：
- `cpp` 中不要用 `-static-libstdc++`，必须动态链接设备的 `libc++.so`
- `-L` 指向 android-sysroot/lib 让链接器找到设备库
- `pkg-config` 使用主机的，但 `pkg_config_path` 指向我们的 sysroot

#### 配置和编译

```bash
export PATH="/tmp/local-root/usr/bin:/tmp/mesa-compiler/bin:/tmp/glslang-bin/bin:$PATH"
export LD_LIBRARY_PATH="/tmp/local-root/usr/lib/llvm-20/lib:/tmp/local-root/usr/lib/x86_64-linux-gnu"
export BISON_PKGDATADIR="/tmp/local-root/usr/share/bison"
export M4="/tmp/local-root/usr/bin/m4"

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
```

### 构建产物说明

构建完成后产出以下 5 个 `.so` 文件：

| 文件名 | 设备路径 | 说明 |
|--------|----------|------|
| `vulkan.intel.so` | `/vendor/lib64/hw/` | Intel ANV Vulkan 1.4 驱动（含 Ray Tracing） |
| `libgallium_dri.so` | `/vendor/lib64/` | Gallium DRI 模块（iris 驱动，提供 OpenGL ES 1/2/3） |
| `libEGL_mesa.so` | `/vendor/lib64/egl/` | EGL 实现（Android 平台） |
| `libGLESv1_CM_mesa.so` | `/vendor/lib64/egl/` | OpenGL ES 1.x 入口 |
| `libGLESv2_mesa.so` | `/vendor/lib64/egl/` | OpenGL ES 2.0 / 3.0 / 3.1 / 3.2 入口 |

> **注意**：文件名与 Mesa 编译输出不同，需要按 Android 命名规范重命名（如 `libEGL.so` → `libEGL_mesa.so`，`libvulkan_intel.so` → `vulkan.intel.so`）。

### 第4步：打包

```bash
NDK_STRIP=~/Android/Sdk/ndk/android-ndk-r29/toolchains/llvm/prebuilt/linux-x86_64/bin/llvm-strip
BUILD=build-android-x86_64

cp $BUILD/src/egl/libEGL.so                    release/libEGL_mesa.so
cp $BUILD/src/mesa/glapi/es1api/libGLESv1_CM.so release/libGLESv1_CM_mesa.so
cp $BUILD/src/mesa/glapi/es2api/libGLESv2.so    release/libGLESv2_mesa.so
cp $BUILD/src/intel/vulkan/libvulkan_intel.so   release/vulkan.intel.so
cp $BUILD/src/gallium/targets/dri/libgallium_dri.so release/libgallium_dri.so

$NDK_STRIP release/*.so
patchelf --remove-rpath release/*.so  # 清除构建路径
```

### 第5步：部署到设备

```bash
adb root && adb remount
adb push release/libEGL_mesa.so       /vendor/lib64/egl/
adb push release/libGLESv1_CM_mesa.so /vendor/lib64/egl/
adb push release/libGLESv2_mesa.so    /vendor/lib64/egl/
adb push release/vulkan.intel.so      /vendor/lib64/hw/
adb push release/libgallium_dri.so    /vendor/lib64/
adb shell "chmod 644 /vendor/lib64/egl/*.so /vendor/lib64/hw/vulkan.intel.so /vendor/lib64/libgallium_dri.so"
adb reboot
```

---

## 遇到的问题和解决方案

### 问题 1：花屏（扫描线/撕裂）

**现象**：adb 截图正常，但物理屏幕出现水平条纹花屏  
**根因**：使用 `android-stub=true` 时，Mesa 的 fallback gralloc 设置 `modifier = DRM_FORMAT_MOD_INVALID`，无法获取正确的 buffer tiling 格式。Intel Lunar Lake (xe 驱动) 对 scanout buffer 的 tiling 格式要求严格。  
**解决**：改用 `android-stub=false`，从设备提取真实系统库，启用 IMapper5/GraphicBufferMapper gralloc 集成。

### 问题 2：黑屏（设备无响应）

**现象**：推送新库后设备黑屏，adb offline  
**根因**：编译时链接了主机的 `libz.so`（SONAME=`libz.so.1`），但 Android 设备上只有 `libz.so`（无版本后缀）。动态链接器找不到 `libz.so.1` 导致所有图形库加载失败。  
**解决**：从设备拉取 `libz.so` 放入 sysroot，并创建 `zlib.pc` 指向它。

### 问题 3：C++ ABI 不匹配

**现象**：链接时 undefined symbol `std::__ndk1::vector`  
**根因**：NDK 的 libc++ 使用 `__ndk1` ABI 命名空间，但设备系统库（如 `libui.so`）使用 AOSP 的 `__1` 命名空间。  
**解决**：修改 NDK 的 `__config_site` 将 `_LIBCPP_ABI_NAMESPACE` 从 `__ndk1` 改为 `__1`。

### 问题 4：Mesa 上游 meson.build bug

**现象**：`libvulkan_intel.so` 链接时找不到 `GraphicBufferMapper::get()` 等符号  
**根因**：`src/util/u_gralloc/meson.build` 中 `dep_android_ui` 没有加入依赖列表，且 `idep_u_gralloc` 没有传递动态库依赖。  
**解决**：手动修复两处 bug（添加 `deps_for_u_gralloc += dep_android_ui` 和修改 `declare_dependency` 传递 dependencies）。

### 问题 5：GraphicBufferMapper::get() 未导出

**现象**：链接时找不到 `android::GraphicBufferMapper::get()`  
**根因**：`get()` 在 AOSP 中是 `Singleton::getInstance()` 的内联函数，不在 `libui.so` 的导出符号表中。  
**解决**：在最小化头文件中将 `get()` 和 `getMapperVersion()` 声明为内联函数。

### 问题 6：RUNPATH 包含主机路径

**现象**：编译产物包含 `/home/hexin/...` 等主机路径  
**根因**：Meson 链接时自动添加 `-rpath` 指向 sysroot 和 subproject 路径。  
**解决**：使用 `patchelf --remove-rpath` 清除所有 RUNPATH。

### 问题 7：mesa_clc 找不到 opencl-c-base.h

**现象**：交叉编译时 mesa_clc 报错 `opencl-c-base.h file not found`  
**根因**：mesa_clc 需要 Clang 的 OpenCL 内置头文件，默认从 Clang resource dir 查找。  
**解决**：构建 mesa_clc 时使用 `-Dmesa-clc-bundle-headers=enabled` 将头文件捆绑到二进制中。

### 问题 8：AOSP 头文件下载时遇到符号链接

**现象**：从 android.googlesource.com 下载的头文件内容为相对路径（如 `../../include/cutils/trace.h`）  
**根因**：AOSP 仓库中某些头文件是符号链接，`?format=TEXT` 只返回链接内容。  
**解决**：需要尝试链接指向的实际路径（如 `include_all/` 或 `include/`）重新下载。

---

## 部署前检查清单

推送到设备前必须确认以下所有项目：

- [ ] 所有 `.so` 的 `NEEDED` 中 **不包含 `libz.so.1`**（应为 `libz.so`）
- [ ] 所有 `.so` **没有 RUNPATH/RPATH**（使用 `patchelf --remove-rpath` 清除）
- [ ] 所有 `.so` 的**架构是 x86-64**
- [ ] 所有依赖的 `.so` 在设备上都**能找到**（`/system/lib64/` 或 `/vendor/lib64/`）
- [ ] 文件**大小与本地一致**（推送后用 `ls -la` 对比）
- [ ] **备份了设备原始库**（以便回退）

```bash
# 验证脚本
for f in release/*.so; do
  echo "--- $(basename $f) ---"
  readelf -d "$f" | grep -E "NEEDED|RUNPATH" 
  file "$f" | grep "x86-64" && echo "OK" || echo "FAIL"
done
```

---

## 快速构建（一键脚本）

项目提供了 `build.sh` 一键构建脚本，自动完成源码下载、打 patch、构建 mesa_clc、交叉编译、strip、验证的全流程。

```bash
# 构建 Mesa 26.0.4
./build.sh 26.0.4

# 或构建 Mesa 25.3.6
./build.sh 25.3.6
```

脚本会自动：
1. 检查前提条件（NDK、sysroot、libc++ ABI 修改）
2. 下载并安装主机 LLVM 依赖（到 `/tmp/local-root/`）
3. 下载 Mesa 源码（从 `https://archive.mesa3d.org/`）
4. 应用 `patches/` 中的修复 patch
5. 构建 mesa_clc 本地编译器
6. 交叉编译 Mesa
7. Strip + 清除 RUNPATH + 验证
8. 输出到 `releases/<version>/`

**首次运行需要网络**（下载源码和依赖），后续重建可离线（源码已缓存）。

---

## 验证

```bash
# 检查 Mesa 版本
adb shell "strings /vendor/lib64/hw/vulkan.intel.so | grep 'Mesa 2'"

# 检查 IMapper5 是否生效
adb shell "logcat -d | grep 'IMapper'"
# 应显示: "Using IMapper 5 API"

# 检查 GPU 状态
adb shell "dumpsys gpu | head -20"
# glesVersion=196610 (0x30002 = GLES 3.2)
# vulkanVersion=4210688 (Vulkan 1.4.0)
# vkLoadingFailureCount=0
```
