#include "arena.h"
#define FLATCC_ALLOC relm_ipc_alloc
#define FLATCC_CALLOC relm_ipc_calloc
#define FLATCC_REALLOC relm_ipc_resize
#define FLATCC_FREE relm_ipc_free
#define FLATCC_ALIGNED_ALLOC relm_ipc_aligned_alloc
#define FLATCC_ALIGNED_FREE relm_ipc_free
#include "upstream/flatcc.c"
