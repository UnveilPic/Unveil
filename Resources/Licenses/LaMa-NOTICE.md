# LaMa model notice

The bundled local inpainting model (`LaMa.onnx`) is derived from:

- **LaMa** — "Resolution-robust Large Mask Inpainting with Fourier Convolutions", Roman Suvorov et al., WACV 2022.
  Source: https://github.com/advimman/lama — licensed under the Apache License, Version 2.0.
- **Carve/LaMa-ONNX** — ONNX export of big-lama (commit c3c0c9e468934d62e79c329e35d82dd09ff8c444).
  Source: https://huggingface.co/Carve/LaMa-ONNX — licensed under the Apache License, Version 2.0.
- **rahmanazhar/lama-onnx-int8** (release v1) — batch-fixed and dynamically quantized variant of the ONNX export.
  Source: https://github.com/rahmanazhar/lama-onnx-int8 — Apache License, Version 2.0.
  Model SHA-256: 9946360396cf828fbcaa3455a9dffe43fb9524254ed88852283cddb1432929c7

The model is used for local image inpainting only; the application is independent of the model authors.
