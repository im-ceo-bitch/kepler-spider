#ifndef SPYDER_COMMUNICATION_H
#define SPYDER_COMMUNICATION_H
#include <stddef.h>
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
ptrdiff_t spyder_comm_verify_peer_v1(const uint8_t *host, size_t host_len, const uint8_t *proof, size_t proof_len, uint8_t *out, size_t capacity);
#ifdef __cplusplus
}
#endif
#endif
