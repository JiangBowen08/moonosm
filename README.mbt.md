# MoonOSM

MoonOSM 是 MoonBit 编写的 OpenStreetMap Protocolbuffer Binary Format（OSM PBF）读取库。它将带边界检查的 PBF 文件帧和 Blob 解码为节点、Way、Relation 与标签，提供类型/标签/范围筛选，并可将节点和 Way 导出为 JSONL 或 GeoJSON。

## 环境与安装

`0.1.10` 的 CI 固定并校验 `moonc v1.0.0-rc3+59b6157b9`、`moon` / `moonrun 0.1.20261218`。zlib 解码依赖工具链中的实验性 `moonbitlang/core/compress/zlib` API。在新的 MoonBit 模块中安装精确版本：

```powershell
moon add JiangBowen08/moonosm@0.1.10
```

在消费包的 `moon.pkg` 中加入 `import { "JiangBowen08/moonosm" }`，以 `@moonosm` 调用公开 API。核心库支持 wasm、wasm-gc、js、native；依赖异步文件系统的两个文件示例只支持 wasm。

## 0.1.10 修复说明

- 修正非整纳度矩形边界上的相交判断和裁剪结果，避免把角点接触误判为线段或漏掉交点。
- 解码时先检查字符串字节预算，再解码文本；文件错误定位到出错帧。重复的 `raw_size` 逐个校验，以最后一个有效值为准。
- 加强 PBF 参考比对和提取校验，覆盖标签顺序、大整数、元数据和异常输入。公开 API 签名不变。

## 0.1.9 修复说明

- 内存解码示例去除标准输出末尾多余的空记录，避免逐行读取 JSONL 时解析失败。
- 提取校验按首次出现的节点坐标解析道路，仍逐条校验同 ID 的咖啡馆。CLI、GIS 与外部对照脚本加强了重复 JSON 键、数值类型和坐标精度检查。公开库接口和输出格式不变。

## 0.1.8 修复说明

- 实样本验收按源 Way 逐段计算矩形交集，核对纳度坐标、分段与方向，拒绝空点、零长度线及框内错线。外部解析器对照拒绝非数字坐标。
- 补全 `extract` 对混合实体的说明和回归测试。公开库接口、正常输出和退出码不变。

## 0.1.7 修复说明

- 普通节点和 DenseNodes 解码时，如果坐标与粒度的乘积超出 Int64，会先用精确整数加上偏移量，再判断最终坐标是否在地理范围内。
- 同一 PrimitiveGroup 中重复出现的 `dense` 子消息按列合并，换组后重置差分。一个组只接受一种已知实体类型。字符串表索引 0 保留作分隔符；空标签值或空角色须使用另一个空字符串条目。
- PBF 解码按实体检查标签键，拒绝重复键（包括不同字符串表索引指向相同键名），避免筛选命中值与 JSON 读回值不同。手工构造 `Entity` 时也应保证每个实体内的键名唯一。
- 文件内实体上限错误报告第一个超限实体的累计序号（超出 Int32 表示范围时饱和）。`raw_size` 必须是非负 Int32。用户配置的上限包含等号，但不得放宽 PBF 格式边界：BlobHeader 必须小于 64 KiB，未压缩块必须小于 32 MiB。
- 矩形相交包含单点切触；仅点切触不导出线。进出框的交点在最后一步才量化，离框再进入的两段即使舍入到相同位置也保持分离。
- `extract` 仅将 `- -` 视作不筛标签；单个短横线可按字面匹配。以上修复不改变公开 API 签名。

## 0.1.6 修复说明

- 直接调用 `decode_raw_blob` 时，`max_blob_bytes` 限制整个编码后的 Blob（包括字段头）；`decode_primitive_block` 的 `max_raw_bytes` 限制整个未压缩块。两者均允许恰好等于上限的输入，超限在读取字段前返回错误。公开 API 签名不变。
- GitHub Docs 示例的版权和完整 MIT 许可已随 Copilot 工作流保留，CI 自动核对文件头与[第三方说明](THIRD_PARTY.md)。项目自有源码仍使用 Apache-2.0。

## 0.1.5 修复说明

