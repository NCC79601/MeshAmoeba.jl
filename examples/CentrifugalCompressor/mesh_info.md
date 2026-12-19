# CentrifugalCompressor — Mesh Info

本算例包含 ANSYS TurboGrid 导出的 3 套离心压气机级间组件 CGNS **ADF** 单通道网格（Base 均为 `Base`，Zone 均为非结构单区 `Passage`, `Float64`，单位制未显式记录，`z` 为旋转轴、`r_xy = hypot(x, y)` 为径向）。

## 1. 三套网格概览与质量指标 (`compute_mesh_quality`)

| 文件名（部件） | 大小 | 节点数 | 体单元数与类型 | 包围盒 & 径向范围 (`m`量级) | 质量 (`min_vol` / `min_sj` / `min_ang` / 负单元) | `CGNSReader` |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `IMP_mesh.cgns`（离心叶轮） | 18.34 MB | `284,007` | `265,664` (`HEXA_8` `261,940` + `PENTA_6` `3,724`) | `x ∈ [-0.05772, 0.06011]`, `y ∈ [-0.00674, 0.095]`, `z ∈ [-0.1, 6.251e-6]`, `r_xy ∈ [0.01999, 0.095]` | `1.0043e-14` / `0.14867` / `7.3979°` / `n_inv=0` | **通过** |
| `RD_mesh.cgns`（径向扩压器） | 3.06 MB | `48,515` | `44,070` (`HEXA_8` `44,070`) | `x ∈ [-0.06874, 0.00465]`, `y ∈ [0.09014, 0.12218]`, `z ∈ [-0.02, 4.81e-21]`, `r_xy ∈ [0.095, 0.125]` | `1.80127e-14` / `0.80527` / `53.6364°` / `n_inv=0` | **通过** |
| `AD_mesh.cgns`（轴向扩压/回流器） | 2.30 MB | `36,050` | `32,616` (`HEXA_8` `32,616`) | `x ∈ [-0.05163, 0.01022]`, `y ∈ [0.12235, 0.16]`, `z ∈ [-0.02, 0.12]`, `r_xy ∈ [0.125, 0.16]` | `3.72365e-14` / `0.84279` / `57.4358°` / `n_inv=0` | **通过** |

## 2. 边界 Patches 与周期参数

- **`IMP_mesh.cgns`**：`22` 个 `ZoneBC` patches（`PointRange` / `FaceCenter`），包含主叶片 `Main Blade`（`7,392` 面）与分流叶片 `Splitter Blade 1`（`5,056` 面）；绕 `z` 轴旋转周期 `Δθ = 51.4286°`（`7` 组主+分流叶片）。
- **`RD_mesh.cgns`**：`11` 个 `ZoneBC` patches；绕 `z` 轴旋转周期 `Δθ = 21.1765°`（`17` 叶片）。
- **`AD_mesh.cgns`**：`17` 个 `ZoneBC` patches；绕 `z` 轴旋转周期 `Δθ = 15.6522°`（`23` 叶片）。
- **TurboGrid 导出注意**：与 `AxialCompressor` 类似，TurboGrid 的 `Combine` 导出仍会在 `ZoneBC` 中保留块间共形内部界面 patch（如 `INFLOW Passage` / `OUTFLOW INBlock`、`HIGH` / `GEO HIGH` 等），需在边界识别与变形分组中过滤或忽略。

## 3. `MeshAmoeba.CGNSReader` 兼容性与拓扑验证

- **读取与验证状态**：三套网格（ADF）均**通过**当前 `CGNSReader`（`check_conformal = true`）与 `validate_zone_topology`，`n_uncovered_exterior_faces = 0`、`n_nonconformal_faces = 0`，且 `n_inverted = 0`、`n_negative_jacobian = 0` (`is_valid_quality = true`)。
  - `internal_interface_patches` 自动识别结果：`IMP` 为 `["INFLOW Passage", "OUTFLOW INBlock"]`，`AD` 为 `["INFLOW OUTBlock", "OUTFLOW Passage"]`，`RD` 为 `[]`；可通过 `strip_internal_interface_patches` 清理内部块界面。
- **变形核心场景**：
  - `IMP` 为子午面强弯曲（轴向进口转径向出口）且含主/分流双叶片的典型离心叶轮，是检验**嵌套子午面直纹 FFD**（`z-r` 流道参数化 + 双叶片独立/协同 FFD）和端壁投影回归的关键算例。
  - 结合 `RD`（径向流道）与 `AD`（转折轴向回流道），可验证坐标映射与周期边界在不同流道姿态下的通用性。
