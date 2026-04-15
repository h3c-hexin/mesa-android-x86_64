# Mesa for Android 16 x86-64 (Intel GPU)

Cross-compiled Mesa graphics drivers (iris + anv) for Android 16 x86-64 with Intel Panther Lake GPU support.

## Features

- **OpenGL ES**: 1.x / 2.0 / 3.0 / 3.1 / 3.2 (via iris Gallium driver)
- **Vulkan**: 1.4 with Intel Ray Tracing (via anv driver)
- **EGL**: Android platform
- **Gralloc**: IMapper5/GraphicBufferMapper integration (not android-stub)

## Quick Build

```bash
# Prerequisites: NDK r29, modify libc++ ABI (see BUILD_GUIDE.md)
./build.sh 26.0.4
```

## Deploy

```bash
adb root && adb remount
adb push releases/26.0.4/libEGL_mesa.so       /vendor/lib64/egl/
adb push releases/26.0.4/libGLESv1_CM_mesa.so /vendor/lib64/egl/
adb push releases/26.0.4/libGLESv2_mesa.so    /vendor/lib64/egl/
adb push releases/26.0.4/vulkan.intel.so      /vendor/lib64/hw/
adb push releases/26.0.4/libgallium_dri.so    /vendor/lib64/
adb reboot
```

See [BUILD_GUIDE.md](BUILD_GUIDE.md) for full documentation.
