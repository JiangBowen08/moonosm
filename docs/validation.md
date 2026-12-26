# 可复现验收

本地核验日期：2026-11-21，Windows，MoonBit `0.1.20261119`。核心库 35 项测试在 wasm、wasm-gc、js 全部通过，三个目标均完成构建；native 以公开 CI 的实际结果为准。

## 实样本与来源

输入为 [Geofabrik 的 Andorra 区域提取](https://download.geofabrik.de/europe/andorra.html)，文件 `andorra-latest.osm.pbf`，3,508,711 字节，SHA-256：

```text
3a95bb96ab66ff0859d72abb36f998c72b41e3aa13db24d3a0e0421bc61e682d
```

数据为 © OpenStreetMap contributors，适用 [ODbL](https://www.openstreetmap.org/copyright)。未将输入或导出数据提交到仓库或发布包。`latest` URL 的内容会变化，重复下载后必须检查摘要；不同快照的结果条数可能不同。

## 独立解析器差分

参考对象为 [osm-pbf-parser@2.3.0](https://github.com/substack/osm-pbf-parser)，npm 许可声明为 `MIT and LGPL`。它仅在仓库外用于测试，未复制或打包其实现。该解析器主要支持 DenseNodes，不处理普通 Node；普通 Node 的正负 ID 与坐标由本项目手工 wire 夹具单独验证。

```powershell
# REF 为仓库外的空测试目录；DATA 为包含区域快照的仓库外目录
npm install --prefix REF --no-audit --no-fund osm-pbf-parser@2.3.0
moon run --target wasm examples/decode_file -- DATA/andorra-latest.osm.pbf DATA/andorra.jsonl
node scripts/compare_reference.cjs REF DATA/andorra-latest.osm.pbf DATA/andorra.jsonl
```

已实测 529,381 条实体：501,748 个 Node、26,819 个 Way、814 个 Relation；逐条对照类型、ID、顺序、标签键值及键顺序、Way 引用、Relation 成员类型/ID/角色，节点坐标容差为 `1e-7` 度，记录差异为 0。对象元信息（版本、时间、编辑用户等）不属于本库模型，不参与对照。

## 三个完整提取流程

```powershell
moon run --target wasm examples/extract -- DATA/andorra-latest.osm.pbf DATA/cafes.geojson geojson nodes amenity cafe
moon run --target wasm examples/extract -- DATA/andorra-latest.osm.pbf DATA/residential.geojson geojson ways highway residential 42.50 1.50 42.52 1.54
moon run --target wasm examples/extract -- DATA/andorra-latest.osm.pbf DATA/routes.jsonl jsonl relations type route
python scripts/verify_extracts.py DATA
```

- 地图 POI 工作流：37 个咖啡馆 Point，ID、标签和坐标与全量差分基线一致。
- 道路 GIS 工作流：220 条命中道路，219 条非退化 GeoJSON 线；原记录不能证明未导出的 Way 在裁剪前所有坐标都重合。该快照当时使用独立浮点 Liang–Barsky 实现逐条检查预期 ID，验证所有输出坐标均在边界内（容差 `1e-7` 度）及完整标签。
- 关系数据整理工作流：81 个 `type=route` Relation，JSONL 的全部字段与基线筛选结果一致，保留成员引用和角色；不推导路线几何。

这些流程以成熟 OSM 数据转换任务和格式标准为需求依据，并有真实文件输出；没有将下游用户访谈、集成部署或性能收益作为已发生事实。

## 0.1.8 复核（不同快照）

本轮同样使用 Geofabrik Andorra 提取，SHA-256 为 `a01cddbb31c91e34a9eb60605b4c7b0e12757a0b6766d0c513e53688c0ed7a19`，数据归属和许可同上。全量 529,418 条实体，38 个咖啡馆、220 条相交住宅道路、219 条导出线、81 个路线关系。Way `399371635` 有 25 个不同位置，原线有效；与上述矩形的交集仅为 `POINT (1.54 42.5162397)`。这与原线所有坐标重合是两种情况，不能根据新版数据反推旧快照的几何。

现在 `compare_reference.cjs` 检查坐标是否为数字并将参考值还原到纳度网格对照。`verify_extracts.py` 以全量 JSONL 为基准，按源线段与四条边的有理数交点重建预期，逐点检查位置、顶点顺序、分段和方向，同时检查实体标识、标签和关系成员。两步都要运行，不能用自身导出替代独立解析器。`python scripts/test_verify_extracts.py` 不需要地图或第三方包。`verify_cli.py` 和 `verify_geojson.py` 需要启用 Python 断言，遇到优化模式会明确退出。

Node.js 差分脚本严格按 UTF-8 读取 JSONL，拒绝非法字节和文件末尾截断的字符，允许合法编码的 `�`。`tags` 必须是对象。脚本从固定版本参考解析器的 `PrimitiveBlock` 读取原始标签键顺序，与 JSONL 中的键出现顺序对照，避免 JavaScript 对象枚举把 `"2"`、`"1"` 这样的键自动排序后漏报差异。

外部对照只用于参考器能可靠解析的 zlib 文件，不代替 PBF 合法性检查。普通 Node、非 packed 实体列、重复的 StringTable 或 DenseNodes 子消息、负数 Way/Relation ID 以及参考器无法精确表示的差分编码均会令对照退出非零，不算零差异。对照脚本只在解压块的私有副本上将不参与 JSONL 对照的 Info、DenseInfo、ChangeSet、时间粒度与已单独读取的坐标偏移标为未知字段，保留线类型、长度和实体列，避免参考器误读后续标签或实体组。另从原始编码统计实体组数和实体数，若与参考器解码结果不符则拒绝给出一致结论。带坐标偏移的块用参考器读出的差分列和原始有符号偏移在整数纳度上运算，避免浮点抵消。

参考解析器以 JavaScript Number 表示 ID，遇到超出安全整数范围的实体 ID、Way 引用或成员引用时，脚本拒绝给出一致结论；这不是 MoonOSM 的 Int64 限制。用 `node scripts/test_compare_reference.cjs` 可在无地图、无 npm 包的环境中运行这些正反例。

## 生产代码与边界

只统计根目录非 `_test.mbt` / `_wbtest.mbt` 的生产 `.mbt` 物理行；排除示例、生成接口、文档和配置。0.1.8 共 2,262 行：coordinates 70、entities 631、framing 340、geometry 617、jsonl 122、moonosm 230、proto 120、query 132。2026-11-21 历史记录为 2,027 行：coordinates 55、entities 554、framing 332、geometry 485、jsonl 122、moonosm 218、proto 120、query 141。含正常空行及代码注释，无填充文件。

本次验收不证明全球所有提取工具和格式扩展兼容。当前内存模型不适合直接处理 planet 全量；不支持流式输出、编辑历史、PBF 编码、LZMA/bzip2/LZ4/Zstandard Blob、Relation 面构建、反经线裁剪和路由/瓦片生成。缺失节点不能被推测成完整 Way 几何。公开错误信息保留位置和预算上下文；资源限制与拒绝路径由测试覆盖。


## 2026-12-05 零长度道路修复回归（本地，不代表官方验收）

以上 2026-11-21 的实样本结果保持为历史记录；本次未重新取得 Andorra 文件，不能当成本轮实测。此次修复面向无范围 GeoJSON：以精确纳度坐标判断 Way 是否至少有两个不同位置，不按节点 ID、首尾是否相同或任意距离阈值过滤。闭合/折返 A-B-A、重复顶点但非零长度的线以及一纳度短线仍输出；空/单点/全重合/缺引用的 Way 不输出 LineString，源 Node 的 Point 不受影响。未改变公开接口。

邮件未附失败输入，本次是同根因复现，不声称已复测邮件原文件。隔离检出修复前提交后，真实文件入口会输出 `[[0,0],[0,0]]`，Shapely/GEOS 返回 `Too few points in geometry component`；修复后不再输出该退化线。GeoJSON 语法合法与 GIS 几何有效是分别检查的条件。

精确工具链为 `moonc v1.0.0-rc1+3c0520448`，`moon` / `moonrun 0.1.20261126`。Windows 实测 wasm、wasm-gc、js 各 38/38 测试；Linux/WSL 实测 native 38/38，检查、构建和 decode/geojson 示例通过。Windows 无 C 编译器不作为 native 通过证据。`moon check --target all --deny-warn --warn-list=-78`、格式检查、公开接口审阅及 6 项文件 CLI 回归通过；规则 78 单项豁免仅为保留公开 Result API。外部本地源码消费者在 wasm、wasm-gc、js 均完成检查及运行，不等于发布后冷安装。

`python scripts/verify_geojson.py --require-geos` 使用公开 OSM PBF wire schema 生成输入，而非调用本库序列化器。固定种子 `20261205`，共 513 个 Way、3,012 个 Node；无范围输出 382 条有效线，全实体输出 3,394 个 feature。另测矩形、点、零宽和全域范围，验证缺引用、切触、闭合线、重复顶点、64 位 ID 与标签转义。独立 Shapely `1.8.5.post1` / GEOS 对每个输出要素检查非空及有效性，对裁剪线使用独立相交和 Hausdorff 距离校验。GEOS 仅用于测试；CI 配置固定 Shapely `2.1.2`，其远端执行状态须以新提交的实际 CI 为准，不能拿本地结果替代。

复现命令（先将精确工具链加入当前子进程 PATH；独立 GIS 模式需隔离安装 Shapely）：

```powershell
moon info
moon fmt
moon fmt --check
moon check --target all --deny-warn --warn-list=-78
moon test --target wasm
moon test --target wasm-gc
moon test --target js
# Linux / WSL（实际 C 编译器）
moon test --target native
python scripts/verify_cli.py
python scripts/verify_geojson.py --require-geos
```

本节只记录本地技术回归；拟修复版本为 0.1.4，是否公开发布必须另核 GitHub 精确 SHA、实际 CI/Release 和 MoonCakes 精确版本。历史统计与原始申报不可据此改写，不承诺覆盖所有 PBF/所有 GIS 工具或零缺陷。
