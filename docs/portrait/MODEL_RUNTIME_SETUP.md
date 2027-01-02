# HaloLab Portrait Darkroom — 模型与运行时获取说明（M1）

> 仓库**不提交**任何 `.dll` / `.onnx` / `.tflite` / `.safetensors` 权重与运行时；以下文件全部由用户本机下载到 **D/E 盘**。
> 本机实测落盘位置（2027-01-01，DirectML 最小验证）：
> - `E:\HaloLabModels\runtime\directml\1.15.4\`（DirectML.dll）
> - `E:\HaloLabModels\runtime\ort_dml\1.24.4\`（ORT DirectML 构建）
> - `E:\HaloLabModels\runtime\probe_dml\`（探针运行时目录：ORT+DML+YuNet）
> - 主仓旧 ORT：`D:\devtools\ort\onnxruntime-win-x64-1.32.0\`（CPU EP，供 `z30_onnx_eye.dll` 使用）

## 一、默认模型目录

- 默认：`E:\HaloLabModels\portrait`（引擎侧 `default_models_dir()`：先读环境变量 `HALOLAB_PORTRAIT_MODELS`，再回落该默认值）。
- 客户端常量：`kDefaultPortraitModelsDir`（`app/lib/core/portrait_engine_client.dart`）；`initialize.modelsDir` / `verifyModels.modelsDir` 均可显式覆盖。
- 目录布局：

```text
E:\HaloLabModels\portrait\
  manifest.json                   # 见下方模板
  face_detection_yunet_2023mar.onnx   # MIT，仓库内已有（models/）可直接复制，232,589 B
  ocec_s.onnx                         # MIT，仓库内已有，494,914 B
  <可选大模型，按需下载>
```

`manifest.json` 模板（`verifyModels` 实际读取的字段：`id` / `filename` / `sha256` / `sizeBytes` / `version` / `license` / `required`）：

```json
{
  "schemaVersion": 1,
  "models": [
    {
      "id": "yunet-2023mar",
      "version": "2023mar",
      "filename": "face_detection_yunet_2023mar.onnx",
      "sha256": "<实测 64 位十六进制>",
      "sizeBytes": 232589,
      "license": "MIT",
      "licenseUrl": "https://github.com/opencv/opencv_zoo/blob/main/models/face_detection_yunet/LICENSE",
      "required": true
    },
    {
      "id": "birefnet-lite-fp16",
      "version": "1.0.0",
      "filename": "birefnet_lite_fp16.onnx",
      "sha256": "<下载后实测>",
      "sizeBytes": 109200000,
      "license": "MIT",
      "licenseUrl": "https://huggingface.co/onnx-community/BiRefNet_lite-ONNX",
      "required": false
    }
  ]
}
```

校验语义（`mock_engine.rs::handle_verify_models`，M1 已实现并测试）：
- `manifest.json` 不存在 → `MODEL_MISSING`。
- 任一模型 `sha256` 或 `sizeBytes` 不符 → `MODEL_HASH_MISMATCH`（`retryable = true`），`error.detail.models[]` 列出期望/实际值。
- `required: true` 的模型文件缺失 → `MODEL_MISSING`；`required: false` 缺失只标记 `status = "missing"`。

## 二、运行时（DirectML + ORT DirectML 构建）

| 包 | 版本 | URL | 实测 SHA-256 |
| --- | --- | --- | --- |
| `Microsoft.AI.DirectML` | 1.15.4 | `https://api.nuget.org/v3-flatcontainer/microsoft.ai.directml/1.15.4/microsoft.ai.directml.1.15.4.nupkg` | nupkg `4E7CB7DDCE8CF837A7A75DC029209B520CA0101470FCDF275C1F49736A3615B9`；`bin/x64-win/DirectML.dll`（18,527,776 B）`9C9E6D822561C6C41B90E6994B3E8857CF1D66DBFB1E0C4C799C7C89B4E92DA1` |
| `Microsoft.ML.OnnxRuntime.DirectML` | 1.24.4 | `https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime.directml/1.24.4/microsoft.ml.onnxruntime.directml.1.24.4.nupkg` | nupkg `57E9F11B73437BEF7A309496135D4C1F96B1A8E9DDBA60013FA27BFC1D788681`；`runtimes/win-x64/native/onnxruntime.dll`（17,328,152 B）`E7EEDEC6A6F26DC39DC948276A75EF6D2BEE3FFF944D874CEED0BBD3B97BFF40`；`ORT_API_VERSION 24` |

