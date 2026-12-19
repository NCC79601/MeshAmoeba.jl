# STARCompressor — Mesh Info

## 1. 文件与基本拓扑

| 项目 | 值 |
| :--- | :--- |
| 文件名 | `STARCompressor_mesh.cgns` |
| 大小 / 格式 | 25.64 MB / CGNS **HDF5**（STAR-CCM+ 导出，TurboGrid 转入后生成近叶根附面层结构化特征） |
| Base / 单位制 | `Base` / `Kilogram, Meter, Second, Kelvin, Degree`（轴向为 `z`，径向为 `r_xy`） |
| Zone 1 (`R1.FlowpathR1`) | `119,362` nodes / `110,870` cells（`HEXA_8` `110,750` + `PENTA_6` `120`） |
| Zone 2 (`S1.FlowpathS1`) | `109,921` nodes / `101,920` cells（`HEXA_8` `101,920`） |
| 总计 | `229,283` nodes / `212,790` cells（**多 Zone 网格**） |

## 2. `ZoneGridConnectivity`（周期与级间交界面，均标注为 `Abutting`）

| Zone | Connectivity 名 | 面数对应（本区 ↔ 对侧） | 说明 |
| :--- | :--- | :--- | :--- |
| `R1.FlowpathR1` | `FlowpathR1:FlowpathR1` | `1,920 ↔ 1,920` | `R1` 自周期（`R1PeriodicHigh/Low`，`15` 叶片） |
| `S1.FlowpathS1` | `FlowpathS1:FlowpathS1` | `2,320 ↔ 2,320` | `S1` 自周期（`S1PeriodicHigh/Low`，`23` 叶片） |
| `R1` ↔ `S1` | `FlowpathR1:FlowpathS1` | `1,000 ↔ 1,040` | **非共形级间掺混面**（R1 与 S1 网格点不一一对应） |

## 3. 网格质量与拓扑验证 (`compute_zone_quality` / `validate_zone_topology`)

- **Zone 1 (`R1.FlowpathR1`)**：
  - `min_vol = 3.2398e-15`（`n_inverted = 0` — **无负体积单元**）
  - `min_sj = -6.238e-4`（`n_negative_jacobian = 86`），`min_ang = -83.05°`
  - 拓扑验证：`is_conformal = true`，`n_exterior_faces = 16,946`，`n_uncovered_exterior_faces = 0`，`n_nonconformal_faces = 0`
- **Zone 2 (`S1.FlowpathS1`)**：
  - `min_vol = 1.9792e-14`（`n_inverted = 0` — **无负体积单元**）
  - `min_sj = -1.328e-3`（`n_negative_jacobian = 80`），`min_ang = -85.94°`
  - 拓扑验证：`is_conformal = true`，`n_exterior_faces = 15,736`，`n_uncovered_exterior_faces = 0`，`n_nonconformal_faces = 0`
- **总体有效性**：`is_valid_quality = true`；两区负 Scaled Jacobian 原因已定位于叶根倒圆（Hub Fillet）超薄附面层角落微凹角点（单元总体积均严格为正）。

## 4. `MeshAmoeba.CGNSReader` 兼容性与变形要点

- **读取与写回状态**：**通过**（验证多 Zone 读取、`check_conformal = true`、以及 `CGNSOverwriteWriter` 多 Zone 无损覆写回读 `max_diff = 0.0`）。
- **质量判据与掺混面切向滑动计划**：
  1. `ZoneQualityReport` 已分离 `n_inverted`（`vol ≤ 0` 硬判据）与 `n_negative_jacobian`（`sj ≤ 0` 诊断告警），`is_valid_quality` 判定 `STARCompressor` 原网格有效通过。
  2. `FlowpathR1:FlowpathS1`（`1,000 ↔ 1,040` 非共形级间掺混面）：计划在后续变形阶段将其建模为"共用旋转母线回转面（meridional surface of revolution $\mathcal{S}_{\text{mix}}$）约束"，允许界面节点在该混合面内**切向滑动**（若端壁随叶型变形，则先更新公共母线并重新生成回转面 $\mathcal{S}_{\text{mix}}$），同时保持旋转周期与叶根-机匣封闭性。
