// clpc_keys.h - report IDs of the AppleCLPC CPU, ANE and whole-chip energy
// counters.
// No CoreFoundation here, so clpc_keys_test.go can exercise it directly.
//
// macOS 27 stops refreshing the IOReport "Energy Model" CPU and ANE counters
// for readers without a private entitlement. The AppleCLPC driver still serves
// its own cumulative energy reports to any reader, but it does not list them
// among its channels: they have to be asked for by ID. The ID of a report is
// (table index << 32) | key, where the key is specific to the driver of each
// chip family and the index to the OS release.
//
// The indices and keys below are those of macmon v0.12.2
// (https://github.com/vladkens/macmon, MIT, Copyright (c) vladkens), which
// extracts them from Apple's kernelcaches; see its docs/clpc-discovery.md.
// They cover macOS 27.0 - 27.2.1. An unknown driver or another major release
// yields 0 and the callers fall back to the sources used before.
#ifndef CLPC_KEYS_H
#define CLPC_KEYS_H

#include <stdint.h>
#include <string.h>

#define CLPC_OS_MAJOR 27
#define CLPC_CPU_ENERGY_INDEX 16
#define CLPC_ANE_ENERGY_INDEX 24
#define CLPC_CHIP_ENERGY_INDEX 9
#define CLPC_DCS_ENERGY_INDEX 27
// Group and channel names the reports are subscribed under.
#define CLPC_GROUP "CLPC"
#define CLPC_CPU_ENERGY_NAME "CPU Energy"
#define CLPC_ANE_ENERGY_NAME "ANE"
#define CLPC_CHIP_ENERGY_NAME "Package Energy"
#define CLPC_DCS_ENERGY_NAME "DCS"

typedef enum {
  CLPC_COUNTER_CPU = 0,
  CLPC_COUNTER_ANE = 1,
  // The whole chip: the blocks above and those with no counter of their own.
  CLPC_COUNTER_CHIP = 2,
  // The memory controller and its link to the memory, which the DRAM
  // figures do not include.
  CLPC_COUNTER_DCS = 3
} ClpcCounter;

typedef struct {
  const char *bundle;
  uint32_t cpu;
  uint32_t ane;
  uint32_t chip;
  uint32_t dcs;
} ClpcDriverKeys;

// One aggregate counter of each kind per driver, covering both dies on Ultra.
static const ClpcDriverKeys kClpcDriverKeys[] = {
    {"com.apple.driver.AppleT6000CLPCv3", 0x47479059, 0x9aaa17f8, 0x3c7af4b5, 0x05cac729},
    {"com.apple.driver.AppleT6002CLPC", 0xb501816b, 0x14d5a574, 0xe16c1380, 0x2d7b7fb2}, // M1 Ultra
    {"com.apple.driver.AppleT6020CLPC", 0xe301cd75, 0x7415fb0f, 0x9877104c, 0x5f31a20f},
    {"com.apple.driver.AppleT6022CLPC", 0x76f5fd21, 0x3c097307, 0xef56ddf3, 0xfa865a91},
    {"com.apple.driver.AppleT6030CLPC", 0xbe03a01a, 0xb8990c38, 0xd9ac8450, 0xb5944c6a},
    {"com.apple.driver.AppleT6031CLPC", 0xd81e0084, 0x313a3be1, 0xfc3fce99, 0x10cb1f6a},
    {"com.apple.driver.AppleT6032CLPC", 0xf4a21308, 0x63dc8e25, 0xfaa8ecc3, 0x8cc13c13},
    {"com.apple.driver.AppleT6041CLPC", 0x263cf1f0, 0x7849fb5c, 0xf70848a3, 0x8fc8575c},
    {"com.apple.driver.AppleT6050CLPC", 0xd3ab60bb, 0x8c0f1c59, 0x958cfda5, 0x3d89affa}, // M5 Max
    {"com.apple.driver.AppleT6050dCLPC", 0x18b3010e, 0x188bd883, 0x9ee79a95, 0x0b3c717e},
    {"com.apple.driver.AppleT8103CLPCv3", 0x2cdd31f2, 0x0667fb81, 0xd6858d06, 0x31d3e1e7},
    {"com.apple.driver.AppleT8112CLPC", 0xb5435137, 0xea089c36, 0x824bcad4, 0x9a6e145a}, // M2
    {"com.apple.driver.AppleT8122CLPC", 0x54b51c99, 0x960afe2f, 0x9709cb31, 0x0d802b66},
    {"com.apple.driver.AppleT8132CLPC", 0x4a854d94, 0x1ff4a9ec, 0x6ab990d0, 0xe34048d2},
    {"com.apple.driver.AppleT8140CLPC", 0x9bf54436, 0x569d941b, 0x7f14616c, 0x53442391},
    {"com.apple.driver.AppleT8142CLPC", 0x43708744, 0xbc5efdf0, 0xa65ab9a8, 0x2b8d7fec}, // M5
    {"com.apple.driver.AppleT8152CLPC", 0x485d4bfc, 0x9380c6bb, 0xf6ed063b, 0x4e80dc41}, // M6
};

// Report ID of an energy counter (nJ) of the driver with this bundle
// identifier on this macOS major release; 0 when it is not known.
static inline uint64_t clpcEnergyReportID(const char *bundle, int osMajor,
                                          ClpcCounter counter) {
  if (bundle == NULL || osMajor != CLPC_OS_MAJOR)
    return 0;
  for (size_t i = 0; i < sizeof(kClpcDriverKeys) / sizeof(kClpcDriverKeys[0]);
       i++) {
    if (strcmp(kClpcDriverKeys[i].bundle, bundle) != 0)
      continue;
    if (counter == CLPC_COUNTER_ANE)
      return ((uint64_t)CLPC_ANE_ENERGY_INDEX << 32) | kClpcDriverKeys[i].ane;
    if (counter == CLPC_COUNTER_DCS)
      return ((uint64_t)CLPC_DCS_ENERGY_INDEX << 32) | kClpcDriverKeys[i].dcs;
    if (counter == CLPC_COUNTER_CHIP)
      return ((uint64_t)CLPC_CHIP_ENERGY_INDEX << 32) | kClpcDriverKeys[i].chip;
    return ((uint64_t)CLPC_CPU_ENERGY_INDEX << 32) | kClpcDriverKeys[i].cpu;
  }
  return 0;
}

#endif
