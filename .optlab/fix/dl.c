// dl LIB...: dlopen each library as an app's System.loadLibrary would (RTLD_NOW), print LOADED or dlerror().
#include <dlfcn.h>
#include <stdio.h>
int main(int argc, char** argv) {
  for (int i = 1; i < argc; i++) {
    void* h = dlopen(argv[i], RTLD_NOW);
    printf("%s: %s\n", argv[i], h ? "LOADED" : dlerror());
  }
  return 0;
}
