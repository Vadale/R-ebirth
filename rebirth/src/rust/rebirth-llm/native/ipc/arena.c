#include "arena.h"
#include <errno.h>
#include <setjmp.h>
#include <stdint.h>
#include <string.h>

/* All private encoder allocations belong to one message. The caller owns the
 * backing store, including on allocator failure. No R, Rust, file, or other
 * release callback is entered while the C recovery frame is active. */
struct arena {
    unsigned char *base;
    size_t capacity, used;
    jmp_buf failure;
};
static _Thread_local struct arena *current;

int relm_ipc_scoped(void *memory, size_t capacity, relm_ipc_operation operation,
                    void *arg, size_t *used) {
    if (current || !memory || !used) return EINVAL;
    struct arena scope = {.base = memory, .capacity = capacity};
    current = &scope;
    if (setjmp(scope.failure)) {
        current = NULL;
        *used = capacity;
        return ENOMEM;
    }
    int result = operation(arg);
    *used = scope.used;
    current = NULL;
    return result;
}

void *relm_ipc_aligned_alloc(size_t alignment, size_t size) {
    struct arena *a = current;
    if (alignment < _Alignof(size_t)) alignment = _Alignof(size_t);
    size_t left = a->capacity - a->used;
    if ((alignment & (alignment - 1)) || left < sizeof(size_t))
        longjmp(a->failure, 1);
    unsigned char *head = a->base + a->used + sizeof(size_t);
    size_t padding = (-(uintptr_t)head) & (alignment - 1);
    left -= sizeof(size_t);
    if (padding > left || size > left - padding)
        longjmp(a->failure, 1);
    unsigned char *ptr = head + padding;
    memcpy(ptr - sizeof(size_t), &size, sizeof(size));
    a->used += sizeof(size_t) + padding + size;
    return ptr;
}

void *relm_ipc_alloc(size_t size) {
    return relm_ipc_aligned_alloc(_Alignof(max_align_t), size);
}
void *relm_ipc_calloc(size_t count, size_t size) {
    if (count && size > SIZE_MAX / count) longjmp(current->failure, 1);
    return memset(relm_ipc_alloc(count * size), 0, count * size);
}
void *relm_ipc_resize(void *ptr, size_t size) {
    if (!ptr) return relm_ipc_alloc(size);
    size_t old;
    memcpy(&old, (unsigned char *)ptr - sizeof(old), sizeof(old));
    if (size <= old) return ptr;
    void *result = relm_ipc_alloc(size);
    return memcpy(result, ptr, old);
}
void relm_ipc_free(void *ptr) { (void)ptr; }
