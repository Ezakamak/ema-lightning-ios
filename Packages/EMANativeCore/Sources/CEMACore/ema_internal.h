// SPDX-License-Identifier: Apache-2.0
// Definitions shared by the C files of CEMACore (not part of the public header).
#ifndef EMA_INTERNAL_H
#define EMA_INTERNAL_H
#include "onnxruntime_c_api.h"
struct ema_ort_run { OrtRunOptions *options; const OrtApi *api; };
#endif
