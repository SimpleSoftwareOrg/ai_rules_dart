cmake_minimum_required(VERSION 3.22.1)
project(dl_ext LANGUAGES C)
include(ExternalProject)
ExternalProject_Add(bad URL https://example.invalid/a.tar.gz)
