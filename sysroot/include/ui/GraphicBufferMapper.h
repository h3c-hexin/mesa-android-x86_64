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
    // Forward declaration - actual definition in Dataspace.h
}

/* Minimal Singleton template matching AOSP's utils/Singleton.h ABI */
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
    enum Version {
        GRALLOC_2 = 2,
        GRALLOC_3,
        GRALLOC_4,
        GRALLOC_5,
    };

    static inline GraphicBufferMapper& get() { return getInstance(); }
    Version getMapperVersion() const { return GRALLOC_5; }

    status_t getPixelFormatFourCC(buffer_handle_t handle, uint32_t* outPixelFormatFourCC);
    status_t getPixelFormatModifier(buffer_handle_t handle, uint64_t* outPixelFormatModifier);
    status_t getPlaneLayouts(buffer_handle_t handle,
                             std::vector<aidl::android::hardware::graphics::common::PlaneLayout>* outPlaneLayouts);
    status_t getChromaSiting(buffer_handle_t handle,
                             aidl::android::hardware::graphics::common::ChromaSiting* outChromaSiting);
    status_t getDataspace(buffer_handle_t handle,
                          hardware::graphics::common::V1_2::Dataspace* outDataspace);

private:
    friend class Singleton<GraphicBufferMapper>;
    GraphicBufferMapper();
};

} // namespace android
