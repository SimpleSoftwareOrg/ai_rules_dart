#include <cstdlib>
#include <iostream>
#include <string>

int main(int argc, char* argv[]) {
  int exit_code = 0;
  for (int i = 0; i < argc; ++i) {
    std::string arg(argv[i]);
    std::cout << "ARG[" << i << "]=" << arg << "\n";
    if (arg.rfind("--exit-code=", 0) == 0) {
      exit_code = std::atoi(arg.c_str() + 12);
    }
  }
  return exit_code;
}
