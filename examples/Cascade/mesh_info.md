# Cascade — Mesh Info

## 1. 文件与基本拓扑

| 项目 | 值 |
| :--- | :--- |
| 文件名 | `Cascade_mesh.cgns` |
| 大小 / 格式 | 10.85 MB / CGNS **ADF**（ANSYS Meshing 导出） |
| Base / 维度 | `BASE#1`（`cell_dim = 3`, `phys_dim = 3`） |
| Zone | `Cascade_mesh`（`Unstructured`, `Float64`） |
| 单位制 | 未显式记录 |
| 节点数 / 体单元数 | `80,754` nodes / `277,719` cells |
| 单元类型分布 | `SOLID_1_1_SOLID` (`CGNS_MIXED`, code=20): `TETRA_4` `192,969` + `PENTA_6` `84,750` |
| 包围盒 (Bounding Box) | `x ∈ [-0.40605, 0.10347]`, `y ∈ [0.0, 0.35]`, `z ∈ [-0.26481, 0.41993]` |

## 2. 边界面元 Patches (`ZoneBC`, `PointList` / `FaceCenter`, 7 个)

| Patch 名 | 对应 Section | 面元类型与数量 | 节点数 | 几何特征（`z` 主流向，`y` 叶高，`x` 栅距） |
| :--- | :--- | :--- | :--- | :--- |
| `BLADE_2D` | `BLADE` | `TRI_3`: `14,642` | `7,381` | `x ∈ [-0.1520, 0.0080]`, `y ∈ [0.0, 0.35]`, `z ∈ [-0.0050, 0.1520]` |
| `HUB_2D` | `HUB` | `TRI_3`: `1,148` | `655` | `y = 0.0` 下端壁平面 |
| `SHROUD_2D` | `SHROUD` | `TRI_3`: `1,160` | `660` | `y = 0.35` 上端壁平面 |
| `INLET_2D` | `INLET` (`MIXED`) | `TRI_3`: `90` + `QUAD_4`: `50`（`140`） | `121` | `z = 0.41993` 进口面（`x ∈ [-0.40605, -0.20605]`） |
| `OUTLET_2D` | `OUTLET` (`MIXED`) | `TRI_3`: `68` + `QUAD_4`: `50`（`118`） | `109` | `z = -0.26481` 出口面（`x ∈ [-0.09653, 0.10347]`） |
| `PERIODICHIGH_2D` | `PERIODICHIGH` (`MIXED`) | `TRI_3`: `2,500` + `QUAD_4`: `455`（`2,955`） | `1,771` | 质心 `(-0.09814, 0.17304, 0.17474)` |
| `PERIODICLOW_2D` | `PERIODICLOW` (`MIXED`) | `TRI_3`: `2,500` + `QUAD_4`: `455`（`2,955`） | `1,771` | 质心 `(-0.29814, 0.17304, 0.17474)` |

- **周期性特征**：`PERIODICLOW` 到 `PERIODICHIGH` 为沿 `x` 方向的**平移周期**，节距矢量 `Δx = +0.20, Δy = 0, Δz = 0`；无 `ZoneGridConnectivity` 节点（需检查或通过空间 k-d tree 配对验证点对点共形）。

## 3. 网格质量与拓扑验证 (`compute_zone_quality` / `validate_zone_topology`)

- `min_vol = 2.31891e-11`（`n_inverted = 0` — **无负体积单元**）
- `min_sj = 0.178844`（`n_negative_jacobian = 0`）
- `min_ang = 8.2491°`，`is_valid_quality = true`
- 拓扑验证：`is_conformal = true`，`n_exterior_faces = 23,118`，`n_uncovered_exterior_faces = 0`，`n_nonconformal_faces = 0`

## 4. `MeshAmoeba.CGNSReader` 兼容性与变形要点

- **读取状态**：**通过**（已通过 `CGNSReader` 透明 ADF 转换及 `CGNS_MIXED` `ElementStartOffset` 顺序回退机制无损读取全部 277,719 个体单元与 7 个边界面组）。
- **坐标系与变形建议**：
  - 直叶栅坐标系：`y` 为展向叶高（`HUB` 在 `y=0`，`SHROUD` 在 `y=0.35`）、`z` 为来流到出口方向（注意进口 `z ≈ 0.42` > 出口 `z ≈ -0.265`，沿 `-z` 流动）、`x` 为平移栅距方向。
  - 重点验证 `BLADE` FFD 变形、平板端壁（`HUB`/`SHROUD` 平面跟随/滑动约束）以及平移周期边界配对（含高斜度扭转交界面对共形/非共形变形的影响）。
