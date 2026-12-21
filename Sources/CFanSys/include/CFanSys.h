#ifndef CFANSYS_H
#define CFANSYS_H

#include <stdint.h>
#include <stddef.h>
#include <IOKit/IOKitLib.h>
#include <launch.h>
#include <notify.h>
#include <libproc.h>
#include <libkern/OSThermalNotification.h>

// The request and reply block of the AppleSMC user client. 80 bytes.
typedef struct {
    uint32_t key;             // 0
    uint8_t  version[6];      // 4
    uint8_t  pad0[2];         // 10
    uint8_t  limits[16];      // 12
    uint32_t dataSize;        // 28
    uint32_t dataType;        // 32
    uint8_t  dataAttributes;  // 36
    uint8_t  pad1[3];         // 37
    uint8_t  result;          // 40
    uint8_t  status;          // 41
    uint8_t  command;         // 42
    uint8_t  pad2;            // 43
    uint32_t index;           // 44
    uint8_t  bytes[32];       // 48
} fan_smc_block;

_Static_assert(sizeof(fan_smc_block) == 80, "SMC block must be 80 bytes");
_Static_assert(offsetof(fan_smc_block, dataSize) == 28, "dataSize offset");
_Static_assert(offsetof(fan_smc_block, result) == 40, "result offset");
_Static_assert(offsetof(fan_smc_block, command) == 42, "command offset");
_Static_assert(offsetof(fan_smc_block, bytes) == 48, "bytes offset");

// Sends one block. Returns the IOKit result, or kIOReturnUnderrun when the reply is not one block.
// The caller also checks `result`.
kern_return_t fan_smc_call(io_connect_t connection, fan_smc_block *block);

// CPU time of one process in nanoseconds, or -1 if it cannot be read.
int64_t fan_cpu_nanoseconds(int pid);

#endif
