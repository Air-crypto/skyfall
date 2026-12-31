#ifndef SKYFALL_DECODER_H
#define SKYFALL_DECODER_H

#include "onnxruntime_c_api.h"
#include <stdbool.h>
#include <math.h>
#include <string.h>
#include <stdlib.h>

// No additional runtime is linked. The caller resolves the public API of
// the same ONNX Runtime already used by the pinned Parakeet installation.
typedef struct {
    const OrtApi *api;
    OrtEnv *env;
    OrtMemoryInfo *cpu;
    OrtSession *prediction, *joint;
} SkyfallPrediction;

typedef struct {
    int32_t token, frame;
} SkyfallEmission;

static inline bool skyfall_ort_ok(const OrtApi *api, OrtStatus *status) {
    if (!status) return true;
    api->ReleaseStatus(status);
    return false;
}

static inline void skyfall_prediction_free(SkyfallPrediction *p) {
    if (!p) return;
    const OrtApi *api = p->api;
    if (p->joint) api->ReleaseSession(p->joint);
    if (p->prediction) api->ReleaseSession(p->prediction);
    if (p->cpu) api->ReleaseMemoryInfo(p->cpu);
    if (p->env) api->ReleaseEnv(p->env);
    free(p);
}

static inline SkyfallPrediction *skyfall_prediction_create(void *get_base,
    const void *prediction, size_t n, const void *joint, size_t m) {
    if (!get_base || !prediction || !joint || !n || !m) return NULL;
    const OrtApiBase *base = ((const OrtApiBase *(*)(void))get_base)();
    const OrtApi *api = base ? base->GetApi(ORT_API_VERSION) : NULL;
    if (!api) return NULL;
    SkyfallPrediction *p = (SkyfallPrediction *)calloc(1, sizeof(*p));
    if (!p) return NULL;
    p->api = api;
    OrtSessionOptions *opts = NULL;
    bool ok = skyfall_ort_ok(api, api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "skyfall", &p->env))
        && skyfall_ort_ok(api, api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &p->cpu))
        && skyfall_ort_ok(api, api->CreateSessionOptions(&opts))
        && skyfall_ort_ok(api, api->SetIntraOpNumThreads(opts, 1))
        && skyfall_ort_ok(api, api->SetInterOpNumThreads(opts, 1))
        && skyfall_ort_ok(api, api->CreateSessionFromArray(p->env, prediction, n, opts, &p->prediction))
        && skyfall_ort_ok(api, api->CreateSessionFromArray(p->env, joint, m, opts, &p->joint));
    if (opts) api->ReleaseSessionOptions(opts);
    if (!ok) {
        skyfall_prediction_free(p);
        return NULL;
    }
    return p;
}

static inline bool skyfall_tensor(SkyfallPrediction *p, void *x, size_t bytes, int64_t *shape,
    size_t rank, ONNXTensorElementDataType dtype, OrtValue **out) {
    return skyfall_ort_ok(p->api,
        p->api->CreateTensorWithDataAsOrtValue(p->cpu, x, bytes, shape, rank, dtype, out));
}

static inline float *skyfall_logits(const OrtApi *api, OrtValue *value) {
    OrtTensorTypeAndShapeInfo *info = NULL;
    size_t size = 0;
    ONNXTensorElementDataType type = ONNX_TENSOR_ELEMENT_DATA_TYPE_UNDEFINED;
    void *data = NULL;
    bool ok = value && skyfall_ort_ok(api, api->GetTensorTypeAndShape(value, &info))
        && skyfall_ort_ok(api, api->GetTensorElementType(info, &type))
        && type == ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT
        && skyfall_ort_ok(api, api->GetTensorShapeElementCount(info, &size)) && size == 8198
        && skyfall_ort_ok(api, api->GetTensorMutableData(value, &data));
    if (info) api->ReleaseTensorTypeAndShapeInfo(info);
    return ok ? (float *)data : NULL;
}

// Greedy token and duration decoding, with all intermediate state owned
// by one invocation. A failed model run can never return a partial result.
static inline int skyfall_decode(SkyfallPrediction *p, float *audio, int frames,
    SkyfallEmission *dest, int capacity) {
    if (!p || !audio || frames < 1 || frames > 160 || !dest || capacity < 1) return -1;
    const OrtApi *api = p->api;
    const char *predict_in[] = {"targets", "target_length", "states.1", "onnx::Slice_3"};
    const char *predict_out[] = {"outputs", "states", "162"};
    const char *joint_in[] = {"encoder_outputs", "decoder_outputs"};
    const char *joint_out[] = {"outputs"};
    int64_t one[2] = {1, 1}, pair[3] = {2, 1, 640}, width[3] = {1, 1024, 1};
    int32_t token = 8192, length = 1;
    float zero[1280] = {0};
    OrtValue *label = NULL, *len = NULL, *init = NULL, *input = NULL, *out = NULL;
    OrtValue *state[3] = {NULL}, *step[3] = {NULL};
    int count = 0, n = 0;
    bool predict = true;
    bool ok = skyfall_tensor(p, &token, sizeof(token), one, 2, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32, &label)
        && skyfall_tensor(p, &length, sizeof(length), one, 1, ONNX_TENSOR_ELEMENT_DATA_TYPE_INT32, &len)
        && skyfall_tensor(p, zero, sizeof(zero), pair, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &init);
    for (int t = 0; ok && t < frames;) {
        if (predict) {
            const OrtValue *args[] = {label, len, state[1] ? state[1] : init, state[2] ? state[2] : init};
            ok = skyfall_ort_ok(api, api->Run(p->prediction, NULL, predict_in, args, 4, predict_out, 3, step));
            if (!ok || !step[0] || !step[1] || !step[2]) { ok = false; break; }
            for (int i = 0; i < 3; ++i) {
                if (state[i]) api->ReleaseValue(state[i]);
                state[i] = step[i];
                step[i] = NULL;
            }
        }
        ok = skyfall_tensor(p, audio + t * 1024, 4096, width, 3, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &input);
        if (!ok) break;
        const OrtValue *args[] = {input, state[0]};
        ok = skyfall_ort_ok(api, api->Run(p->joint, NULL, joint_in, args, 2, joint_out, 1, &out));
        if (!ok) break;
        const float *scores = skyfall_logits(api, out);
        if (!scores) { ok = false; break; }
        token = 0;
        int duration = 0;
        for (int i = 0; i < 8198; ++i) {
            if (!isfinite(scores[i])) { ok = false; break; }
            if (i < 8193) {
                if (scores[i] > scores[token]) token = i;
            } else if (scores[i] > scores[8193 + duration]) {
                duration = i - 8193;
            }
        }
        if (!ok) break;
        predict = token != 8192;
        if (predict) {
            if (count >= capacity) { ok = false; break; }
            dest[count].token = token;
            dest[count++].frame = t;
            n++;
        }
        if (duration > 0 || n >= 5 || !predict) {
            t += duration > 0 ? duration : 1;
            n = 0;
        }
        api->ReleaseValue(out); out = NULL;
        api->ReleaseValue(input); input = NULL;
    }
    if (out) api->ReleaseValue(out);
    if (input) api->ReleaseValue(input);
    if (label) api->ReleaseValue(label);
    if (len) api->ReleaseValue(len);
    if (init) api->ReleaseValue(init);
    for (int i = 0; i < 3; ++i) {
        if (state[i]) api->ReleaseValue(state[i]);
        if (step[i]) api->ReleaseValue(step[i]);
    }
    return ok ? count : -1;
}
#endif
