# BluntBodyChannel — Mesh Info

## 1. 文件与基本拓扑

| 项目 | 值 |
| :--- | :--- |
| 文件名 | `BluntBodyChannel_mesh.cgns` |
| 大小 / 格式 | 4.80 MB / CGNS **ADF**（ANSYS Meshing 导出） |
| Base / 维度 | `BASE#1`（`cell_dim = 3`, `phys_dim = 3`） |
| Zone | `BluntBodyChannel_mesh`（`Unstructured`, `Float64`） |
| 单位制 | 未显式记录 |
| 节点数 / 体单元数 | `35,098` nodes / `124,966` cells |
| 单元类型分布 | `SOLID_1_1_SOLID` (`CGNS_MIXED`, code=20): `TETRA_4` `88,646` + `PENTA_6` `36,320` |
| 包围盒 (Bounding Box) | `x ∈ [-1.5, 2.5]`, `y ∈ [-1.0, 1.0]`, `z ∈ [0.0, 2.0]` |

## 2. 边界面元 Patches (`ZoneBC`, `PointList` / `FaceCenter`)

| Patch 名 | 对应 Section | 面元类型与数量 | 节点数 | 几何特征 |
| :--- | :--- | :--- | :--- | :--- |
| `BLUNTBODY_2D` | `BLUNTBODY` | `TRI_3`: `5,262` | `2,690` | `x ∈ [-0.2, 0.2]`, `y ∈ [-0.1, 0.1]`, `z ∈ [0.0, 0.15]`（钝体物面） |
| `BOTTOM_2D` | `BOTTOM` | `TRI_3`: `1,344` | `756` | `z = 0.0` 槽道底面 |
| `INLET_2D` | `INLET` (`MIXED`) | `TRI_3`: `86` + `QUAD_4`: `180`（共 `266`） | `242` | `x = -1.5` 进口面 |
| `OUTLET_2D` | `OUTLET` (`MIXED`) | `TRI_3`: `86` + `QUAD_4`: `180`（共 `266`） | `242` | `x = 2.5` 出口面 |
| `SIDE1_2D` | `SIDE1` | `TRI_3`: `216` | `135` | `y = -1.0` 侧面 |
| `SIDE2_2D` | `SIDE2` | `TRI_3`: `218` | `136` | `y = 1.0` 侧面 |
| `TOP_2D` | `TOP` | `TRI_3`: `224` | `139` | `z = 2.0` 顶面 |

## 3. 网格质量与拓扑验证 (`compute_zone_quality` / `validate_zone_topology`)

- `min_vol = 7.36147e-9`（`n_inverted = 0` — **无负体积单元**）
- `min_sj = 0.175542`（`n_negative_jacobian = 0`）
- `min_ang = 7.9985°`，`is_valid_quality = true`
- 拓扑验证：`is_conformal = true`，`n_exterior_faces = 7,796`，`n_uncovered_exterior_faces = 0`，`n_nonconformal_faces = 0`

## 4. `MeshAmoeba.CGNSReader` / `CGNSOverwriteWriter` 兼容性与变形要点

- **读取与写回状态**：**通过**。已验证 `read_mesh(CGNSReader(), ...)` 与 `write_mesh(CGNSOverwriteWriter(), ...)` 的透明 ADF 读取和无损 ADF 坐标覆写写回（`max_diff = 0.0`）。
- **已解决的 `CGNS_MIXED` 历史异常**：该网格中 `SOLID_1_1_SOLID`、`INLET`、`OUTLET` 三个 `MIXED` (`code=20`) 节区的 `ElementStartOffset` 存在重复常量 `[10, 10, ...]` / `[5, 5, ...]`；现行读取器通过 `_is_valid_mixed_offsets` 校验后自动回退至 `ElementConnectivity` 顺序指针扫描，实现 100% 无损解码。
- **坐标系与变形建议**：
  - `x` 为流向、`y` 为展向、`z` 为法向（底面 `BOTTOM` 在 `z = 0.0`）。
  - `BLUNTBODY` 发生变形（含体积控制等几何约束测试），`BOTTOM`（`z = 0` 平面）跟随 `BLUNTBODY` 底部轮廓作**切向**面内滑动变形（保持 `z = 0` 不穿透/不离面，可用沿 `z` 向仅含 2 层控制点的 FFD 约束或平面投影），其余外边界面（`INLET`, `OUTLET`, `TOP`, `SIDE1`, `SIDE2`）固定。注：`introductions.md` 第 51 行"法向变形"应为"切向变形"笔误。
