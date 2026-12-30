#pragma once
#include <string>
namespace harmonygal {
// Creates a fresh private directory. The caller publishes it only on success.
std::string ExpandWebPackage(const std::string& archive, const std::string& dest);
}
