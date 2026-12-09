#ifndef SPYDER_COMMUNICATION_H
#define SPYDER_COMMUNICATION_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
ptrdiff_t spyder_light_verify_v1(const uint8_t *trusted, size_t trusted_len, const uint8_t *proof, size_t proof_len, uint8_t *out, size_t capacity);
ptrdiff_t spyder_comm_verify_peer_v1(const uint8_t *host, size_t host_len, const uint8_t *proof, size_t proof_len, uint8_t *out, size_t capacity);
/* Available only in a native build with transport + signal-lab. Calls must
 * be serialized. Persist callback returns 1 only after trusted durable save.
 * The storage key points to exactly 32 bytes, transport is a libp2p keypair.
 * command output capacity must be exactly 4194304 bytes. No reentrant calls. */
/* Local secret generation. Output buffer must be exactly 4096 bytes. */
ptrdiff_t spyder_comm_generate_keys_v1(uint8_t *out, size_t capacity);
typedef struct SpyderNativeHost SpyderNativeHost;
typedef int32_t (*SpyderCheckpointPersist)(void *context, const uint8_t *bytes, size_t length);
SpyderNativeHost *spyder_comm_host_open_v1(const uint8_t *config, size_t length, const uint8_t *storage_key, const uint8_t *transport, size_t transport_length, SpyderCheckpointPersist persist, void *context);
ptrdiff_t spyder_comm_host_command_v1(SpyderNativeHost *host, const uint8_t *input, size_t length, uint8_t *out, size_t capacity);
void spyder_comm_host_close_v1(SpyderNativeHost *host);
#ifdef __cplusplus
}
#endif
#endif
