cmake_minimum_required(VERSION 3.28)
project(relm_grammar_bridge LANGUAGES CXX)
add_library(relm-grammar STATIC grammar.cpp abi.cpp spill_lease.cpp projection.cpp)
target_compile_features(relm-grammar PRIVATE cxx_std_17)
set_target_properties(relm-grammar PROPERTIES POSITION_INDEPENDENT_CODE ON)
target_include_directories(relm-grammar PRIVATE
    "${RELM_LLAMA_SOURCE}/include"
    "${RELM_LLAMA_SOURCE}/src"
    "${RELM_LLAMA_SOURCE}/tools/mtmd"
    "${RELM_LLAMA_SOURCE}/ggml/include")
if(RELM_SPILL)
    enable_language(C)
    add_library(relm-ipc OBJECT ipc/encode.c ipc/arena.c ipc/core.c
        ipc/flatcc_runtime.c ipc/upstream/nanoarrow_ipc.c
        ../tests/support/ipc_reader.c)
    target_compile_features(relm-ipc PRIVATE c_std_11)
    target_include_directories(relm-ipc PRIVATE ipc ipc/upstream)
    target_compile_definitions(relm-ipc PRIVATE NANOARROW_DLL=)
    set_target_properties(relm-ipc PROPERTIES POSITION_INDEPENDENT_CODE ON
        C_VISIBILITY_PRESET hidden)
    target_sources(relm-grammar PRIVATE $<TARGET_OBJECTS:relm-ipc>)
endif()
install(TARGETS relm-grammar ARCHIVE DESTINATION lib)