- 文件命令拒绝将输入路径用作输出；`extract` 对非数字边界返回用法错误。
- 修正几何筛选漏计的 Way 排除数，并确保量化后的线坐标仍在裁剪矩形内。
- 公开 API 签名不变。使用文件命令的 `0.1.4` 用户请先升级，避免覆盖源数据。

## 能力与边界

- 解码 PBF 文件帧、BlobHeader、OSMHeader 和 PrimitiveBlock；接受 raw 与 zlib Blob。
- 解码普通节点、DenseNodes、Way、Relation、坐标、标签、Way 引用与 Relation 成员。
- 对 header、Blob、解压后字节、字符串及实体数量设置可配置上限；检查截断、非法 varint、无效 UTF-8、互斥 Blob 字段冲突、zlib 校验和及声明长度。
- `max_string_bytes` 分块累计 UTF-8 字节：HeaderBlock 的特性名、程序名和来源共用一份预算，每个 PrimitiveBlock 的字符串表分别计数。重复字段也计入。`decode_header` 单独调用时使用默认 1 MiB；帧类型所在的 BlobHeader 受 `max_header_bytes` 限制。
- 拒绝不支持的 required feature；对 LZMA、bzip2、LZ4、Zstandard 压缩返回明确错误。
- `decode_file` 的 `InvalidPayload.offset` 指向出错帧在文件中的起点，不代表 zlib 流中损坏字节的确切位置。单独调用 `decode_raw_blob` 或 `decode_header` 时，偏移仍相对于传入的字节序列。
- 依据实体类型、精确标签、节点范围或 Way 线段与范围的相交关系筛选；提供筛选统计与节点 ID 索引。
- 通过 `bounds_of_entities` 汇总节点与完整 Way 的数据集范围；遇到缺失节点引用时报错，不推测关系几何。
- 通过 `clip_way_geometry` 将完整 Way 裁剪为矩形范围内的连续线段；相离的片段分别返回，不把范围外坐标留在裁剪结果中。
- 输出节点 Point 与 Way LineString GeoJSON，或以 JSONL 输出实体；`encode_geojson_in_bounds` 可直接裁剪边界内节点与相交 Way，并为不连续片段输出 MultiLineString。

完整文件入口接收内存中的 `Bytes`，当前会将解码实体保存在内存中，不提供增量流式 API。仓库的 `examples/decode_file` 和 `examples/extract` 提供文件读取及命令行工作流。Way 引用缺失时保留缺失 ID，不推测坐标；含缺失节点的 Way 不通过几何范围筛选，也不会输出 GeoJSON。跨越反经线的范围不受支持。闭合 Way 不会自动解释为面，Relation 不推导多边形几何；GeoJSON 输出 Point、LineString 和裁剪分段产生的 MultiLineString。

## 示例

仓库提供内存夹具和实际文件两种示例。内存示例通过公开解码和 JSONL API 输出一个节点：

```powershell
moon run examples/decode
```

预期输出：

```json
{"type":"node","id":1,"lat":0,"lon":0,"tags":{}}
```

文件示例将完整 `.osm.pbf` 解码后导出为 UTF-8 JSONL，并在标准输出报告各类实体数量：

```powershell
moon run --target wasm examples/decode_file -- path/to/region.osm.pbf region.jsonl
```

MoonBit 宿主程序也可以先将文件内容读入 `Bytes`，然后调用完整文件解码器：

```moonbit nocheck
let limits = @moonosm.Limits::default()
match @moonosm.decode_file(pbf_bytes, limits) {
  Ok(document) => {
    let rows = @moonosm.encode_jsonl(document.entities)
    if !rows.is_empty() {
      println(rows.trim_end(chars="\n"))
    }
  }
  Err(problem) => println(problem.message())
}
```

