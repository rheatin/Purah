#include "PurahSMC.h"

#include <IOKit/IOKitLib.h>
#include <string.h>
#include <pthread.h>

typedef enum {
    kPurahSMCReadKey = 5,
    kPurahSMCWriteKey = 6,
    kPurahSMCGetKeyFromIndex = 8,
    kPurahSMCGetKeyInfo = 9
} PurahSMCSelector;

typedef struct {
    unsigned char major, minor, build, reserved;
    unsigned short release;
} SMCVersion;

typedef struct {
    unsigned short version, length;
    unsigned int cpuPLimit, gpuPLimit, memPLimit;
} SMCPlatLimitData;

typedef struct {
    unsigned int dataSize, dataType;
    unsigned char dataAttributes;
} SMCKeyInfoData;

typedef struct {
    unsigned int key;
    SMCVersion vers;
    SMCPlatLimitData pLimitData;
    SMCKeyInfoData keyInfo;
    unsigned char result, status, data8;
    unsigned int data32;
    unsigned char bytes[32];
} SMCKeyData_t;

static pthread_mutex_t purah_smc_mutex = PTHREAD_MUTEX_INITIALIZER;
static io_connect_t purah_smc_connection = 0;
static int purah_smc_service_absent = 0;

static io_connect_t purah_smc_open(void) {
    pthread_mutex_lock(&purah_smc_mutex);
    if (purah_smc_connection != 0) {
        io_connect_t conn = purah_smc_connection;
        pthread_mutex_unlock(&purah_smc_mutex);
        return conn;
    }
    if (purah_smc_service_absent) {
        pthread_mutex_unlock(&purah_smc_mutex);
        return 0;
    }
    CFMutableDictionaryRef matching = IOServiceMatching("AppleSMC");
    if (matching == NULL) {
        pthread_mutex_unlock(&purah_smc_mutex);
        return 0;
    }
    io_service_t service = IOServiceGetMatchingService(
        kIOMainPortDefault,
        matching
    );
    if (service == 0) {
        purah_smc_service_absent = 1;
        pthread_mutex_unlock(&purah_smc_mutex);
        return 0;
    }
    io_connect_t connection = 0;
    kern_return_t result = IOServiceOpen(service, mach_task_self(), 0, &connection);
    IOObjectRelease(service);
    if (result != KERN_SUCCESS) {
        pthread_mutex_unlock(&purah_smc_mutex);
        return 0;
    }
    purah_smc_connection = connection;
    pthread_mutex_unlock(&purah_smc_mutex);
    return connection;
}

static int purah_smc_call(const SMCKeyData_t *input, SMCKeyData_t *output) {
    io_connect_t connection = purah_smc_open();
    if (connection == 0) {
        return 0;
    }
    size_t output_size = sizeof(*output);
    memset(output, 0, output_size);
    pthread_mutex_lock(&purah_smc_mutex);
    kern_return_t kr = IOConnectCallStructMethod(
        connection,
        2,
        input,
        sizeof(*input),
        output,
        &output_size
    );
    pthread_mutex_unlock(&purah_smc_mutex);
    return kr == KERN_SUCCESS ? 1 : 0;
}

static unsigned int purah_four_cc(const char *key) {
    unsigned int value = 0;
    for (int index = 0; index < 4; index++) {
        value = (value << 8) | (unsigned char)key[index];
    }
    return value;
}

static void purah_unpack_four_cc(unsigned int code, char out_key[5]) {
    out_key[0] = (char)((code >> 24) & 0xFF);
    out_key[1] = (char)((code >> 16) & 0xFF);
    out_key[2] = (char)((code >> 8) & 0xFF);
    out_key[3] = (char)(code & 0xFF);
    out_key[4] = '\0';
}

static int purah_smc_fetch_key_info_struct(const char *key, SMCKeyInfoData *out_info) {
    if (key == NULL || out_info == NULL || strnlen(key, 5) != 4) {
        return 0;
    }
    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof input);
    input.key = purah_four_cc(key);
    input.data8 = kPurahSMCGetKeyInfo;
    if (!purah_smc_call(&input, &output)) {
        return 0;
    }
    if (output.result != 0 || output.keyInfo.dataSize == 0 || output.keyInfo.dataSize > 32) {
        return 0;
    }
    *out_info = output.keyInfo;
    return 1;
}

int purah_smc_get_key_info(const char *key, uint32_t *out_type, uint8_t *out_size) {
    SMCKeyInfoData info;
    if (!purah_smc_fetch_key_info_struct(key, &info)) {
        return 0;
    }
    if (out_type != NULL) {
        *out_type = info.dataType;
    }
    if (out_size != NULL) {
        *out_size = (uint8_t)info.dataSize;
    }
    return 1;
}

int purah_smc_get_key_info_with_attrs(
    const char *key,
    uint32_t *out_type,
    uint8_t *out_size,
    uint8_t *out_attrs
) {
    SMCKeyInfoData info;
    if (!purah_smc_fetch_key_info_struct(key, &info)) {
        return 0;
    }
    if (out_type != NULL) {
        *out_type = info.dataType;
    }
    if (out_size != NULL) {
        *out_size = (uint8_t)info.dataSize;
    }
    if (out_attrs != NULL) {
        *out_attrs = (uint8_t)info.dataAttributes;
    }
    return 1;
}