许可：`Microsoft.AI.DirectML` 的 `LICENSE.txt` 允许把 DirectML.dll 随应用分发（Windows/Xbox 限定），`LICENSE-CODE.txt` 为 MIT；ORT DirectML 包随附 ORT MIT 声明与 `ThirdPartyNotices.txt`。

> 注意：本机 `D:\devtools\ort\onnxruntime-win-x64-1.32.0\lib\onnxruntime.dll`（20,602,168 B，供 `z30_onnx_eye.dll` 使用）**不含** DirectML EP 导出（无 `OrtSessionOptionsAppendExecutionProvider_DML`），纯 CPU 用途。DirectML 验证需使用上表 1.24.4 DML 构建。

PowerShell 落盘（不改主仓、不写 C 盘）：

```powershell
$dst = 'E:\HaloLabModels\runtime'
New-Item -ItemType Directory -Force -Path $dst | Out-Null
$dml = "$dst\directml"
curl.exe -s -L -o "$dml\microsoft.ai.directml.1.15.4.nupkg" 'https://api.nuget.org/v3-flatcontainer/microsoft.ai.directml/1.15.4/microsoft.ai.directml.1.15.4.nupkg'
Expand-Archive "$dml\microsoft.ai.directml.1.15.4.nupkg" "$dml\1.15.4" -Force
$ortd = "$dst\ort_dml"
curl.exe -s -L -o "$ortd\microsoft.ml.onnxruntime.directml.1.24.4.nupkg" 'https://api.nuget.org/v3-flatcontainer/microsoft.ml.onnxruntime.directml/1.24.4/microsoft.ml.onnxruntime.directml.1.24.4.nupkg'
Expand-Archive "$ortd\microsoft.ml.onnxruntime.directml.1.24.4.nupkg" "$ortd\1.24.4" -Force
Get-FileHash -Algorithm SHA256 "$dml\1.15.4\bin\x64-win\DirectML.dll", "$ortd\1.24.4\runtimes\win-x64\native\onnxruntime.dll"
```

引擎侧预载策略（M2 落地）：先按绝对路径 `LoadLibraryW` 预载 `onnxruntime.dll` 与 `DirectML.dll`（与 `app/lib/core/onnx_eye.dart` L141-145 的预载思路一致），避免命中 System32 旧版；DirectML 初始化或分配失败时回退 CPU EP 并上抛 `GPU_OOM_FALLBACK`。

## 三、白名单模型（按需下载，许可见 `THIRD_PARTY_NOTICES.md`）

| 用途 | 模型 | 大小（HF API 实测） | 许可 |
| --- | --- | --- | --- |
| 人脸检测+5 点（已有） | `opencv_zoo` `face_detection_yunet_2023mar.onnx` | 232,589 B | MIT（模型目录 LICENSE） |
| 睁闭眼（已有） | `PINTO0309/OCEC` `ocec_s.onnx` | 494,914 B | MIT |
| 478 关键点 | `litert-community/MediaPipe-FaceLandmarker`（`.task`；需自转 ONNX 或取 Apache-2.0 镜像） | 需自转 | Apache-2.0 |
| 人像部位 6 类 | `senty-au/selfie_multiclass_256x256-ONNX` `onnx/model.onnx` | 15.7 MB | Apache-2.0 |
| 主体/发丝抠图 | `onnx-community/BiRefNet_lite-ONNX` `onnx/model_fp16.onnx` | 109.2 MB（fp32 213.6 MB） | MIT |
| 污点/物体消除 | `Carve/LaMa-ONNX` `lama_fp32.onnx` | 198.4 MB | Apache-2.0（Places2 数据 CC BY 4.0 需署名） |
| 深度（替代 MoGe-2） | `depth-anything/Depth-Anything-V2-Small-hf` | 94.6 MB（safetensors） | Apache-2.0 |

禁用（禁止下载入库）：`Picsart-AI-Research/MI-GAN` 预训练权重（代码 MIT，但权重受 StyleGAN2 非商业与 Co-Mod-GAN 条款限制）、`MoGe-2`（CC BY-NC-SA 4.0 权重）、`Depth Anything V2` Base/Large/Giant、`clarity_unet_*.bin`、`CelebAMask-HQ`/`FFHQ-Retouch` 训练的 face-parsing、`RapidOne`/`RapidRetouch` 任何代码或权重（AGPL-3.0-only）。
