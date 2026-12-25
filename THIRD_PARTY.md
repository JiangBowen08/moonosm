# 第三方来源、归属与分发范围

MoonOSM 自有源码适用 [Apache-2.0](LICENSE)。开发中使用了 AI 辅助；协议夹具由测试代码按字段构造，`.mbti` 是 `moon info` 从本项目接口生成的文件。未将真实 OSM 记录、外部测试库或工具链复制进源码。以下条款分别适用于对应材料，不改变其他组件的许可。

## 仓库中改编的工作流

`.github/workflows/copilot-setup-steps.yml` 改编自 GitHub 的 [Customize the agent environment](https://docs.github.com/en/copilot/how-tos/use-copilot-agents/coding-agent/customize-the-agent-environment)。原文说明采用 [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/)，示例代码采用 [MIT](https://github.com/github/docs/blob/92b5c4d58ad626ce9babb7aef4e37f687f76f1ca/LICENSE-CODE)。本项目移除了示例中的说明性段落，调整了检出步骤，增设 MoonBit 指定版本安装、校验和依赖更新。GitHub 源码中的工作流文件头直接保留以下 GitHub 版权及 MIT 全文；单独复制或分发该工作流及其实质部分时也须保留，不以本文链接代替。MoonCakes 源码包不包含 `.github/`，仍随附本说明和项目的 `LICENSE`。

```text
MIT License

Copyright 2026 GitHub

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

## 格式、外部依赖、数据与校验工具

| 来源与用途 | 许可与分发边界 |
| --- | --- |
| [OSM-binary](https://github.com/openstreetmap/OSM-binary) 的 `fileformat.proto`、`osmformat.proto` | 按 MIT 许可的格式定义实现 wire 解析，未打包 schema 或上游解析器。若复制实质内容，保留其版权与许可。 |
| 工具链提供的 [moonbitlang/core](https://github.com/moonbitlang/core)（zlib、UTF-8、BigInt、异步文件等） | Apache-2.0 及其 [NOTICE](https://github.com/moonbitlang/core/blob/main/NOTICE) 所列第三方条款。源码仅引用接口；分发包含依赖的构建产物前须按实际组件随附适用许可证、通知和修改说明。工具链本身不随包提供。 |
| [Geofabrik Andorra](https://download.geofabrik.de/europe/andorra.html) 实测数据 | © OpenStreetMap contributors，[ODbL](https://www.openstreetmap.org/copyright)。样本及其导出物均外置；使用者公开使用地图须署名并标明许可，公开使用或分发数据库及衍生库时应履行适用的共享和提供义务。 |
| [osm-pbf-parser 2.3.0](https://registry.npmjs.org/osm-pbf-parser/2.3.0)、[Shapely](https://github.com/shapely/shapely)、[GEOS](https://github.com/libgeos/geos) | 仅外部差分/几何测试；依次为 npm 声明 `MIT and LGPL`、BSD-3-Clause、LGPL-2.1。没有把这些库编入 MoonOSM。若另行捆绑，应逐文件核对，保留版权、许可与免责声明，并履行适用的 LGPL 源码提供、替换或重新链接等要求。 |
| [actions/checkout](https://github.com/actions/checkout) | MIT；仅由 GitHub Actions 调用，未在仓库或包中复制其实现。 |
