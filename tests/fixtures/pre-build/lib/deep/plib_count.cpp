// C++ half of the pre-build fixture's library, two directories down so that
// reach-sources needs `**`. std::string is what makes the link need
// libstdc++ (`-lstdc++` in link-flags), as a C++ library such as libhs does.
#include <cstddef>
#include <cstdint>
#include <string>

namespace {
struct Counter {
    virtual ~Counter() = default;
    virtual int count(const std::string &s) const = 0;
};
struct Vowels : Counter {
    int count(const std::string &s) const override {
        int n = 0;
        for (char c : s)
            if (std::string("aeiou").find(c) != std::string::npos) n++;
        return n;
    }
};
}  // namespace

extern "C" int plib_count(const uint8_t *data, size_t size) {
    Vowels v;
    const Counter &c = v;
    return c.count(std::string(reinterpret_cast<const char *>(data), size));
}

extern "C" int plib_count_unused(void) {
    return 7;
}
