# MeshAmoeba Web GUI

An interactive, decoupled 3D studio for inspecting meshes, editing reference geometry,
FFD lattices, design variables, and geometric constraints, checking live violation
telemetry, running volume IDWarp quality checks, slicing volume meshes, and executing
perturbation stress tests.

## Decoupled Architecture

The core `MeshAmoeba.jl` package keeps **zero web dependencies** in the root
`Project.toml`. The GUI lives entirely inside `apps/gui/` as two standalone subprojects:

- **`apps/gui/backend/`** (`MeshAmoebaGUI`): pure-Julia HTTP and WebSocket server built
  on `HTTP.jl` and `JSON3.jl`, referencing the core library via local `Pkg.develop`.
- **`apps/gui/frontend/`**: Vite + TypeScript + React + Three.js (`three-mesh-bvh`)
  WebGL2 studio with dark CAD styling, interactive FFD gizmo dragging, surface picking,
  slice heatmaps, and live constraint telemetry.

## Quick Start

### 1. Build the Frontend (One-Time Setup)

Requires Node.js 22+ and npm:

```bash
cd apps/gui/frontend
npm ci
npm run build
```

This produces static production assets in `apps/gui/frontend/dist/`.

### 2. Initialize the Backend Environment (One-Time Setup)

From the repository root, using Julia 1.13+:

```bash
julia --project=apps/gui/backend -e 'using Pkg; Pkg.develop(path="."); Pkg.instantiate()'
```

Equivalently, from inside `apps/gui/backend/` (matching its `[sources]` path):

```bash
cd apps/gui/backend
julia --project=. -e 'using Pkg; Pkg.develop(path="../../.."); Pkg.instantiate()'
```

### 3. Launch with a Single Command

Serve the built frontend and API together from the backend launcher:

```bash
julia -t auto --project=apps/gui/backend apps/gui/backend/bin/launch.jl examples/SimpleEllipsoid/config.yml --port 8080
```

Open `http://127.0.0.1:8080` in a browser. Additional flags include `--host 127.0.0.1`
and `--open`.

## Development Mode (Vite HMR)

Run the backend and the Vite dev server in separate terminals:

```bash
# Terminal 1: Julia backend on 127.0.0.1:8080
julia -t auto --project=apps/gui/backend apps/gui/backend/bin/launch.jl examples/SimpleEllipsoid/config.yml --port 8080

# Terminal 2: Vite dev server proxying /api and /ws to 127.0.0.1:8080
cd apps/gui/frontend
npm run dev
```

## Wire Protocol Summary

All binary frames use Little-Endian byte ordering with a 4-byte ASCII magic header, a
`UInt32` JSON metadata length, UTF-8 JSON payload, zero-byte padding to a 4-byte boundary,
and tightly packed typed array buffers (`byte_offset` measured from byte `0` of the frame):

- **WebSocket `/ws/deform` (`MAG1`, `0x4D414731`)**:
  - Client sends JSON commands: `set_alpha`, `set_cp` (1-based `cp_index`), or `reset`.
  - Server responds with a single `MAG1` binary frame containing evaluation latency,
    updated `alpha`, FFD control-point coordinates, per-constraint status/violation
    telemetry, and packed `Float32` deformed surface vertex coordinates per zone.
- **Binary Mesh Downloads**:
  - `GET /api/mesh/surface` (`MAG2`, `0x4D414732`): zone/patch metadata, `Float32`
    surface vertices, and `UInt32` 0-based triangle indices.
  - `GET /api/mesh/obstacle/:idx` (`MAG3`, `0x4D414733`): 1-based obstacle STL metadata,
    `Float32` vertices, and `UInt32` 0-based triangle indices.
- **REST JSON `/api/*`**:
  - Consistent `{ "ok": true, ... }` / `{ "ok": false, "error": "..." }` envelopes for
    `GET /api/health`, `GET /api/state`, `POST /api/config/{load,save}`,
    `POST /api/export`, CRUD endpoints (`/api/ref-geom`, `/api/ffd`, `/api/dv`,
    `/api/constraints`), `POST /api/volume/{run,slice}`, and `POST /api/stress-test`.

## Running Tests

```bash
# Backend unit and HTTP/WebSocket tests
julia --project=apps/gui/backend -e 'using Pkg; Pkg.test()'

# Frontend typecheck, Vitest unit tests, and production build
cd apps/gui/frontend
npm run typecheck
npm test
npm run build
```

See the root [README](../../README.md) for core library testing and documentation.
