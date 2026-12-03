#ifndef RELM_IPC_ENCODE_H
#define RELM_IPC_ENCODE_H
#include <stdint.h>
#include <stddef.h>
struct relm_ipc_bytes { const uint8_t *data; int64_t length; };
struct relm_ipc_output {
    uint8_t *data;
    int64_t capacity, length;
};
struct relm_ipc_message {
    struct relm_ipc_output frame, body;
    const struct relm_ipc_bytes *metadata;
    size_t n_metadata;
    const struct relm_ipc_bytes *buffers;
    int64_t rows, null_tokens;
};
int relm_ipc_encode(struct relm_ipc_message *msg, void *memory, size_t capacity,
                    size_t *used);
#endif
