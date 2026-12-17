#ifndef UNVEIL_ORT_SHIM_H
#define UNVEIL_ORT_SHIM_H

#ifdef __cplusplus
extern "C" {
#endif

typedef struct OrtSessionHandle OrtSessionHandle;

/// Loads an ONNX session for a fixed-shape LaMa model with inputs "image", "mask" and output "output".
/// Returns NULL on failure; if error is non-NULL it receives a malloc'ed message (free with ort_free_string).
OrtSessionHandle *ort_load_model(const char *model_path, int num_threads, char **error);

void ort_session_destroy(OrtSessionHandle *handle);

/// Square input side expected by the model (512 for Big-LaMa), or 0 if unavailable.
int ort_model_side(const OrtSessionHandle *handle);

/// image_nchw: [3, side, side] RGB 0..1 (masked pixels should be zero), mask: [side, side] 0/1,
/// out_nchw: [3, side, side] RGB 0..255. Returns 0 on success.
int ort_run_inpaint(OrtSessionHandle *handle,
                    const float *image_nchw,
                    const float *mask,
                    float *out_nchw,
                    char **error);

void ort_free_string(char *string);

#ifdef __cplusplus
}
#endif

#endif
