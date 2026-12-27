// SPDX-License-Identifier: Apache-2.0
// Definitions shared by the C files of CEMACore (not part of the public header).
#ifndef EMA_INTERNAL_H
#define EMA_INTERNAL_H
#include "onnxruntime_c_api.h"
#include "ema_core.h"
struct ema_ort_run { OrtRunOptions *options; const OrtApi *api; };
/// The one place where `config` becomes ONNX Runtime options, so that no engine can miss one. On failure *out is NULL.
OrtStatus *ema_session_options(const OrtApi *api, const ema_ort_config *config, OrtSessionOptions **out);
#endif
