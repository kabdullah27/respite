#include "CNVMeSMART.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOCFPlugIn.h>
#include <IOKit/storage/nvme/NVMeSMARTLibExternal.h>
#include <string.h>

_Static_assert(sizeof(NVMeSMARTData) == RESPITE_NVME_SMART_LENGTH, "NVMe SMART log must be 512 bytes");

IOReturn respite_nvme_read_smart(io_service_t service, uint8_t *buffer) {
    if (service == IO_OBJECT_NULL || buffer == NULL) return kIOReturnBadArgument;

    IOCFPlugInInterface **plugin = NULL;
    SInt32 score = 0;
    IOReturn result = IOCreatePlugInInterfaceForService(
        service, kIONVMeSMARTUserClientTypeID, kIOCFPlugInInterfaceID, &plugin, &score);
    if (result != kIOReturnSuccess) return result;
    if (plugin == NULL) return kIOReturnNoResources;

    IONVMeSMARTInterface **smart = NULL;
    HRESULT query = (*plugin)->QueryInterface(
        plugin, CFUUIDGetUUIDBytes(kIONVMeSMARTInterfaceID), (LPVOID *)&smart);
    if (query == S_OK && smart != NULL) {
        NVMeSMARTData data;
        memset(&data, 0, sizeof(data));
        result = (*smart)->SMARTReadData(smart, &data);
        if (result == kIOReturnSuccess) memcpy(buffer, &data, sizeof(data));
        (*smart)->Release(smart);
    } else {
        result = kIOReturnUnsupported;
    }
    IODestroyPlugInInterface(plugin);
    return result;
}
