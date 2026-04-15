#pragma once
#include <string>
namespace aidl::android::hardware::graphics::common {
struct PlaneLayoutComponentType {
    static const std::string& R();
    static const std::string& G();
    static const std::string& B();
    static const std::string& A();
    static const std::string& CB();
    static const std::string& CR();
    static const std::string& Y();
    static const std::string& RAW();
};
}
