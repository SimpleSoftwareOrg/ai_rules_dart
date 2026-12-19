#include <stdint.h>

#if defined(_WIN32)
#define EXPORT __declspec(dllexport)
#define IMPORT __declspec(dllimport)
#else
#define EXPORT __attribute__((visibility("default")))
#define IMPORT
#endif

IMPORT int32_t pair_add(int32_t a, int32_t b);

EXPORT int32_t twice_sum(int32_t a, int32_t b) { return 2 * pair_add(a, b); }
