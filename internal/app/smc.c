// smc.c
#include "smc.h"
#include <os/lock.h>
#include <stdio.h>
#include <string.h>

#define SMC_KEYINFO_CACHE_SIZE 1024
#define SMC_KEYINFO_CACHE_MASK (SMC_KEYINFO_CACHE_SIZE - 1)

typedef struct {
  io_connect_t conn;
  unsigned int key;
  SMCKeyData_keyInfo_t info;
  unsigned char valid;
} SMCKeyInfoCacheEntry;

static SMCKeyInfoCacheEntry g_smcKeyInfoCache[SMC_KEYINFO_CACHE_SIZE];
static os_unfair_lock g_smcKeyInfoLock = OS_UNFAIR_LOCK_INIT;

static unsigned int smcKeyInfoSlot(io_connect_t conn, unsigned int key) {
  unsigned int h = key ^ ((unsigned int)conn * 2654435761u);
  h ^= h >> 16;
  return h & SMC_KEYINFO_CACHE_MASK;
}

static int smcKeyInfoCacheLookup(io_connect_t conn, unsigned int key,
                                 SMCKeyData_keyInfo_t *out) {
  unsigned int slot = smcKeyInfoSlot(conn, key);
  os_unfair_lock_lock(&g_smcKeyInfoLock);
  for (unsigned int i = 0; i < 8; i++) {
    SMCKeyInfoCacheEntry *e =
        &g_smcKeyInfoCache[(slot + i) & SMC_KEYINFO_CACHE_MASK];
    if (!e->valid) {
      break;
    }
    if (e->conn == conn && e->key == key) {
      *out = e->info;
      os_unfair_lock_unlock(&g_smcKeyInfoLock);
      return 1;
    }
  }
  os_unfair_lock_unlock(&g_smcKeyInfoLock);
  return 0;
}

static void smcKeyInfoCacheStore(io_connect_t conn, unsigned int key,
                                 const SMCKeyData_keyInfo_t *info) {
  unsigned int slot = smcKeyInfoSlot(conn, key);
  os_unfair_lock_lock(&g_smcKeyInfoLock);
  for (unsigned int i = 0; i < 8; i++) {
    SMCKeyInfoCacheEntry *e =
        &g_smcKeyInfoCache[(slot + i) & SMC_KEYINFO_CACHE_MASK];
    if (!e->valid || (e->conn == conn && e->key == key)) {
      e->conn = conn;
      e->key = key;
      e->info = *info;
      e->valid = 1;
      os_unfair_lock_unlock(&g_smcKeyInfoLock);
      return;
    }
  }
  SMCKeyInfoCacheEntry *e = &g_smcKeyInfoCache[slot];
  e->conn = conn;
  e->key = key;
  e->info = *info;
  e->valid = 1;
  os_unfair_lock_unlock(&g_smcKeyInfoLock);
}

static void smcKeyInfoCacheInvalidate(io_connect_t conn) {
  os_unfair_lock_lock(&g_smcKeyInfoLock);
  for (unsigned int i = 0; i < SMC_KEYINFO_CACHE_SIZE; i++) {
    if (g_smcKeyInfoCache[i].valid && g_smcKeyInfoCache[i].conn == conn) {
      g_smcKeyInfoCache[i].valid = 0;
    }
  }
  os_unfair_lock_unlock(&g_smcKeyInfoLock);
}

static unsigned int SMCFourCC(const char *value) {
  return ((unsigned int)(unsigned char)value[0] << 24) |
         ((unsigned int)(unsigned char)value[1] << 16) |
         ((unsigned int)(unsigned char)value[2] << 8) |
         (unsigned int)(unsigned char)value[3];
}

static int SMCIsType(unsigned int dataType, const char *type) {
  return dataType == SMCFourCC(type);
}

static void SMCTypeString(unsigned int dataType, char *out) {
  out[0] = (char)((dataType >> 24) & 0xff);
  out[1] = (char)((dataType >> 16) & 0xff);
  out[2] = (char)((dataType >> 8) & 0xff);
  out[3] = (char)(dataType & 0xff);
  out[4] = '\0';
}

static int SMCTypeIsScaled(unsigned int dataType) {
  char t[5] = {0};
  SMCTypeString(dataType, t);
  if (strcmp(t, "flt ") == 0)
    return 1;
  if (t[1] != 'p' || (t[0] != 'f' && t[0] != 's'))
    return 0;
  int frac = -1;
  if (t[3] >= '0' && t[3] <= '9')
    frac = t[3] - '0';
  else if (t[3] >= 'a' && t[3] <= 'f')
    frac = t[3] - 'a' + 10;
  else if (t[3] >= 'A' && t[3] <= 'F')
    frac = t[3] - 'A' + 10;
  return frac >= 0 && frac <= 16;
}

