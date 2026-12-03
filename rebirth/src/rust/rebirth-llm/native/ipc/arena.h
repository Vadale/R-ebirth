#ifndef RELM_IPC_ARENA_H
#define RELM_IPC_ARENA_H
#include <stddef.h>

typedef int (*relm_ipc_operation)(void *arg);
int relm_ipc_scoped(void *memory, size_t capacity, relm_ipc_operation operation,
                    void *arg, size_t *used);
void *relm_ipc_alloc(size_t size);
void *relm_ipc_aligned_alloc(size_t alignment, size_t size);
void *relm_ipc_resize(void *ptr, size_t size);
void *relm_ipc_calloc(size_t count, size_t size);
void relm_ipc_free(void *ptr);
#endif