int purah_smc_read_raw(
    const char *key,
    void *out_bytes,
    uint8_t max_len,
    uint8_t *out_len
) {
    if (key == NULL || out_bytes == NULL || max_len == 0) {
        return 0;
    }
    SMCKeyInfoData info;
    if (!purah_smc_fetch_key_info_struct(key, &info)) {
        return 0;
    }
    if (info.dataSize > max_len) {
        return 0;
    }
    SMCKeyData_t read_input;
    SMCKeyData_t read_output;
    memset(&read_input, 0, sizeof read_input);
    read_input.key = purah_four_cc(key);
    read_input.keyInfo = info;
    read_input.data8 = kPurahSMCReadKey;
    if (!purah_smc_call(&read_input, &read_output)) {
        return 0;
    }
    if (read_output.result != 0) {
        return 0;
    }
    memcpy(out_bytes, read_output.bytes, info.dataSize);
    if (out_len != NULL) {
        *out_len = (uint8_t)info.dataSize;
    }
    return 1;
}

int purah_smc_write_raw(const char *key, const void *bytes, uint8_t len) {
    if (key == NULL || bytes == NULL || len == 0 || len > 32) {
        return 0;
    }
    SMCKeyInfoData info;
    if (!purah_smc_fetch_key_info_struct(key, &info)) {
        return 0;
    }
    if (info.dataSize != len) {
        return 0;
    }
    SMCKeyData_t write_input;
    SMCKeyData_t write_output;
    memset(&write_input, 0, sizeof write_input);
    write_input.key = purah_four_cc(key);
    write_input.keyInfo = info;
    write_input.data8 = kPurahSMCWriteKey;
    memcpy(write_input.bytes, bytes, len);
    if (!purah_smc_call(&write_input, &write_output)) {
        return 0;
    }
    return write_output.result == 0 ? 1 : 0;
}

int purah_smc_get_key_count(uint32_t *out_count) {
    if (out_count == NULL) {
        return 0;
    }
    unsigned char bytes[4];
    uint8_t length = 0;
    if (!purah_smc_read_raw("#KEY", bytes, sizeof bytes, &length) || length != 4) {
        return 0;
    }
    *out_count = ((uint32_t)bytes[0] << 24)
        | ((uint32_t)bytes[1] << 16)
        | ((uint32_t)bytes[2] << 8)
        | (uint32_t)bytes[3];
    return 1;
}

int purah_smc_get_key_at_index(
    uint32_t index,
    char out_key[5],
    uint32_t *out_type,
    uint8_t *out_size
) {
    if (out_key == NULL) {
        return 0;
    }
    SMCKeyData_t input;
    SMCKeyData_t output;
    memset(&input, 0, sizeof input);
    input.data8 = kPurahSMCGetKeyFromIndex;
    input.data32 = index;
    if (!purah_smc_call(&input, &output) || output.result != 0) {
        return 0;
    }
    purah_unpack_four_cc(output.key, out_key);
    if (out_type != NULL || out_size != NULL) {
        if (!purah_smc_get_key_info(out_key, out_type, out_size)) {
            if (out_type != NULL) *out_type = 0;
            if (out_size != NULL) *out_size = 0;
        }
    }
    return 1;
}

int purah_smc_read_number(const char *key, double *value) {
    if (key == NULL || value == NULL) {
        return 0;
    }
    SMCKeyInfoData info;
    if (!purah_smc_fetch_key_info_struct(key, &info)) {
        return 0;
    }

    SMCKeyData_t read_input;
    SMCKeyData_t read_output;
    memset(&read_input, 0, sizeof read_input);
    read_input.key = purah_four_cc(key);
    read_input.keyInfo = info;
    read_input.data8 = kPurahSMCReadKey;
    if (!purah_smc_call(&read_input, &read_output)) {
        return 0;
    }
    if (read_output.result != 0) {
        return 0;
    }

    unsigned char *bytes = read_output.bytes;
    unsigned int type = info.dataType;
    switch (type) {
    case 0x666c7420: { /* flt */
        if (info.dataSize < sizeof(float)) return 0;
        float decoded = 0;
        memcpy(&decoded, bytes, sizeof decoded);
        *value = decoded;
        return 1;
    }
    case 0x73703738: { /* sp78 */
        if (info.dataSize < 2) return 0;
        short decoded = (short)(((unsigned short)bytes[0] << 8) | bytes[1]);
        *value = decoded / 256.0;
        return 1;
    }
    case 0x66706532: { /* fpe2 */
        if (info.dataSize < 2) return 0;
        unsigned short decoded = ((unsigned short)bytes[0] << 8) | bytes[1];
        *value = decoded / 4.0;
        return 1;
    }
    case 0x75693820: /* ui8 */
        *value = bytes[0];
        return 1;
    case 0x75693136: /* ui16 */
        if (info.dataSize < 2) return 0;
        *value = ((unsigned short)bytes[0] << 8) | bytes[1];
        return 1;
    case 0x75693332: { /* ui32 */
        if (info.dataSize < 4) return 0;
        unsigned int decoded = ((unsigned int)bytes[0] << 24)
            | ((unsigned int)bytes[1] << 16)
            | ((unsigned int)bytes[2] << 8)
            | bytes[3];
        *value = decoded;
        return 1;
    }
    default:
        return 0;
    }
}
