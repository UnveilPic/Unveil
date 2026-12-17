#include "ort_shim.h"
#include "onnxruntime_c_api.h"

#include <stdlib.h>
#include <string.h>

struct OrtSessionHandle {
    const OrtApi *api;
    OrtEnv *env;
    OrtSessionOptions *options;
    OrtSession *session;
    OrtMemoryInfo *memory_info;
    int64_t side;
};

static char *copy_error(const OrtApi *api, OrtStatus *status) {
    const char *message = api->GetErrorMessage(status);
    char *copy = strdup(message ? message : "unknown onnxruntime error");
    api->ReleaseStatus(status);
    return copy;
}

static void set_error(char **error, char *message) {
    if (error && message) {
        *error = message;
    } else {
        free(message);
    }
}

void ort_free_string(char *string) {
    free(string);
}

static char *model_error(const char *message) {
    return strdup(message);
}

void ort_session_destroy(OrtSessionHandle *handle) {
    if (!handle) return;
    const OrtApi *api = handle->api;
    if (api) {
        if (handle->memory_info) api->ReleaseMemoryInfo(handle->memory_info);
        if (handle->session) api->ReleaseSession(handle->session);
        if (handle->options) api->ReleaseSessionOptions(handle->options);
        if (handle->env) api->ReleaseEnv(handle->env);
    }
    free(handle);
}

int ort_model_side(const OrtSessionHandle *handle) {
    return handle ? (int)handle->side : 0;
}

static int find_name_index(const OrtApi *api,
                           const OrtSession *session,
                           int is_output,
                           const char *wanted,
                           size_t *out_index,
                           char **error) {
    size_t count = 0;
    OrtStatus *status = is_output ? api->SessionGetOutputCount(session, &count)
                                  : api->SessionGetInputCount(session, &count);
    if (status) {
        set_error(error, copy_error(api, status));
        return 0;
    }
    OrtAllocator *allocator = NULL;
    status = api->GetAllocatorWithDefaultOptions(&allocator);
    if (status) {
        set_error(error, copy_error(api, status));
        return 0;
    }
    for (size_t i = 0; i < count; ++i) {
        char *name = NULL;
        status = is_output ? api->SessionGetOutputName(session, i, allocator, &name)
                           : api->SessionGetInputName(session, i, allocator, &name);
        if (status) {
            set_error(error, copy_error(api, status));
            return 0;
        }
        int match = name && strcmp(name, wanted) == 0;
        if (name) allocator->Free(allocator, name);
        if (match) {
            *out_index = i;
            return 1;
        }
    }
    return 0;
}

OrtSessionHandle *ort_load_model(const char *model_path, int num_threads, char **error) {
    if (error) *error = NULL;
    if (!model_path) {
        set_error(error, model_error("model path is null"));
        return NULL;
    }

    const OrtApi *api = OrtGetApiBase()->GetApi(ORT_API_VERSION);
    if (!api) {
        set_error(error, model_error("failed to obtain onnxruntime api"));
        return NULL;
    }

    OrtSessionHandle *handle = calloc(1, sizeof(OrtSessionHandle));
    if (!handle) {
        set_error(error, model_error("out of memory"));
        return NULL;
    }
    handle->api = api;

    OrtStatus *status = NULL;

#define ORT_SHIM_CHECK(expr)                                                     \
    do {                                                                         \
        status = (expr);                                                         \
        if (status) {                                                            \
            set_error(error, copy_error(api, status));                           \
            goto fail;                                                           \
        }                                                                        \
    } while (0)

    ORT_SHIM_CHECK(api->CreateEnv(ORT_LOGGING_LEVEL_ERROR, "unveil", &handle->env));
    ORT_SHIM_CHECK(api->CreateSessionOptions(&handle->options));
    ORT_SHIM_CHECK(api->SetSessionGraphOptimizationLevel(handle->options, ORT_ENABLE_ALL));
    if (num_threads > 0) {
        ORT_SHIM_CHECK(api->SetIntraOpNumThreads(handle->options, num_threads));
        ORT_SHIM_CHECK(api->SetInterOpNumThreads(handle->options, 1));
    }
    ORT_SHIM_CHECK(api->CreateSession(handle->env, model_path, handle->options, &handle->session));
    ORT_SHIM_CHECK(api->CreateCpuMemoryInfo(OrtArenaAllocator, OrtMemTypeDefault, &handle->memory_info));

    size_t image_index = 0;
    if (!find_name_index(api, handle->session, 0, "image", &image_index, error)) {
        if (error && !*error) *error = model_error("model has no 'image' input");
        goto fail;
    }
    size_t mask_index = 0;
    if (!find_name_index(api, handle->session, 0, "mask", &mask_index, error)) {
        if (error && !*error) *error = model_error("model has no 'mask' input");
        goto fail;
    }
    size_t output_index = 0;
    if (!find_name_index(api, handle->session, 1, "output", &output_index, error)) {
        if (error && !*error) *error = model_error("model has no 'output' output");
        goto fail;
    }

    OrtTypeInfo *type_info = NULL;
    ORT_SHIM_CHECK(api->SessionGetInputTypeInfo(handle->session, image_index, &type_info));
    const OrtTensorTypeAndShapeInfo *tensor_info = NULL;
    status = api->CastTypeInfoToTensorInfo(type_info, &tensor_info);
    if (status) {
        set_error(error, copy_error(api, status));
        api->ReleaseTypeInfo(type_info);
        goto fail;
    }
    size_t dims_count = 0;
    status = api->GetDimensionsCount(tensor_info, &dims_count);
    if (status) {
        set_error(error, copy_error(api, status));
        api->ReleaseTypeInfo(type_info);
        goto fail;
    }
    if (dims_count != 4) {
        api->ReleaseTypeInfo(type_info);
        set_error(error, model_error("model input 'image' is not rank 4"));
        goto fail;
    }
    int64_t dims[4] = {0, 0, 0, 0};
    status = api->GetDimensions(tensor_info, dims, 4);
    api->ReleaseTypeInfo(type_info);
    if (status) {
        set_error(error, copy_error(api, status));
        goto fail;
    }
    if (dims[0] != 1 || dims[1] != 3 || dims[2] != dims[3] || dims[2] <= 0) {
        set_error(error, model_error("model input 'image' must be fixed [1,3,H,H]"));
        goto fail;
    }
    handle->side = dims[2];

    return handle;

fail:
    ort_session_destroy(handle);
    return NULL;
}

