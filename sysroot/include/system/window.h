#pragma once
#include <cutils/native_handle.h>
#include <system/graphics.h>
#include <android/native_window.h>

/* Minimal system/window.h for cross-compilation */
#ifndef __ANDROID_VNDK__
#define __ANDROID_VNDK__
#endif

typedef struct ANativeWindowBuffer {
    struct { int reserved; } common;
    int width;
    int height;
    int stride;
    int format;
    int usage_deprecated;
    uintptr_t layerCount;
    void* reserved_proc[1];
    buffer_handle_t handle;
    uint64_t usage;
    void* reserved[4];
} ANativeWindowBuffer_t;
