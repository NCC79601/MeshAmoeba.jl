# VariableNGV — Mesh Info

本目录包含两份网格文件：
1. `VariableNGV_mesh.cgns`（~10 MB，重生成版）：STAR-CCM+ 启用 `Generate only standard prismatic cells` 后导出的**标准共形四面体+棱柱+金字塔网格**（主测算例）。
2. `VariableNGV_mesh_withpoly.cgns`（~28 MB，初版保留）：未关闭通用多面体选项时的 `NGON_n` / `NFACE_n` 导出文件，专门用作**多面体异常拦截负面测试用例**。

## 1. 主测网格拓扑与单元分布 (`VariableNGV_mesh.cgns`)

| 项目 | 值 |
| :--- | :--- |
| 文件名 / 格式 | `VariableNGV_mesh.cgns` / CGNS **HDF5**（STAR-CCM+ 导出） |
| Base / Zone | `Base` / `Region`（`Unstructured`, `Float64`, `Meter`） |
| 节点数 / 体单元数 | `58,740` nodes / `158,592` cells |
| 单元类型分布 (`Section Region`, `CGNS_MIXED` `code=20`) | `PENTA_6`: `84,170` + `TETRA_4`: `74,322` + `PYRA_5`: `100` |
| 包围盒 (Bounding Box) | `x ∈ [-0.01400, 0.00920]`, `y ∈ [0.01772, 0.02983]`, `z ∈ [-0.01927, 0.02116]`（`z` 轴向、`r_xy` 径向） |

## 2. 边界面元 Patches (`9` 个标准 `TRI_3` Sections + `ZoneBC`)

| Section / Patch 名 | `TRI_3` 面数 | 作用与特征 |
| :--- | :--- | :--- |
| `Passage.Blade` | `4,147` | 叶片主体 |
| `Passage.HubHinge` | `1,046` | 轮毂旋转铰链区（与 `Hub` 和 `Blade` 共形相连） |
| `Passage.Hub` | `5,024` | 轮毂其余曲面 |
| `Passage.ShroudHinge` | `967` | 机匣旋转铰链区（与 `Shroud` 和 `Blade` 共形相连） |
| `Passage.Shroud` | `4,556` | 机匣其余曲面 |
| `Passage.Inlet` | `48` | 进口面 |
| `Passage.Outlet` | `84` | 出口面 |
| `Passage.PeriodicHigh` | `506` | 旋转周期高侧 |
| `Passage.PeriodicLow` | `506` | 旋转周期低侧 |

## 3. 网格质量与拓扑验证 (`VariableNGV_mesh.cgns`)

- `min_vol = 7.97611e-15`（`n_inverted = 0` — **无负体积单元**）
- `min_sj = 0.019282`（`n_negative_jacobian = 0`）
- `min_ang = 1.0644°`，`is_valid_quality = true`
- 拓扑验证：`is_conformal = true`，`n_exterior_faces = 16,884`，`n_uncovered_exterior_faces = 0`，`n_nonconformal_faces = 0`
- 写回验证：`write_mesh(CGNSOverwriteWriter(), ...)` HDF5 坐标覆写与重读一致（`max_diff = 0.0`）。

## 4. 负面测试算例 (`VariableNGV_mesh_withpoly.cgns`)

- 包含 `Polyfaces_Region` (`NGON_n`, `code=22`) 与 `Region` (`NFACE_n`, `code=23`)，以及 `9` 个 `NGON_n` 边界节区。
- `read_mesh(CGNSReader(), "VariableNGV_mesh_withpoly.cgns")` 已验证可精准报错拒绝：
  > `Unsupported polyhedral/polygonal CGNS Elements_t type code 22 (NGON_n)...`

## 5. 变形要点

- `Passage.Blade` 绕铰链轴作大角度（`20°+`）刚体/复合变形，`HubHinge` / `ShroudHinge` 共形跟随旋转并保持与轮毂/机匣参数面贴合，重点检验高密棱柱附面层与周期界面的大变形鲁棒性。