int ort_run_inpaint(OrtSessionHandle *handle,
                    const float *image_nchw,
                    const float *mask,
                    float *out_nchw,
                    char **error) {
    if (error) *error = NULL;
    if (!handle || !image_nchw || !mask || !out_nchw) {
        set_error(error, model_error("invalid arguments to ort_run_inpaint"));
        return 1;
    }

    const OrtApi *api = handle->api;
    const int64_t side = handle->side;
    const size_t image_elems = (size_t)(3 * side * side);
    const size_t mask_elems = (size_t)(side * side);
    int64_t image_dims[4] = {1, 3, side, side};
    int64_t mask_dims[4] = {1, 1, side, side};

    OrtValue *image_tensor = NULL;
    OrtValue *mask_tensor = NULL;
    OrtValue *output_tensor = NULL;
    OrtTensorTypeAndShapeInfo *output_info = NULL;
    OrtStatus *status = NULL;
    int result = 1;

    status = api->CreateTensorWithDataAsOrtValue(
        handle->memory_info, (void *)image_nchw, image_elems * sizeof(float),
        image_dims, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &image_tensor);
    if (status) goto done;

    status = api->CreateTensorWithDataAsOrtValue(
        handle->memory_info, (void *)mask, mask_elems * sizeof(float),
        mask_dims, 4, ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT, &mask_tensor);
    if (status) goto done;

    {
        const char *input_names[2] = {"image", "mask"};
        const OrtValue *inputs[2] = {image_tensor, mask_tensor};
        const char *output_names[1] = {"output"};
        OrtValue *outputs[1] = {NULL};

        status = api->Run(handle->session, NULL, input_names, inputs, 2, output_names, 1, outputs);
        if (status) goto done;
        output_tensor = outputs[0];
    }

    status = api->GetTensorTypeAndShape(output_tensor, &output_info);
    if (status) goto done;

    size_t dims_count = 0;
    status = api->GetDimensionsCount(output_info, &dims_count);
    if (status) goto done;
    if (dims_count != 4) {
        set_error(error, model_error("model output is not rank 4"));
        goto done;
    }
    int64_t out_dims[4] = {0, 0, 0, 0};
    status = api->GetDimensions(output_info, out_dims, 4);
    if (status) goto done;
    if (out_dims[0] != 1 || out_dims[1] != 3 || out_dims[2] != side || out_dims[3] != side) {
        set_error(error, model_error("model output shape does not match input"));
        goto done;
    }

    {
        float *data = NULL;
        status = api->GetTensorMutableData(output_tensor, (void **)&data);
        if (status) goto done;
        memcpy(out_nchw, data, image_elems * sizeof(float));
    }
    result = 0;

done:
    if (status) set_error(error, copy_error(api, status));
    if (output_info) api->ReleaseTensorTypeAndShapeInfo(output_info);
    if (image_tensor) api->ReleaseValue(image_tensor);
    if (mask_tensor) api->ReleaseValue(mask_tensor);
    if (output_tensor) api->ReleaseValue(output_tensor);
    return result;

#undef ORT_SHIM_CHECK
}
