#ifndef SPY_CORE_H
#define SPY_CORE_H
#include <stdint.h>
#include <stddef.h>
#ifdef __cplusplus
extern "C" {
#endif
/* Inputs are borrowed for the call. Output must be initialized {NULL,0}, not shared concurrently, and freed by spy_buffer_free. A live output is rejected without changing it.
 * 0 success, 1 malformed, 2 authentication, 3 randomness, 4 internal, 5 unsupported, 6 busy.
 * Payload input/output uses the validated SPY inner entry encoding. */
typedef struct { uint8_t *ptr; size_t len; } SpyBuffer;
int32_t spy_seal_password(const uint8_t*,size_t,const uint8_t*,size_t,SpyBuffer*);
int32_t spy_open_password(const uint8_t*,size_t,const uint8_t*,size_t,SpyBuffer*);
int32_t spy_seal_identity(const uint8_t*,size_t,const uint8_t*,size_t,SpyBuffer*);
int32_t spy_open_identity(const uint8_t*,size_t,const uint8_t*,size_t,SpyBuffer*);
void spy_buffer_free(SpyBuffer*);
#ifdef __cplusplus
}
#endif
#endif
