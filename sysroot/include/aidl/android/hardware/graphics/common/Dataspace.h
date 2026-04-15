#pragma once
#include <cstdint>
namespace android::hardware::graphics::common::V1_2 {
enum class Dataspace : int32_t {
    UNKNOWN = 0x0,
    STANDARD_MASK = 63 << 16,
    STANDARD_BT709 = 1 << 16,
    STANDARD_BT601_625 = 2 << 16,
    STANDARD_BT601_625_UNADJUSTED = 3 << 16,
    STANDARD_BT601_525 = 4 << 16,
    STANDARD_BT601_525_UNADJUSTED = 5 << 16,
    STANDARD_BT2020 = 6 << 16,
    STANDARD_BT2020_CONSTANT_LUMINANCE = 7 << 16,
    RANGE_MASK = 7 << 27,
    RANGE_FULL = 1 << 27,
    RANGE_LIMITED = 2 << 27,
    RANGE_EXTENDED = 3 << 27,
};
}
