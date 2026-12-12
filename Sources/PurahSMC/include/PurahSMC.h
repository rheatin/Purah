#ifndef PURAH_SMC_H
#define PURAH_SMC_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/// Reads an AppleSMC key as a number.
///
/// Handles the scalar types the thermal keys use (`flt`, `sp78`, `fpe2`,
/// `ui8`, `ui16`, `ui32`). Returns 1 on success and 0 when the key is absent
/// or the value cannot be decoded.
int purah_smc_read_number(const char *key, double *value);

/// Reads the total number of AppleSMC keys (`#KEY`).
/// Returns 1 on success and 0 on failure.
int purah_smc_get_key_count(uint32_t *out_count);

/// Resolves the 4-character key at `index` via `kSMCGetKeyFromIndex`.
/// Writes a NUL-terminated 4-char key into `out_key`. When `out_type` or
/// `out_size` is non-NULL, also queries `kSMCGetKeyInfo`.
/// Returns 1 on success and 0 on failure.
int purah_smc_get_key_at_index(
    uint32_t index,
    char out_key[5],
    uint32_t *out_type,
    uint8_t *out_size
);

/// Queries the FourCC data type and byte size of `key` via `kSMCGetKeyInfo`.
/// Returns 1 on success and 0 on failure.
int purah_smc_get_key_info(
    const char *key,
    uint32_t *out_type,
    uint8_t *out_size
);

/// Queries the FourCC data type, byte size, and attribute flags of `key` via
/// `kSMCGetKeyInfo`. Bit `0x40` in `*out_attrs` indicates SMC write permission.
/// Returns 1 on success and 0 on failure.
int purah_smc_get_key_info_with_attrs(
    const char *key,
    uint32_t *out_type,
    uint8_t *out_size,
    uint8_t *out_attrs
);

/// Reads raw bytes for `key` into `out_bytes` (up to `max_len`).
/// Returns 1 on success and 0 on failure.
int purah_smc_read_raw(
    const char *key,
    void *out_bytes,
    uint8_t max_len,
    uint8_t *out_len
);

/// Writes `len` raw bytes to `key` via `kSMCWriteKey` (requires root privileges).
/// Returns 1 on success and 0 on failure.
int purah_smc_write_raw(
    const char *key,
    const void *bytes,
    uint8_t len
);

#ifdef __cplusplus
}
#endif

#endif /* PURAH_SMC_H */
