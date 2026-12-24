#ifndef CNVME_SMART_H
#define CNVME_SMART_H

#include <IOKit/IOKitLib.h>
#include <stdint.h>

/// Ukuran log SMART/Health NVMe (log page 0x02).
#define RESPITE_NVME_SMART_LENGTH 512

/// Baca log SMART NVMe dari `service` (node IORegistry "NVMe SMART Capable").
/// Baca-saja, tanpa root. `buffer` wajib RESPITE_NVME_SMART_LENGTH byte.
/// Jembatan C karena header NVMeSMARTLib Apple tidak diekspos ke Swift.
IOReturn respite_nvme_read_smart(io_service_t service, uint8_t *buffer);

#endif
