#include "encode.h"
#include "arena.h"
#include "upstream/nanoarrow_ipc.h"
#include <errno.h>

/* The input column slices and both output buffers are borrowed for one call.
 * The upstream encoder never owns a Rust allocation. Refuse any unexpected
 * request to grow a caller-owned buffer. */
static uint8_t *refuse_growth(struct ArrowBufferAllocator *a, uint8_t *p,
                              int64_t old, int64_t requested) {
    (void)a; (void)p; (void)old; (void)requested;
    return NULL;
}
static void keep_buffer(struct ArrowBufferAllocator *a, uint8_t *p, int64_t size) {
    (void)a; (void)p; (void)size;
}
static struct ArrowBuffer borrow_output(struct relm_ipc_output out) {
    struct ArrowBuffer b;
    ArrowBufferInit(&b);
    b.allocator = (struct ArrowBufferAllocator){refuse_growth, keep_buffer, NULL};
    b.data = out.data;
    b.capacity_bytes = out.capacity;
    return b;
}

static const enum ArrowType types[7] = {NANOARROW_TYPE_UINT32, NANOARROW_TYPE_UINT32,
    NANOARROW_TYPE_STRING, NANOARROW_TYPE_UINT32, NANOARROW_TYPE_STRING,
    NANOARROW_TYPE_UINT32, NANOARROW_TYPE_FLOAT};
static const char *const names[7] = {"prompt_id", "token_pos", "token", "layer",
                                     "component", "neuron", "value"};

static int encode_schema(struct ArrowIpcEncoder *encoder, struct relm_ipc_message *m,
                         struct ArrowError *error) {
    struct ArrowSchema schema;
    struct ArrowBuffer metadata;
    ArrowSchemaInit(&schema);
    ArrowBufferInit(&metadata);
    NANOARROW_RETURN_NOT_OK(ArrowSchemaSetTypeStruct(&schema, 7));
    for (int i = 0; i < 7; ++i) {
        NANOARROW_RETURN_NOT_OK(ArrowSchemaSetType(schema.children[i], types[i]));
        NANOARROW_RETURN_NOT_OK(ArrowSchemaSetName(schema.children[i], names[i]));
        if (i != 2) schema.children[i]->flags &= ~ARROW_FLAG_NULLABLE;
    }
    for (size_t i = 0; i < m->n_metadata; ++i) {
        const struct relm_ipc_bytes *pair = &m->metadata[2 * i];
        struct ArrowStringView key = {(const char *)pair[0].data, pair[0].length};
        struct ArrowStringView value = {(const char *)pair[1].data, pair[1].length};
        NANOARROW_RETURN_NOT_OK(ArrowMetadataBuilderAppend(&metadata, key, value));
    }
    NANOARROW_RETURN_NOT_OK(ArrowSchemaSetMetadata(&schema, (const char *)metadata.data));
    return ArrowIpcEncoderEncodeSchema(encoder, &schema, error);
}

static int encode_batch(struct ArrowIpcEncoder *encoder, struct relm_ipc_message *m,
                        struct ArrowError *error) {
    struct ArrowArrayView root, fields[7], *children[7];
    struct ArrowArray arrays[7] = {0}, parent = {0}, *array_children[7];
    const void *column_data[7][3] = {0}, *root_validity = NULL;
    parent.length = m->rows;
    parent.n_buffers = 1;
    parent.buffers = &root_validity;
    parent.n_children = 7;
    parent.children = array_children;
    ArrowArrayViewInitFromType(&root, NANOARROW_TYPE_STRUCT);
    root.array = &parent;
    root.children = children;
    root.n_children = 7;
    root.length = m->rows;
    root.null_count = 0;
    int offset = 0;
    for (int i = 0; i < 7; ++i) {
        children[i] = &fields[i];
        ArrowArrayViewInitFromType(children[i], types[i]);
        fields[i].length = m->rows;
        fields[i].null_count = i == 2 ? m->null_tokens : 0;
        /* The public encoder consumes both the view and its backing ArrowArray
         * descriptor. Keep the complete borrowed C Data tree live for the call. */
        array_children[i] = &arrays[i];
        arrays[i].length = m->rows;
        arrays[i].null_count = fields[i].null_count;
        arrays[i].n_buffers = ArrowArrayViewGetNumBuffers(children[i]);
        arrays[i].buffers = column_data[i];
        fields[i].array = &arrays[i];
        for (int j = 0; j < arrays[i].n_buffers; ++j) {
            const struct relm_ipc_bytes *b = &m->buffers[offset++];
            column_data[i][j] = b->length ? b->data : NULL;
            fields[i].buffer_views[j] = (struct ArrowBufferView){
                .data.as_uint8 = b->data, .size_bytes = b->length};
        }
    }
    if (offset != 16) return EINVAL;
    struct ArrowBuffer body = borrow_output(m->body);
    NANOARROW_RETURN_NOT_OK(ArrowIpcEncoderEncodeSimpleRecordBatch(encoder, &root,
                                                                   &body, error));
    m->body.length = body.size_bytes;
    return 0;
}

static int encode(void *arg) {
    struct relm_ipc_message *m = arg;
    struct ArrowIpcEncoder encoder;
    struct ArrowError error = {0};
    struct ArrowBuffer frame = borrow_output(m->frame);
    NANOARROW_RETURN_NOT_OK(ArrowIpcEncoderInit(&encoder));
    int status = m->buffers ? encode_batch(&encoder, m, &error)
                            : encode_schema(&encoder, m, &error);
    if (!status) status = ArrowIpcEncoderFinalizeBuffer(&encoder, 1, &frame);
    if (!status) m->frame.length = frame.size_bytes;
    /* Every internal allocation has message lifetime, including on a partial
     * initialization. Discard the arena as a whole after this function. */
    return status;
}
int relm_ipc_encode(struct relm_ipc_message *msg, void *memory, size_t capacity,
                    size_t *used) {
    msg->body.length = msg->frame.length = 0;
    return relm_ipc_scoped(memory, capacity, encode, msg, used);
}