io_connect_t SMCOpen(void) {
  kern_return_t result;
  io_iterator_t iterator;
  io_object_t device;
  io_connect_t conn = 0;

  CFMutableDictionaryRef matchingDictionary = IOServiceMatching("AppleSMC");
  result = IOServiceGetMatchingServices(kIOMainPortDefault, matchingDictionary,
                                        &iterator);
  if (result != kIOReturnSuccess) {
    return 0;
  }

  device = IOIteratorNext(iterator);
  IOObjectRelease(iterator);

  if (device == 0) {
    return 0;
  }

  result = IOServiceOpen(device, mach_task_self(), 0, &conn);
  IOObjectRelease(device);

  if (result != kIOReturnSuccess) {
    return 0;
  }

  return conn;
}

kern_return_t SMCClose(io_connect_t conn) {
  smcKeyInfoCacheInvalidate(conn);
  return IOServiceClose(conn);
}

kern_return_t SMCCall(io_connect_t conn, int index,
                      SMCKeyData_t *inputStructure,
                      SMCKeyData_t *outputStructure) {
  size_t structureInputSize;
  size_t structureOutputSize;

  structureInputSize = sizeof(SMCKeyData_t);
  structureOutputSize = sizeof(SMCKeyData_t);

  return IOConnectCallStructMethod(conn, index, inputStructure,
                                   structureInputSize, outputStructure,
                                   &structureOutputSize);
}

static kern_return_t SMCCallChecked(io_connect_t conn, int index,
                                    SMCKeyData_t *inputStructure,
                                    SMCKeyData_t *outputStructure) {
  kern_return_t result =
      SMCCall(conn, index, inputStructure, outputStructure);
  if (result != kIOReturnSuccess) {
    return result;
  }
  if (outputStructure->result != 0) {
    return kIOReturnError;
  }
  return kIOReturnSuccess;
}

kern_return_t SMCReadKey(io_connect_t conn, const char *key,
                         SMCKeyData_t *val) {
  kern_return_t result;
  SMCKeyData_t inputStructure;
  SMCKeyData_t outputStructure;
  SMCKeyData_keyInfo_t keyInfo;

  memset(&inputStructure, 0, sizeof(SMCKeyData_t));
  memset(&outputStructure, 0, sizeof(SMCKeyData_t));
  memset(val, 0, sizeof(SMCKeyData_t));

  result = SMCGetKeyInfo(conn, key, &keyInfo);
  if (result != kIOReturnSuccess) {
    return result;
  }

  val->keyInfo.dataSize = keyInfo.dataSize;
  val->keyInfo.dataType = keyInfo.dataType;
  inputStructure.key = SMCFourCC(key);
  inputStructure.keyInfo.dataSize = keyInfo.dataSize;
  inputStructure.data8 = SMC_CMD_READ_BYTES;

  result =
      SMCCallChecked(conn, KERNEL_INDEX_SMC, &inputStructure, &outputStructure);
  if (result != kIOReturnSuccess) {
    return result;
  }

  memcpy(val->bytes, outputStructure.bytes, sizeof(outputStructure.bytes));
  return kIOReturnSuccess;
}

double SMCGetFloatValue(io_connect_t conn, const char *key) {
  SMCKeyData_t val;
  kern_return_t result = SMCReadKey(conn, key, &val);
  if (result != kIOReturnSuccess) {
    return 0.0;
  }

  unsigned int type = val.keyInfo.dataType;
  unsigned int size = val.keyInfo.dataSize;
  const unsigned char *b = (const unsigned char *)val.bytes;

  // IEEE 754 float — AppleSMC stores it native (little-endian) on this platform.
  if (SMCIsType(type, "flt ") && size >= sizeof(float)) {
    float f;
    memcpy(&f, b, sizeof(float));
    return (double)f;
  }
  // Unsigned big-endian integers.
  if (SMCIsType(type, "ui8 ") && size >= 1)
    return (double)b[0];
  if (SMCIsType(type, "ui16") && size >= 2)
    return (double)(((unsigned int)b[0] << 8) | b[1]);
  if (SMCIsType(type, "ui32") && size >= 4)
    return (double)(((unsigned int)b[0] << 24) | ((unsigned int)b[1] << 16) |
                    ((unsigned int)b[2] << 8) | b[3]);
  // Signed big-endian integers.
  if (SMCIsType(type, "si8 ") && size >= 1)
    return (double)(signed char)b[0];
  if (SMCIsType(type, "si16") && size >= 2)
    return (double)(short)(((unsigned int)b[0] << 8) | b[1]);

  // Fixed-point: "fpXY" (unsigned) / "spXY" (signed), where the last type char
  // is the number of fractional bits (hex) and the value is a big-endian 16-bit
  // raw scaled by 2^-frac. This is how many Macs encode fan RPM ("fpe2", /4) and
  // some temperatures ("sp78", /256); without it those keys decode to 0 — the
  // cause of fans reading 0 RPM on Macs that don't expose F*Ac as "flt ".
  unsigned char c0 = (type >> 24) & 0xff;
  unsigned char c1 = (type >> 16) & 0xff;
  unsigned char c3 = type & 0xff;
  if (c1 == 'p' && (c0 == 'f' || c0 == 's') && size >= 2) {
    int frac = -1;
    if (c3 >= '0' && c3 <= '9')
      frac = c3 - '0';
    else if (c3 >= 'a' && c3 <= 'f')
      frac = c3 - 'a' + 10;
    else if (c3 >= 'A' && c3 <= 'F')
      frac = c3 - 'A' + 10;
    if (frac >= 0 && frac <= 16) {
      unsigned int raw = ((unsigned int)b[0] << 8) | b[1];
      double v = (c0 == 's') ? (double)(short)raw : (double)raw;
      return v / (double)(1u << frac);
    }
  }

  return 0.0;
}