调用者可用 `NodeIndex::from_entities` 和 `select_entities_with_geometry` 执行含 Way 线段的范围筛选；对选中的完整 Way 调用 `resolve_way_geometry`、`clip_way_geometry` 获得边界内的连续线段，再将其交给目标格式序列化。`bounds_of_entities` 汇总输入节点和 Way 的经纬度范围；关系成员不会被当作已解析几何，Way 引用缺失节点时返回错误。范围无效或 Way 引用节点缺失时，裁剪 API 返回错误；无效范围也会使筛选返回空结果。完整文件解码库支持 wasm、wasm-gc、js、native；文件 I/O 示例限定 wasm。端到端测试构造 OSMHeader 与 zlib OSMData 帧，验证文件解码、实体输出及损坏压缩流拒绝路径，并测试线段裁剪的边界结果。

`summarize_selection` 的 `output` 须传同一输入和查询的完整筛选结果，不能传已分页或导出后剩余的要素。普通筛选只检查节点位置；几何筛选还会将不相交和缺少引用的 Way 计入范围排除数。范围按 `Double` 读入，非整纳度边界用能还原该值的最短十进制表示计算；超出 `Double` 可区分精度的输入不保证保留差别。裁剪先按原矩形计算交点，再将坐标量化到框内最近的整数纳度。若某轴无可表示位置或结果退化成点，则不输出线，真实相交仍可命中筛选。

要直接生成限定范围的 GeoJSON，可传入原实体、同一实体集构建的节点索引和经纬度边界：

```moonbit nocheck
let entities : Array[@moonosm.Entity] = [
  @moonosm.Entity::Node(
    id=1L,
    coordinate=@moonosm.Coordinate::{ lat_nanodegrees: 41500000000L, lon_nanodegrees: 1500000000L },
    tags=[],
  ),
]
let node_index = @moonosm.NodeIndex::from_entities(entities)
let bounds = @moonosm.Bounds::{
  south: 41.3,
  west: 1.4,
  north: 42.0,
  east: 1.8,
}
match @moonosm.encode_geojson_in_bounds(entities, node_index, bounds) {
  Ok(feature_collection) => println(feature_collection)
  Err(problem) => println(problem.message())
}
```

输出只包含范围内的 Node，以及与矩形相交并被裁剪到边界上的 Way；若一条 Way 被裁成互不相连的片段，几何类型为 `MultiLineString`。任何输入 Way 缺少节点引用都会返回错误，避免输出看似完整但实际被截断的线。Relation 几何不推导。GeoJSON 采用 WGS84 经度、纬度坐标顺序。

## 三个文件提取工作流

