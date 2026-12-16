cmake_minimum_required(VERSION 3.22.1)
project(greeter LANGUAGES C CXX)

add_library(greeter SHARED
  ../src/greeter.cpp
  ../src/helper.c
)
target_include_directories(greeter PRIVATE ../src)
find_library(log-lib log)
target_link_libraries(greeter PRIVATE ${log-lib})
