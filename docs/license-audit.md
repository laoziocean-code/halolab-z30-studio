# 开源协议审计与合规红线

> **目标**：保证 `halolab-z30-studio`（MIT License）在代码层面完全清洁，与遵循 **WLCL 2.0** 的固件仓库通过公开协议与文件格式彻底解耦，可自由分发且不触发传染性协议或侵权风险。

| 参考项目 | 核查到的 License | 允许的使用方式 | 禁止行为 |
| --- | --- | --- | --- |
| `WonderLantern/wonder-lantern-z30` | **WLCL 2.0**（`LicenseRef-Wonder-Lantern-Community-2.0`）+ 历史 MIT/WLCL 1.0 | 仅通过公开通信协议与文件格式契约交互（WLCL 2.0 第 1.1 条明确接口调用与独立实现不触发传染） | 直接将 WLCL 2.0 固件源码混入本 MIT 仓库 |
| `laoziocean-code/HaloLab-Z30` | **WLCL 2.0** | 通过 `0x9F80..0x9F87` PTP/IP 协议与 SD 卡契约交互 | 将固件侧 C/Python 源码并入本 MIT 仓库 |
| `Miku-Z/z30-direct-isp-tool`（`3643d75` 前历史快照） | **MIT**（注：`3643d75` 起上游已切为 Z30 Direct-ISP Community License 2.0） | 仅基于原 MIT 历史版本规范独立实现，保留版权声明 | 从 `3643d75` 之后复制非 MIT 代码或移除原始声明 |
| `Miku-Z/z30-flexible-color-whitebox` / `whitebox_compiler.py` | **GPL-3.0** / `LicenseRef-MIT-NC` | 不引入本仓库 | 复制进本 MIT 仓发布 |
| `crispin81/RapidCulling` | **AGPL-3.0** | 仅观察 UI 布局、快捷键与交互流程 | 复制源码、直译函数、链接其代码 |
| `YCX81/lut-to-np3` | **AGPL-3.0-only** | 仅参考 `.cube → .NP3` 功能思路（如避免双叠色调曲线） | 复制 HTML/JS 源码或将其嵌入 WebView 分发 |
| `RealCaCl2/ZTransfer` | 未检出明确 LICENSE 文件（默认保留著作权） | 仅参考项目分组、暗色 UI 与传图工作流 | 复制 Dart/Kotlin 源码 |
| `AchooLuv/NikonLink` | 未检出明确 LICENSE 文件（默认保留著作权） | 仅参考功能清单与 PTP/IP 交互体验 | 复制 Kotlin 源码 |
| `erdemkosk/apertin` | 未检出明确 LICENSE 文件（默认保留著作权） | 仅参考 mmap 读内嵌预览 + 四图对比思路 | 复制 Rust 源码 |
| `shouryan01/Nikon-Recipes` / `Cicakb1661/Nikon-Recipes` / `Timor88/NikonNP3` / `yunmin311/nikon-np3-recipes` | 仓库未附统一 MIT/CC0 LICENSE（逐仓以最新声明为准） | 仅在 UI 中列出源地址指引用户自取导入 | 未获明确授权前打包再分发源 `.NP3` 二进制 |
| `YahiaAngelo/Film-Luts` | **MIT** | 精选胶片降采样至 `17³ .cube` 随 `presets_library/film/` 分发，保留署名 | 去除原始 Copyright 声明 |
| `slaycamera/luts` | **CC-BY-4.0** | 降采样至 `17³ .cube` 并署名 `slay — slaycamera.com` | 去除署名 |
| `darkyboys/gtg-color-grading` | **CC0-1.0** | 自由使用与随库分发 | 无 |
| `Hoggormino/free-lut-mega-vault` | 未检出 LICENSE 文件 | 禁止内置打包 | 随安装包分发 |

## 引入新依赖检查清单
1. 新 Rust crate / Dart package 优先选择 `MIT`、`Apache-2.0`、`BSD-2/3-Clause`、`ISC`、`Zlib`。
2. 禁止在未获书面授权前引入 `GPL-*` / `AGPL-*` / `SSPL` / `WLCL` 或无 `LICENSE` 文件的代码。
3. 严禁将尼康原厂固件 `Z_30_0120.bin` 或修改后的加载器镜像 `EG209020.BIN` 提交进本仓库或附带于任何公开 Release。
