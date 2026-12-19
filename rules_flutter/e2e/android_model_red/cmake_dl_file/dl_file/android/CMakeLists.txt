cmake_minimum_required(VERSION 3.22.1)
project(dl_file LANGUAGES C)
file(DOWNLOAD "https://example.invalid/a.txt" "${CMAKE_CURRENT_BINARY_DIR}/a.txt")
