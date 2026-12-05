#pragma once

#include <cstddef>

#include "SimulatorHeap.h"

// Host stand-in for the firmware's lib/hal/HalMemory.h (upstream a71161f31).
// The host has one modelled heap, so the default heap is the simheap figures,
// the same ones ESP.getFreeHeap()/getMaxAllocHeap() report here.
class HalMemory {
 public:
  struct HeapStats {
    size_t freeBytes;
    size_t totalBytes;
    size_t minFreeBytes;
    size_t largestBlockBytes;
  };

  static HeapStats getDefaultHeap() {
    return {simheap::freeBytes(), simheap::totalBytes(), simheap::minFreeBytes(), simheap::maxAllocBytes()};
  }
};
