# StrangeInlet — Mesh Info

## 1. 文件与基本拓扑

| 项目 | 值 |
| :--- | :--- |
| 文件名 | `StrangeInlet_mesh.cgns` |
| 大小 / 格式 | 5.26 MB / CGNS **ADF**（ANSYS Meshing 导出） |
| Base / 维度 | `BASE#1`（`cell_dim = 3`, `phys_dim = 3`） |
| Zone | `StrangeInlet_mesh`（`Unstructured`, `Float64`） |
| 单位制 | 未显式记录 |
| 节点数 / 体单元数 | `36,931` nodes / `136,205` cells |
| 单元类型分布 | `SOLID_1_1_SOLID` (`CGNS_MIXED`, code=20): `TETRA_4` `105,092` + `PENTA_6` `30,384` + `PYRA_5` `729` |
| 包围盒 (Bounding Box) | `x ∈ [-14.9853, 14.9808]`, `y ∈ [-1.83e-15, 14.9564]`, `z ∈ [-15.0, 14.9822]`（`y ≥ 0` 半模） |

## 2. 边界面元 Patches (`ZoneBC`, `PointList` / `FaceCenter`, 11 个)

| Patch 名 | 对应 Section | 面元类型与数量 | 节点数 | 几何特征（`x` 为轴向，`r_yz = hypot(y, z)`） |
| :--- | :--- | :--- | :--- | :--- |
| `CENTERBODY_2D` | `CENTERBODY` | `TRI_3`: `534` | `299` | `x ∈ [1.35, 1.90]`, `r_yz ∈ [6.52e-4, 0.20]` |
| `CORECOWL_2D` | `CORECOWL` | `TRI_3`: `462` | `266` | `x ∈ [1.35, 1.60]`, `r_yz ∈ [0.22, 0.28]` |
| `ENGINEINLET_2D` | `ENGINEINLET` (`MIXED`) | `TRI_3`: `71` + `QUAD_4`: `120`（`191`） | `182` | `x = 0.5`, `r_yz ∈ [0.15, 0.40]` |
| `ENGINEOUTLETCORE_2D` | `ENGINEOUTLETCORE` (`MIXED`) | `TRI_3`: `118` + `QUAD_4`: `224`（`342`） | `322` | `x = 1.35`, `r_yz ∈ [0.20, 0.28]` |
| `ENGINEOUTLETFAN_2D` | `ENGINEOUTLETFAN` (`MIXED`) | `TRI_3`: `118` + `QUAD_4`: `233`（`351`） | `334` | `x = 1.20`, `r_yz ∈ [0.38, 0.50]` |
| `FANCOWL_2D` | `FANCOWL` | `TRI_3`: `379` | `226` | `x ∈ [1.20, 1.4711]`, `r_yz ∈ [0.4865, 0.5015]` |
| `FANNOZZLE_2D` | `FANNOZZLE` | `TRI_3`: `687` | `380` | `x ∈ [1.20, 1.60]`, `r_yz ∈ [0.22, 0.38]` |
| `FARFIELD_2D` | `FARFIELD` | `TRI_3`: `682` | `363` | 外远场球/半球面（约 `R = 15`） |
| `FUSELAGE_2D` | `FUSELAGE` | `TRI_3`: `2,766` | `1,457` | `x ∈ [-5.3927, 0.5]`, `r_yz ∈ [0.0, 0.7441]` |
| `NACELLE_2D` | `NACELLE` | `TRI_3`: `1,982` | `1,052` | `x ∈ [-0.1136, 1.4711]`, `r_yz ∈ [0.40, 0.6948]` |
| `SYMMETRY_2D` | `SYMMETRY` (`MIXED`) | `TRI_3`: `3,553` + `QUAD_4`: `1,370`（`4,923`） | `3,354` | `y ≈ 0`（`[-1.83e-15, 3.10e-13]`）半模对称面 |

## 3. 网格质量与拓扑验证 (`compute_zone_quality` / `validate_zone_topology`)

- `min_vol = 1.05969e-7`（`n_inverted = 0` — **无负体积单元**）
- `min_sj = 0.026460`（`n_negative_jacobian = 0`）
- `min_ang = 1.7171°`，`is_valid_quality = true`
- 拓扑验证：`is_conformal = true`，`n_exterior_faces = 13,299`，`n_uncovered_exterior_faces = 0`，`n_nonconformal_faces = 0`

## 4. `MeshAmoeba.CGNSReader` 兼容性与变形要点

- **读取状态**：**通过**（已通过 `CGNSReader` 透明 ADF 转换及 `CGNS_MIXED` `ElementStartOffset` 顺序回退机制无损读取全部 136,205 个体单元与 11 个边界面组）。
- **坐标系与变形建议**：
  - `x` 为轴向、`y = 0` 为半模对称面（对称约束时需固定 `y` 分量，允许面内 `x, z` 滑动）；径向坐标位于 `y-z` 平面（`r_yz`），需要注意对称轴/坐标变换插件对该半模方向的支持。
  - 短舱/机体多部件邻接，需注意对称面上的 FFD 约束对称性与进/排气面（`ENGINEINLET`, `ENGINEOUTLETCORE`, `ENGINEOUTLETFAN`）的面内跟随或固定策略。
