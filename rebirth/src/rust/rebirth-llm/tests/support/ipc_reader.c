/* Test-only caller of Apache's decoder. The shared library does not reference
 * this static archive member. Every returned byte range is borrowed from the
 * input file or the caller's scratch until Rust copies it. */
#include "arena.h"
#include "upstream/nanoarrow_ipc.h"
#include <errno.h>
struct test_bytes { const uint8_t *data; int64_t length; };
struct decoded {
    struct test_bytes schema, record, metadata[20], columns[16];
    int64_t pairs, rows, consumed;
};
static struct ArrowBufferView view(struct test_bytes b) {
    return (struct ArrowBufferView){.data.as_uint8=b.data, .size_bytes=b.length};
}
static int read_header(struct ArrowIpcDecoder *decoder, struct test_bytes b,
                       struct ArrowError *e) {
    NANOARROW_RETURN_NOT_OK(ArrowIpcDecoderVerifyHeader(decoder,view(b),e));
    return ArrowIpcDecoderDecodeHeader(decoder,view(b),e);
}
static int read_message(void *arg) {
    struct decoded *msg = arg;
    struct ArrowError e = {0};
    struct ArrowIpcDecoder decoder;
    struct ArrowSchema schema;
    NANOARROW_RETURN_NOT_OK(ArrowIpcDecoderInit(&decoder));
    NANOARROW_RETURN_NOT_OK(read_header(&decoder,msg->schema,&e));
    NANOARROW_RETURN_NOT_OK(ArrowIpcDecoderDecodeSchema(&decoder,&schema,&e));
    if (schema.n_children != 7) return EINVAL;
    if (!msg->record.length) {
        struct ArrowMetadataReader r;
        NANOARROW_RETURN_NOT_OK(ArrowMetadataReaderInit(&r,schema.metadata));
        while (r.remaining_keys > 0) {
            struct ArrowStringView key, value;
            if (msg->pairs == 10) return EINVAL;
            NANOARROW_RETURN_NOT_OK(ArrowMetadataReaderRead(&r,&key,&value));
            msg->metadata[2*msg->pairs] = (struct test_bytes){(const uint8_t*)key.data,key.size_bytes};
            msg->metadata[2*msg->pairs+1] = (struct test_bytes){(const uint8_t*)value.data,value.size_bytes};
            ++msg->pairs;
        }
        msg->consumed = decoder.header_size_bytes;
        return 0;
    }
    NANOARROW_RETURN_NOT_OK(ArrowIpcDecoderSetSchema(&decoder,&schema,&e));
    NANOARROW_RETURN_NOT_OK(ArrowIpcDecoderSetEndianness(&decoder,decoder.endianness));
    NANOARROW_RETURN_NOT_OK(read_header(&decoder,msg->record,&e));
    int64_t h = decoder.header_size_bytes, b = decoder.body_size_bytes;
    if (h < 0 || b < 0 || h > msg->record.length || b > msg->record.length-h) return EINVAL;
    struct ArrowArrayView *root;
    struct ArrowBufferView body = {.data.as_uint8=msg->record.data+h,.size_bytes=b};
    NANOARROW_RETURN_NOT_OK(ArrowIpcDecoderDecodeArrayView(&decoder,body,-1,&root,&e));
    NANOARROW_RETURN_NOT_OK(ArrowArrayViewValidate(root,NANOARROW_VALIDATION_LEVEL_FULL,&e));
    int slot = 0;
    for (int i=0; i<7; ++i) {
        struct ArrowArrayView *f = root->children[i];
        for (int j=0; j<ArrowArrayViewGetNumBuffers(f); ++j) {
            if (slot==16) return EINVAL;
            struct ArrowBufferView buffer = f->buffer_views[j];
            msg->columns[slot++] = (struct test_bytes){buffer.data.as_uint8,buffer.size_bytes};
        }
    }
    msg->consumed=h+b;
    msg->rows=root->length;
    return slot==16 ? 0 : EINVAL;
}
int relm_test_read_ipc(struct decoded *message, void *memory, size_t capacity) {
    size_t used;
    return relm_ipc_scoped(memory,capacity,read_message,message,&used);
}