int SMCKeyTypeIsScaled(io_connect_t conn, const char *key) {
  SMCKeyData_keyInfo_t keyInfo;
  if (conn == 0 || key == NULL)
    return 0;
  if (SMCGetKeyInfo(conn, key, &keyInfo) != kIOReturnSuccess)
    return 0;
  return SMCTypeIsScaled(keyInfo.dataType);
}

kern_return_t SMCGetKeyTypeString(io_connect_t conn, const char *key, char *out,
                                  unsigned int outLen) {
  SMCKeyData_keyInfo_t keyInfo;
  if (out == NULL || outLen < 5)
    return kIOReturnBadArgument;
  out[0] = '\0';
  if (conn == 0 || key == NULL)
    return kIOReturnError;
  if (SMCGetKeyInfo(conn, key, &keyInfo) != kIOReturnSuccess)
    return kIOReturnError;
  SMCTypeString(keyInfo.dataType, out);
  return kIOReturnSuccess;
}

int SMCGetKeyCount(io_connect_t conn) {
  SMCKeyData_t val;
  kern_return_t result = SMCReadKey(conn, "#KEY", &val);
  if (result != kIOReturnSuccess) {
    // printf("SMCGetKeyCount: SMCReadKey failed with result %d\n", result);
    return 0;
  }

  unsigned int count = 0;
  count = ((unsigned char)val.bytes[0] << 24) |
          ((unsigned char)val.bytes[1] << 16) |
          ((unsigned char)val.bytes[2] << 8) | (unsigned char)val.bytes[3];
  // printf("SMCGetKeyCount: Found %d keys\n", count);
  return count;
}

kern_return_t SMCGetKeyFromIndex(io_connect_t conn, int index,
                                 char *outputKey) {
  kern_return_t result;
  SMCKeyData_t inputStructure;
  SMCKeyData_t outputStructure;

  memset(&inputStructure, 0, sizeof(SMCKeyData_t));
  memset(&outputStructure, 0, sizeof(SMCKeyData_t));

  inputStructure.data8 = SMC_CMD_READ_INDEX;
  inputStructure.data32 = index;

  result =
      SMCCallChecked(conn, KERNEL_INDEX_SMC, &inputStructure, &outputStructure);
  if (result != kIOReturnSuccess) {
    return result;
  }

  unsigned int key = outputStructure.key;
  outputKey[0] = (key >> 24) & 0xFF;
  outputKey[1] = (key >> 16) & 0xFF;
  outputKey[2] = (key >> 8) & 0xFF;
  outputKey[3] = key & 0xFF;
  outputKey[4] = '\0';

  return kIOReturnSuccess;
}

kern_return_t SMCGetKeyInfo(io_connect_t conn, const char *key,
                            SMCKeyData_keyInfo_t *keyInfo) {
  unsigned int fourcc = SMCFourCC(key);
  if (smcKeyInfoCacheLookup(conn, fourcc, keyInfo)) {
    return kIOReturnSuccess;
  }

  kern_return_t result;
  SMCKeyData_t inputStructure;
  SMCKeyData_t outputStructure;

  memset(&inputStructure, 0, sizeof(SMCKeyData_t));
  memset(&outputStructure, 0, sizeof(SMCKeyData_t));

  inputStructure.key = fourcc;
  inputStructure.data8 = SMC_CMD_READ_KEYINFO;

  result =
      SMCCallChecked(conn, KERNEL_INDEX_SMC, &inputStructure, &outputStructure);
  if (result != kIOReturnSuccess) {
    return result;
  }

  *keyInfo = outputStructure.keyInfo;
  smcKeyInfoCacheStore(conn, fourcc, keyInfo);
  return kIOReturnSuccess;
}