以下输入来自 [Geofabrik Andorra](https://download.geofabrik.de/europe/andorra.html) 的区域快照，数据归属 OpenStreetMap contributors，适用 ODbL；输入数据和导出结果不随包分发。运行前下载 `.osm.pbf` 到本地，以实际路径替换 `andorra.osm.pbf`。快照会更新，条数仅适用于验收记录中的 SHA-256。

```powershell
# 地图应用：筛选咖啡馆，得到可加载到 GIS 的 Point GeoJSON
moon run --target wasm examples/extract -- andorra.osm.pbf cafes.geojson geojson nodes amenity cafe
# 道路分析：保留住宅道路，将线段裁到指定矩形内
moon run --target wasm examples/extract -- andorra.osm.pbf residential.geojson geojson ways highway residential 42.50 1.50 42.52 1.54
# 数据整理：保留 route 关系的成员类型、引用、角色和标签
moon run --target wasm examples/extract -- andorra.osm.pbf routes.jsonl jsonl relations type route
```

入口参数为 `INPUT OUTPUT jsonl|geojson all|nodes|ways|relations KEY VALUE [SOUTH WEST NORTH EAST]`；仅 `- -` 组合表示不筛标签，单独一个 `-` 按字面匹配（如 `name -`）。先从完整实体集建立节点索引，再独立筛 Way 标签，未带标签的支撑节点不会丢失。带范围的 JSONL 只筛相交实体并保留原引用，不生成自包含子 PBF；GeoJSON 则裁剪坐标。非法格式、类型和范围返回非零状态。

| 类型参数 | 无范围 JSONL | 带范围 JSONL | GeoJSON（有无范围均相同） |
| --- | --- | --- | --- |
| `all` | Node、Way、Relation | 仅 Node、Way | 仅 Node、Way |
| `relations` | Relation | 用法错误，退出码 2 | 用法错误，退出码 2 |

`all` 自动跳过不支持的 Relation。如果标签仅匹配 Relation，带范围 JSONL 会生成空文件，GeoJSON 会生成空的 FeatureCollection，均正常退出。

示例报告 `decoded` 和 `selected`，后者是选中的实体数；无范围及有范围导出都不会将仅有一个不同坐标的 Way 生成为 GeoJSON feature（包括不同节点 ID 对应同一坐标的情况）。有效闭合线、含重复顶点但长度非零的线和纳度级短线仍保留；不会按节点 ID、首尾坐标或任意距离阈值删除有效道路。另一个独立情况是原线有效、裁剪后仅与边界交于一点：相交筛选仍命中，但不生成线。复核样本命中 220 条道路、输出 219 条线，差异正是这种点接触。三场景及独立解析器全字段对照的复现方法见 [验收说明](docs/validation.md)。

## 检查与构建

```powershell
moon info
moon fmt --check
moon check --target all --deny-warn --warn-list=-78
moon test --target wasm
moon test --target wasm-gc
moon test --target js
moon build --target wasm
moon build --target wasm-gc
moon build --target js
moon run examples/decode
```

检查命令仅豁免 MoonBit 规则 78（建议将 `Result[T, E]` 改为异常风格返回）；解析 API 保持显式 `Result` 错误值，其他警告仍拒绝。CI 还覆盖 native；Windows 上执行 native 构建需要额外的 C 编译器，或使用有 C 编译器的 WSL/Linux 环境。完整 PBF 文件读取和解压需要宿主可用内存；默认 `Limits` 及更严格的自定义上限用于限制输入消耗，不替代部署侧内存隔离。

## 参考与许可

工作流改编署名、MIT 原文、外部组件及数据的分发边界见 [第三方说明](THIRD_PARTY.md)。

字段映射依据 [OpenStreetMap PBF 格式说明](https://wiki.openstreetmap.org/wiki/PBF_Format) 及其 `fileformat.proto`、`osmformat.proto` schema。仓库实现自有的受限 protobuf wire reader、OSM 实体映射、查询和几何处理；未复制上游实现代码，也未捆绑 OSM 数据集夹具。项目使用 Apache-2.0 许可证，开发中使用了 AI 辅助；维护者负责最终代码审查、测试和来源合规。

## 命令行错误回归

文件解码示例仅接受输入和输出两个路径；参数错误退出 `2`，解码错误退出 `1`，成功退出 `0`。解码失败不会创建或覆盖输出文件。两个文件示例均需使用不同的输入、输出路径（`0.1.4` 使用相同路径会覆盖输入）。`0.1.5` 拒绝指向同一规范路径的参数；`extract` 的非数值边界同样退出 `2`。成功时通过独占创建同目录的 `OUTPUT.moonosm.tmp`、关闭后重命名来替换目标目录项，不原地截断硬链接。需要目录写权限；暂存名已存在时停止，不覆盖该文件。使用 Python 3 运行独立 CLI 回归：

```powershell
python scripts/verify_cli.py
python scripts/test_verify_extracts.py
```

CLI 回归使用合成 raw PBF，检查缺参、多参、损坏输入、输出保护、合法节点导出和混合实体选择。验收脚本回归使用合成 JSONL 与 GeoJSON 的正确样本和单处变异样本。运行 CLI 和 GIS 回归时请勿启用 Python 优化模式。


## GeoJSON 几何有效性回归

```powershell
python scripts/verify_geojson.py
# 若需 GEOS 独立校验，先在隔离测试环境安装 Shapely，再强制使用：
python scripts/verify_geojson.py --require-geos
```

该回归从公开文件入口读取合成 PBF，覆盖 513 条 Way 与 3,012 个节点，以及无范围导出、全实体导出、矩形裁剪、点/零宽范围、重复坐标、闭合线、缺失引用、64 位 ID、标签转义与纳度精度。固定随机种子为 `20261205`；GEOS 模式逐要素检查几何有效性，并对线性裁剪结果使用独立相交计算。点切触不冒充线；源节点仍可作为 Point 导出。回归不依赖特定国家或某条道路 ID，不把 GeoJSON JSON 语法通过等同于 GIS 几何有效。
