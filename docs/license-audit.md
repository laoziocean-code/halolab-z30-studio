# 开源协议审计与合规红线

> **目标**：保证 `halolab-z30-studio`（MIT License）在代码层面完全清洁，可自由分发且不触发传染性协议或侵权风险。

| 参考项目 | 核查到的 License | 允许的使用方式 | 禁止行为 |
| --- | --- | --- | --- |
| `Miku-Z/z30-direct-isp-tool`（含于 `wonder-lantern-z30` `compiler.py`） | **MIT** | 可直接移植算法与实现，须在 `THIRD_PARTY_NOTICES.md` 保留版权声明 | 去除原始 Copyright 声明 |
| `WonderLantern/wonder-lantern-z30` | `LicenseRef-Wonder-Lantern-Community` + 部分 MIT 模块 | 通过公开通信协议与文件格式契约交互；MIT 模块可合规移植 | 直接整仓混入非 MIT 固件源码 |
| `crispin81/RapidCulling` | **AGPL-3.0** | 仅观察 UI 布局、快捷键与交互流程 | 复制源码、直译函数、链接其代码 |
| `YCX81/lut-to-np3` | **AGPL-3.0-only** | 仅参考 `.cube → .NP3` 功能思路（如避免双叠色调曲线） | 复制 HTML/JS 源码或将其嵌入 WebView 分发 |
| `RealCaCl2/ZTransfer` | 未检出明确 LICENSE 文件（默认保留著作权） | 仅参考项目分组、暗色 UI 与传图工作流 | 复制 Dart/Kotlin 源码 |
| `AchooLuv/NikonLink` | 未检出明确 LICENSE 文件（默认保留著作权） | 仅参考功能清单与 PTP/IP 交互体验 | 复制 Kotlin 源码 |
| `erdemkosk/apertin` | 未检出明确 LICENSE 文件（默认保留著作权） | 仅参考 mmap 读内嵌预览 + 四图对比思路 | 复制 Rust 源码 |
| `shouryan01/Nikon-Recipes` / `Cicakb1661/Nikon-Recipes` / `Timor88/NikonNP3` / `yunmin311/nikon-np3-recipes` | 仓库未附统一 MIT/CC0 LICENSE（逐仓以最新声明为准） | 仅在 UI 中列出源地址指引用户自取导入 | 未获明确授权前打包再分发源 `.NP3` 二进制 |
| `whitebox_compiler.py` (`wonder-lantern-z30`) | `LicenseRef-MIT-NC` | 仅作本机参考，不迁入 MIT 仓 | 直接复制进 MIT 仓发布 |
| `YahiaAngelo/Film-Luts` | **MIT** | 全量降采样至 `17³ .cube` 随 `presets_library/film/` 分发，保留署名 | 去除原始 Copyright 声明 |
| `slaycamera/luts` | **CC-BY-4.0** | 降采样至 `17³ .cube` 并署名 `slay — slaycamera.com` | 去除署名 |
| `darkyboys/gtg-color-grading` | **CC0-1.0** | 自由使用与随库分发 | 无 |
| `andreavolpato/spektrafilm` LUT 集合 | **CC-BY-SA-4.0** | 保留 `SPEKTRAFILM_LICENSE.txt` 与 `CHANGELOG.txt` 随 `presets_library/` 分发 | 删除许可证或变更说明 |
| `Hoggormino/free-lut-mega-vault` | 未检出 LICENSE 文件 | 禁止内置打包 | 随安装包分发 |

## 引入新依赖检查清单
1. 新 Rust crate / Dart package 优先选择 `MIT`、`Apache-2.0`、`BSD-2/3-Clause`、`ISC`、`Zlib`。
2. 禁止在未获书面授权前引入 `GPL-*` / `AGPL-*` / `SSPL` 或无 `LICENSE` 文件的代码。
3. 严禁将原厂固件 `Z_30_0120.bin` 或修改后的 `EG209020.BIN` 提交进本仓库。
