# Transporter — Mesh Info

## 1. 文件与基本拓扑

| 项目 | 值 |
| :--- | :--- |
| 文件名 | `Transporter_mesh.cgns` |
| 大小 / 格式 | 29.22 MB / CGNS **HDF5**（STAR-CCM+ 导出） |
| Base / 单位制 | `Base` / `Meter` |
| Zone | `Region`（`Unstructured`, `Float64`） |
| 节点数 / 体单元数 | `65,535` nodes / `318,832` cells |
| 单元类型分布 | `TETRA_4`: `307,004` + `PYRA_5`: `11,828`（**无 `PENTA_6` 三棱柱**，四边形面元上直接由金字塔过渡到四面体） |
| 包围盒 (Bounding Box) | `x ∈ [-9.9976, 9.9976]`, `y ∈ [-9.996, 7.655e-15]`, `z ∈ [-9.9974, 9.9974]`（`y ≤ 0` 半模） |

## 2. 边界 Patches (`ZoneBC`, `PointRange` / `FaceCenter`, 共 9 个)

- 含机体、发动机进/排气、远场及半模对称面等 9 个边界面组。
- **32 字符名称截断风险**：STAR-CCM+ 的层级命名触发了 CGNS 标识符 `32` 字符上限，实际 CGNS 内存储名已截断，例如：
  - `Fluid.generictransport.EngineInl`
  - `Fluid.generictransport.EngineOut`
  - `Fluid.generictransport.Horizonta`
- 在编写 YAML 配置或交互式 GUI 选取 patch 时，需严格匹配或通过子串模糊匹配读取到的实际 patch 名称，避免与截断前的原始长名不一致导致找不到边界。

## 3. 网格质量 (`compute_mesh_quality`)

- `min_vol = 4.9179e-10`（`n_vol_neg = 0`）
- `min_sj = 0.02927`（`n_sj_neg = 0`）
- `min_ang = 2.86°`（最小面角偏尖锐，但全网格体积与 Scaled Jacobian 均为正）

## 4. `MeshAmoeba.CGNSReader` 兼容性与变形要点

- **读取状态**：**通过**（验证了纯 `TETRA_4 + PYRA_5` 混合体单元读写）。
- **坐标系与变形建议**：
  - 全三维工程半模（`y ≤ 0` 对称面 + 较大包围域），可用于验证 `TETRA_4 + PYRA_5` 混合网格、大型外流半模对称约束及 `32` 字符截断边界名的配置健壮性；若需要支持真实长边界名（如通过 CGNS `Descriptor_t` 或别名映射），后续可考虑补充处理。
