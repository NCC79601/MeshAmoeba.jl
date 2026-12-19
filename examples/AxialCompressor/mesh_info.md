# AxialCompressor — Mesh Info

本算例包含 ANSYS TurboGrid 导出的 3 套 CGNS **ADF** 单通道网格（Base 均为 `Base`，Zone 均为非结构单区 `Passage`, `Float64`，单位制未显式记录，`z` 为旋转轴、`r_xy = hypot(x, y)` 为径向）。

## 1. 三套网格概览与质量指标 (`compute_mesh_quality`)

| 文件名 | 大小 | 节点数 | 体单元数与类型 | 包围盒 & 径向范围 (`m`量级) | 质量 (`min_vol` / `min_sj` / `min_ang` / 负单元) | `CGNSReader` |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `R1_mesh.cgns` | 8.07 MB | `126,214` | `118,783` (`HEXA_8` `117,873` + `PENTA_6` `910`) | `x ∈ [-0.05153, 0.01167]`, `y ∈ [0.05418, 0.11]`, `z ∈ [-0.07, 0.0247]`, `r_xy ∈ [0.06, 0.11]` | `1.2149e-14` / `0.25785` / `12.9033°` / `n_vol_neg=0, n_sj_neg=0` | **通过** |
| `R1_nonconformal_mesh.cgns` | 7.70 MB | `127,488` | `118,757` (`HEXA_8` `118,757`) | 叶顶带 GGI 交界面，共形核心一致 | `1.18022e-14` / `0.44989` / `26.7369°` / `n_inv=0`（`check_conformal=false` 下） | **已默认拦截拒收**（`1,090` 非共形面） |
| `S1_mesh.cgns` | 4.39 MB | `70,479` | `65,000` (`HEXA_8` `65,000`) | `x ∈ [-0.00788, 0.03314]`, `y ∈ [0.06192, 0.1074]`, `z ∈ [0.02236, 0.12]`, `r_xy ∈ [0.06385, 0.1074]` | `1.72245e-14` / `0.80362` / `53.477°` / `n_vol_neg=0, n_sj_neg=0` | **通过** |

> 注：`introductions.md` 记录 `R1_mesh` 节点数为 `127,270`，实际文件为 `126,214`。

## 2. 边界 Patches 与 TurboGrid 导出特征

- **周期参数（绕 `z` 轴旋转周期）**：
  - `R1_mesh` / `R1_nonconformal_mesh`：`INBlock PER1/2` 与 `Passage PER1/2` 夹角均为 `Δθ = 24.0°`（`15` 叶片）。
  - `S1_mesh`：`Δθ = 15.6522°`（`23` 叶片）。
- **`ZoneBC` 含内部共形块界面（`PointRange` / `FaceCenter`, 共 17 个）**：
  - 在 `R1_mesh` 中，除常规物理边界（`BLADE` `3,438` 面：`70 TRI_3 + 3,368 QUAD_4`；`Passage SHROUD` `3,085` 面：`70 TRI_3 + 3,015 QUAD_4`；`Passage HUB` `2,227` 面；`INBlock INFLOW`；`Passage OUTFLOW`；`PER1/2`）外，TurboGrid 仍将块间共形内部交界面保留在 `ZoneBC` 中：
    - `INFLOW Passage` (`989` 面) ↔ `OUTFLOW INBlock` (`989` 面)：共享全部 `1,056 / 1,056` 个节点 ID。
    - `BLD HIGH` (`1,320` 面) ↔ `BLD GEO HIGH` (`1,442` 面)：共享 `1,395` 个节点 ID（`BLD HIGH` ⊆ `BLD GEO HIGH`）。
    - `BLD LOW` (`1,260` 面) ↔ `BLD GEO LOW` (`1,138` 面)：共享 `1,210` 个节点 ID（`BLD GEO LOW` ⊆ `BLD LOW`）。
  - 若壁面识别或边界汇总不区分这些内部界面，会导致内部虚拟面被误当作外边界壁面！
  - **拓扑验证实测 (`validate_zone_topology`)**：`R1_mesh` 与 `S1_mesh` 均满足 `is_conformal = true`、`n_uncovered_exterior_faces = 0`、`n_nonconformal_faces = 0`；其中单元面入度为 `2` 的纯内部共形块界面已自动识别为 `internal_interface_patches`（`R1`: `["INFLOW Passage", "OUTFLOW INBlock"]`; `S1`: `["INFLOW OUTBlock", "OUTFLOW Passage"]`），可通过 `strip_internal_interface_patches` 一键剥离。而 `BLD HIGH`/`BLD GEO HIGH`、`BLD LOW`/`BLD GEO LOW` 均为外部周期边界表面。

## 3. `R1_nonconformal_mesh.cgns` 非共形界面检出特征

- 与 `R1_mesh` 相比，`ZoneBC` 额外存在 2 个叶尖间隙交界面 patch（且**无** `ZoneGridConnectivity` 记录）：
  - `SHROUD TIP GGI SIDE 1`：`715` `QUAD_4` 面，`784` nodes，`z ∈ [-0.01364, 0.01083]`, `r_xy ∈ [0.10789, 0.10974]`
  - `SHROUD TIP GGI SIDE 2`：`819` `QUAD_4` 面，`896` nodes，相同空间范围，但与 `SIDE 1` 仅共享 `28` 个节点 ID（`44` 个重合坐标点）。
- **拦截验证**：现行 `read_mesh(CGNSReader(), ...)` 默认启用 `check_conformal = true`，已精准检出 `1,090` 个零间隙反法向重叠面及配对 `(SHROUD TIP GGI SIDE 1, SHROUD TIP GGI SIDE 2)` 并抛出错误拒绝加载（传入 `check_conformal = false` 可供排查检查）。
