#include <android/log.h>
#include <string>
#include "helper.h"

extern "C" __attribute__((visibility("default"))) int rdf_greet_sum(int a, int b) {
  std::string tag = "rdf_cmake";
  __android_log_print(ANDROID_LOG_INFO, tag.c_str(), "sum=%d", rdf_add(a, b));
  return rdf_add(a, b);
}

extern "C" __attribute__((visibility("default"))) const char* rdf_source_file(void) {
  return __FILE__;
}
