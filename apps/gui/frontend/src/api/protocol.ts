import type {
  Mag1Frame,
  Mag1Header,
  Mag2SurfaceBundle,
  Mag2ZoneMeta,
  Mag3ObstacleMesh,
  Mag3ObstacleMeta
} from "./types";

export const MAGIC_MAG1 = 0x4d414731; // "MAG1"
export const MAGIC_MAG2 = 0x4d414732; // "MAG2"
export const MAGIC_MAG3 = 0x4d414733; // "MAG3"

const textDecoder = new TextDecoder("utf-8");

export function alignedPayloadOffset(jsonLen: number): number {
  const pad = (4 - (jsonLen % 4)) % 4;
  return 8 + jsonLen + pad;
}

function decodeEnvelope<T>(buffer: ArrayBuffer, expectedMagic: number, label: string): {
  header: T;
  view: DataView;
  byteLength: number;
} {
  if (buffer.byteLength < 8) {
    throw new Error(`${label} frame truncated: expected at least 8 bytes, got ${buffer.byteLength}`);
  }
  const view = new DataView(buffer);
  const magic = view.getUint32(0, true);
  if (magic !== expectedMagic) {
    throw new Error(
      `${label} magic mismatch: expected 0x${expectedMagic.toString(16)}, got 0x${magic.toString(16)}`
    );
  }
  const jsonLen = view.getUint32(4, true);
  const payloadStart = alignedPayloadOffset(jsonLen);
  if (8 + jsonLen > buffer.byteLength || payloadStart > buffer.byteLength) {
    throw new Error(`${label} frame truncated: header length ${jsonLen} exceeds ${buffer.byteLength} bytes`);
  }
  const jsonBytes = new Uint8Array(buffer, 8, jsonLen);
  const header = JSON.parse(textDecoder.decode(jsonBytes)) as T;
  return { header, view, byteLength: buffer.byteLength };
}

function readFloat32Slice(buffer: ArrayBuffer, byteOffset: number, count: number, label: string): Float32Array {
  if (!Number.isInteger(byteOffset) || !Number.isInteger(count) || byteOffset < 0 || count < 0) {
    throw new Error(`${label} float32 slice invalid range: offset=${byteOffset}, count=${count}`);
  }
  const byteLen = count * 4;
  if (byteOffset + byteLen > buffer.byteLength) {
    throw new Error(`${label} float32 slice out of bounds: [${byteOffset}, ${byteOffset + byteLen}) in ${buffer.byteLength}`);
  }
  if (byteOffset % 4 === 0) {
    return new Float32Array(buffer, byteOffset, count).slice();
  }
  const copy = buffer.slice(byteOffset, byteOffset + byteLen);
  return new Float32Array(copy);
}

function readUint32Slice(buffer: ArrayBuffer, byteOffset: number, count: number, label: string): Uint32Array {
  if (!Number.isInteger(byteOffset) || !Number.isInteger(count) || byteOffset < 0 || count < 0) {
    throw new Error(`${label} uint32 slice invalid range: offset=${byteOffset}, count=${count}`);
  }
  const byteLen = count * 4;
  if (byteOffset + byteLen > buffer.byteLength) {
    throw new Error(`${label} uint32 slice out of bounds: [${byteOffset}, ${byteOffset + byteLen}) in ${buffer.byteLength}`);
  }
  if (byteOffset % 4 === 0) {
    return new Uint32Array(buffer, byteOffset, count).slice();
  }
  const copy = buffer.slice(byteOffset, byteOffset + byteLen);
  return new Uint32Array(copy);
}

export function parseMag1Frame(buffer: ArrayBuffer): Mag1Frame {
  const { header } = decodeEnvelope<Mag1Header>(buffer, MAGIC_MAG1, "MAG1");
  const zoneCoords = new Map<number, Float32Array>();
  for (const z of header.zones) {
    zoneCoords.set(
      z.zone_index,
      readFloat32Slice(buffer, z.byte_offset, z.n_verts * 3, `MAG1 zone ${z.zone_index}`)
    );
  }
  return { header, zoneCoords };
}

export function parseMag2Surface(buffer: ArrayBuffer): Mag2SurfaceBundle {
  const { header } = decodeEnvelope<{ zones: Mag2ZoneMeta[] }>(buffer, MAGIC_MAG2, "MAG2");
  const zones = header.zones.map((meta) => {
    const hasEdges =
      typeof meta.n_edges === "number" &&
      meta.n_edges > 0 &&
      typeof meta.edges_byte_offset === "number";
    const hasFeatureEdges =
      typeof meta.n_feature_edges === "number" &&
      meta.n_feature_edges > 0 &&
      typeof meta.feature_edges_byte_offset === "number";
    return {
      meta,
      positions: readFloat32Slice(
        buffer,
        meta.verts_byte_offset,
        meta.n_verts * 3,
        `MAG2 zone ${meta.zone_index} verts`
      ),
      indices: readUint32Slice(
        buffer,
        meta.tris_byte_offset,
        meta.n_tris * 3,
        `MAG2 zone ${meta.zone_index} tris`
      ),
      edgeIndices: hasEdges
        ? readUint32Slice(
            buffer,
            meta.edges_byte_offset!,
            meta.n_edges! * 2,
            `MAG2 zone ${meta.zone_index} edges`
          )
        : new Uint32Array(0),
      featureEdgeIndices: hasFeatureEdges
        ? readUint32Slice(
            buffer,
            meta.feature_edges_byte_offset!,
            meta.n_feature_edges! * 2,
            `MAG2 zone ${meta.zone_index} feature edges`
          )
        : new Uint32Array(0)
    };
  });
  return { zones };
}

export function parseMag3Obstacle(buffer: ArrayBuffer): Mag3ObstacleMesh {
  const { header } = decodeEnvelope<Mag3ObstacleMeta>(buffer, MAGIC_MAG3, "MAG3");
  return {
    meta: header,
    positions: readFloat32Slice(buffer, header.verts_byte_offset, header.n_verts * 3, `MAG3 obstacle ${header.name} verts`),
    indices: readUint32Slice(buffer, header.tris_byte_offset, header.n_tris * 3, `MAG3 obstacle ${header.name} tris`)
  };
}