kern_return_t SMCWriteKey(io_connect_t conn, const char *key,
                          unsigned int dataType, SMCBytes_t bytes,
                          unsigned int dataSize) {
  SMCKeyData_t inputStructure;
  SMCKeyData_t outputStructure;

  memset(&inputStructure, 0, sizeof(SMCKeyData_t));
  memset(&outputStructure, 0, sizeof(SMCKeyData_t));

  inputStructure.key = (key[0] << 24) | (key[1] << 16) | (key[2] << 8) | key[3];
  inputStructure.data8 = SMC_CMD_WRITE_BYTES;
  inputStructure.keyInfo.dataSize = dataSize;
  inputStructure.keyInfo.dataType = dataType;
  memcpy(inputStructure.bytes, bytes, dataSize);

  return SMCCallChecked(conn, KERNEL_INDEX_SMC, &inputStructure,
                        &outputStructure);
}

kern_return_t SMCSetFloat(io_connect_t conn, const char *key, float value) {
  // First read the key info to get the correct data type and size
  SMCKeyData_keyInfo_t keyInfo;
  kern_return_t result = SMCGetKeyInfo(conn, key, &keyInfo);
  if (result != kIOReturnSuccess) {
    return result;
  }

  SMCBytes_t bytes;
  memset(bytes, 0, sizeof(bytes));
  if (SMCIsType(keyInfo.dataType, "flt ") &&
      keyInfo.dataSize >= sizeof(float)) {
    memcpy(bytes, &value, sizeof(float));
  } else if (SMCIsType(keyInfo.dataType, "ui8 ") &&
             keyInfo.dataSize >= 1) {
    if (value < 0.0f || value > 255.0f) {
      return kIOReturnBadArgument;
    }
    bytes[0] = (char)(unsigned char)value;
  } else if (SMCIsType(keyInfo.dataType, "ui16") && keyInfo.dataSize >= 2) {
    if (value < 0.0f || value > 65535.0f) {
      return kIOReturnBadArgument;
    }
    unsigned int raw = (unsigned int)value;
    bytes[0] = (char)((raw >> 8) & 0xff);
    bytes[1] = (char)(raw & 0xff);
  } else if (SMCIsType(keyInfo.dataType, "ui32") && keyInfo.dataSize >= 4) {
    if (value < 0.0f || value > 4294967295.0f) {
      return kIOReturnBadArgument;
    }
    unsigned int raw = (unsigned int)value;
    bytes[0] = (char)((raw >> 24) & 0xff);
    bytes[1] = (char)((raw >> 16) & 0xff);
    bytes[2] = (char)((raw >> 8) & 0xff);
    bytes[3] = (char)(raw & 0xff);
  } else {
    // Fixed-point "fpXY"/"spXY": big-endian 16-bit raw scaled by 2^frac,
    // mirroring the decode in SMCGetFloatValue. Intel-era fan keys (F0Tg,
    // F0Mn, ...) are "fpe2" — without this branch those writes were
    // rejected as unsupported and fan control silently did nothing.
    unsigned int type = keyInfo.dataType;
    unsigned char c0 = (type >> 24) & 0xff;
    unsigned char c1 = (type >> 16) & 0xff;
    unsigned char c3 = type & 0xff;
    int frac = -1;
    if (c3 >= '0' && c3 <= '9')
      frac = c3 - '0';
    else if (c3 >= 'a' && c3 <= 'f')
      frac = c3 - 'a' + 10;
    else if (c3 >= 'A' && c3 <= 'F')
      frac = c3 - 'A' + 10;
    if (c1 != 'p' || (c0 != 'f' && c0 != 's') || frac < 0 || frac > 16 ||
        keyInfo.dataSize < 2) {
      return kIOReturnUnsupported;
    }
    double scaled = (double)value * (double)(1u << frac);
    if (c0 == 's') {
      if (scaled < -32768.0 || scaled > 32767.0)
        return kIOReturnBadArgument;
      short raw = (short)scaled;
      bytes[0] = (char)(((unsigned short)raw >> 8) & 0xff);
      bytes[1] = (char)((unsigned short)raw & 0xff);
    } else {
      if (scaled < 0.0 || scaled > 65535.0)
        return kIOReturnBadArgument;
      unsigned int raw = (unsigned int)scaled;
      bytes[0] = (char)((raw >> 8) & 0xff);
      bytes[1] = (char)(raw & 0xff);
    }
  }

  return SMCWriteKey(conn, key, keyInfo.dataType, bytes, keyInfo.dataSize);
}
