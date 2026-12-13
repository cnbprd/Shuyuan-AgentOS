cmake_minimum_required(VERSION 3.16)
project(shuyuan_wg3d_link_smoke LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 17)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

add_executable(link_smoke tests/link_smoke.cpp)
target_include_directories(link_smoke PRIVATE include)
target_link_libraries(link_smoke PRIVATE ${CMAKE_DL_LIBS})
