# SimpleEllipsoid — Mesh Info

## 1. 文件与基本拓扑

| 项目 | 值 |
| :--- | :--- |
| 文件名 | `SimpleEllipsoid_mesh.cgns` |
| 大小 / 格式 | 0.86 MB / CGNS **ADF**（读取时需经 `CGNS_jll.cgnsconvert` 转 HDF5） |
| Base / 维度 | `BASE#1`（`cell_dim = 3`, `phys_dim = 3`） |
| Zone | `SimpleEllipsoid_mesh`（`Unstructured`, `Float64`） |
| 单位制 | 未显式记录（无量纲，`D ≈ 1.0`） |
| 节点数 / 体单元数 | `6,085` nodes / `33,744` cells |
| 单元类型分布 | `TETRA_4`: `33,744`（Section `SOLID_1_1_SOLID`, code=10） |
| 包围盒 (Bounding Box) | `x ∈ [-0.5, 0.49992]`, `y ∈ [-0.49929, 0.4996]`, `z ∈ [-0.49964, 0.49942]` |

## 2. 边界面元 Patches (`ZoneBC`, `PointList` / `FaceCenter`)

| Patch 名 | 面元类型与数量 | 节点数 | 角色与几何特征 |
| :--- | :--- | :--- | :--- |
| `ELLIPSOID_2D` | `TRI_3`: `818` | `411` | 中心椭球/球面物面（变形目标面） |
| `FARFIELD_2D` | `TRI_3`: `860` | `432` | 外远场球面边界（固定面） |

## 3. 网格质量 (`compute_mesh_quality`)

- `min_vol = 1.93926e-8`（`n_vol_neg = 0`）
- `min_sj = 0.238427`（`n_sj_neg = 0`）
- `min_ang = 11.4347°`

## 4. `MeshAmoeba.CGNSReader` 兼容性与变形要点

- **读取状态**：**通过**（可直接通过当前 `CGNSReader` 读取）。
- **坐标系与变形建议**：原点中心球/椭球外流四面体网格，文件小巧（0.86 MB）、质量干净，适合作为通用 FFD、IDWarp 及 CI 轻量端到端回归算例。
- **物理与约束注意**：`ELLIPSOID_2D` 自由变形，`FARFIELD_2D` 固定；无周期界面或对称面。
