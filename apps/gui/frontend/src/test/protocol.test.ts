import { describe, expect, it } from "vitest";
import {
  MAGIC_MAG1,
  MAGIC_MAG2,
  MAGIC_MAG3,
  alignedPayloadOffset,
  parseMag1Frame,
  parseMag2Surface,
  parseMag3Obstacle
} from "../api/protocol";

const encoder = new TextEncoder();

function buildFrame(magic: number, headerObj: Record<string, unknown>, payloadBytes: Uint8Array): ArrayBuffer {
  const jsonBytes = encoder.encode(JSON.stringify(headerObj));
  const payloadStart = alignedPayloadOffset(jsonBytes.byteLength);
  const buf = new ArrayBuffer(payloadStart + payloadBytes.byteLength);
  const view = new DataView(buf);
  view.setUint32(0, magic, true);
  view.setUint32(4, jsonBytes.byteLength, true);
  new Uint8Array(buf, 8, jsonBytes.byteLength).set(jsonBytes);
  new Uint8Array(buf, payloadStart, payloadBytes.byteLength).set(payloadBytes);
  return buf;
}

describe("MAG1/MAG2/MAG3 binary protocol decoders", () => {
  it("decodes MAG1 across all 4 JSON alignment remainders (0, 1, 2, 3)", () => {
    for (let padTarget = 0; padTarget < 4; padTarget += 1) {
      const verts = new Float32Array([0.1, 0.2, 0.3, 1.5, -2.5, 3.5]);
      const baseHeader = {
        seq: 7,
        eval_ms: 1.25,
        alpha: [0.4],
        cp_coords: [[0, 0, 0], [1, 0, 0]],
        constraints: [
          {
            name: "c" + "x".repeat(padTarget),
            type: "obstacle_containment",
            values: [-0.02, 0.0],
            violated: false,
            topologically_valid: true,
            message: "ok"
          }
        ],
        any_violated: false,
        constraints_stale: true,
        zones: [{ zone_index: 1, n_verts: 2, byte_offset: 0 }]
      };
      // Pre-compute byte offset matching the final JSON length.
      const jsonLen = encoder.encode(JSON.stringify(baseHeader)).byteLength;
      const offset0 = alignedPayloadOffset(jsonLen);
      baseHeader.zones[0].byte_offset = offset0;
      const finalLen = encoder.encode(JSON.stringify(baseHeader)).byteLength;
      baseHeader.zones[0].byte_offset = alignedPayloadOffset(finalLen);
      const checkLen = encoder.encode(JSON.stringify(baseHeader)).byteLength;
      const pStart = alignedPayloadOffset(checkLen);
      baseHeader.zones[0].byte_offset = pStart;

      const buf = buildFrame(MAGIC_MAG1, baseHeader, new Uint8Array(verts.buffer));
      const frame = parseMag1Frame(buf);
      expect(frame.header.seq).toBe(7);
      expect(frame.header.any_violated).toBe(false);
      expect(frame.header.constraints_stale).toBe(true);
      expect(frame.header.cp_coords).toHaveLength(2);
      const decoded = frame.zoneCoords.get(1);
      expect(decoded).toBeDefined();
      expect(Array.from(decoded!)).toEqual(Array.from(verts));
    }
  });

  it("decodes MAG2 surface bundle with Float32 vertices and Uint32 0-based indices", () => {
    const verts = new Float32Array([0, 0, 0, 1, 0, 0, 0, 1, 0]);
    const tris = new Uint32Array([0, 1, 2]);
    const payload = new Uint8Array(verts.byteLength + tris.byteLength);
    payload.set(new Uint8Array(verts.buffer), 0);
    payload.set(new Uint8Array(tris.buffer), verts.byteLength);

    const makeHeader = (vOff: number, tOff: number) => ({
      zones: [
        {
          zone_index: 1,
          name: "fluid",
          n_verts: 3,
          n_tris: 1,
          verts_byte_offset: vOff,
          tris_byte_offset: tOff,
          patches: [{ name: "wall", kind: "wall", motion: "deform", tri_start: 0, tri_count: 1 }]
        }
      ]
    });
    let off = alignedPayloadOffset(encoder.encode(JSON.stringify(makeHeader(100, 100))).byteLength);
    let hdr = makeHeader(off, off + verts.byteLength);
    off = alignedPayloadOffset(encoder.encode(JSON.stringify(hdr)).byteLength);
    hdr = makeHeader(off, off + verts.byteLength);

    const buf = buildFrame(MAGIC_MAG2, hdr, payload);
    const parsed = parseMag2Surface(buf);
    expect(parsed.zones).toHaveLength(1);
    expect(parsed.zones[0].meta.patches[0].kind).toBe("wall");
    expect(parsed.zones[0].meta.patches[0].motion).toBe("deform");
    expect(Array.from(parsed.zones[0].positions)).toEqual([0, 0, 0, 1, 0, 0, 0, 1, 0]);
    expect(Array.from(parsed.zones[0].indices)).toEqual([0, 1, 2]);
  });

  it("decodes MAG3 obstacle mesh", () => {
    const verts = new Float32Array([-1, -1, 0, 1, -1, 0, 0, 1, 0]);
    const tris = new Uint32Array([0, 1, 2]);
    const payload = new Uint8Array(verts.byteLength + tris.byteLength);
    payload.set(new Uint8Array(verts.buffer), 0);
    payload.set(new Uint8Array(tris.buffer), verts.byteLength);

    const makeHeader = (vOff: number, tOff: number) => ({
      name: "barrier",
      mode: "keep_out",
      n_verts: 3,
      n_tris: 1,
      verts_byte_offset: vOff,
      tris_byte_offset: tOff
    });
    let off = alignedPayloadOffset(encoder.encode(JSON.stringify(makeHeader(100, 100))).byteLength);
    let hdr = makeHeader(off, off + verts.byteLength);
    off = alignedPayloadOffset(encoder.encode(JSON.stringify(hdr)).byteLength);
    hdr = makeHeader(off, off + verts.byteLength);

    const buf = buildFrame(MAGIC_MAG3, hdr, payload);
    const parsed = parseMag3Obstacle(buf);
    expect(parsed.meta.name).toBe("barrier");
    expect(parsed.meta.mode).toBe("keep_out");
    expect(Array.from(parsed.positions)).toEqual([-1, -1, 0, 1, -1, 0, 0, 1, 0]);
    expect(Array.from(parsed.indices)).toEqual([0, 1, 2]);
  });

  it("rejects bad magic numbers and truncated buffers", () => {
    expect(() => parseMag1Frame(new ArrayBuffer(4))).toThrow(/truncated/i);
    const badMagic = new ArrayBuffer(12);
    new DataView(badMagic).setUint32(0, 0xdeadbeef, true);
    expect(() => parseMag1Frame(badMagic)).toThrow(/magic mismatch/i);
  });

  it("parses MAG2 edgeIndices when present and falls back to empty when omitted", () => {
    const verts = new Float32Array([0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0]);
    const tris = new Uint32Array([0, 1, 2, 0, 2, 3]);
    const edges = new Uint32Array([0, 1, 1, 2, 2, 3, 3, 0]); // 4 quad outer edges, no diagonal
    const payload = new Uint8Array(verts.byteLength + tris.byteLength + edges.byteLength);
    payload.set(new Uint8Array(verts.buffer), 0);
    payload.set(new Uint8Array(tris.buffer), verts.byteLength);
    payload.set(new Uint8Array(edges.buffer), verts.byteLength + tris.byteLength);

    const makeHeader = (vOff: number, tOff: number, eOff: number) => ({
      zones: [
        {
          zone_index: 1,
          name: "quad_zone",
          n_verts: 4,
          n_tris: 2,
          n_edges: 4,
          verts_byte_offset: vOff,
          tris_byte_offset: tOff,
          edges_byte_offset: eOff,
          patches: [
            { name: "wall", role: "moving", tri_start: 0, tri_count: 2, edge_start: 0, edge_count: 4 }
          ]
        }
      ]
    });
    let off = alignedPayloadOffset(encoder.encode(JSON.stringify(makeHeader(100, 100, 100))).byteLength);
    let hdr = makeHeader(off, off + verts.byteLength, off + verts.byteLength + tris.byteLength);
    off = alignedPayloadOffset(encoder.encode(JSON.stringify(hdr)).byteLength);
    hdr = makeHeader(off, off + verts.byteLength, off + verts.byteLength + tris.byteLength);

    const buf = buildFrame(MAGIC_MAG2, hdr, payload);
    const parsed = parseMag2Surface(buf);
    expect(parsed.zones[0].edgeIndices).toEqual(edges);
    expect(parsed.zones[0].meta.n_edges).toBe(4);
    expect(parsed.zones[0].meta.patches[0].edge_count).toBe(4);

    // Legacy fallback when n_edges / edges_byte_offset omitted.
    const legacyPayload = payload.slice(0, verts.byteLength + tris.byteLength);
    const makeLegacy = (vOff: number, tOff: number) => ({
      zones: [
        {
          zone_index: 1,
          name: "legacy",
          n_verts: 4,
          n_tris: 2,
          verts_byte_offset: vOff,
          tris_byte_offset: tOff,
          patches: [{ name: "wall", role: "moving", tri_start: 0, tri_count: 2 }]
        }
      ]
    });
    let lOff = alignedPayloadOffset(encoder.encode(JSON.stringify(makeLegacy(100, 100))).byteLength);
    let lHdr = makeLegacy(lOff, lOff + verts.byteLength);
    lOff = alignedPayloadOffset(encoder.encode(JSON.stringify(lHdr)).byteLength);
    lHdr = makeLegacy(lOff, lOff + verts.byteLength);
    const lParsed = parseMag2Surface(buildFrame(MAGIC_MAG2, lHdr, legacyPayload));
    expect(lParsed.zones[0].edgeIndices).toHaveLength(0);
    expect(lParsed.zones[0].featureEdgeIndices).toHaveLength(0);
  });

  it("decodes MAG2 featureEdgeIndices when present", () => {
    const verts = new Float32Array([0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 1, 0]);
    const tris = new Uint32Array([0, 1, 2, 0, 2, 3]);
    const edges = new Uint32Array([0, 1, 1, 2, 2, 3, 3, 0]);
    const fedges = new Uint32Array([0, 1, 2, 3]);
    const payload = new Uint8Array(
      verts.byteLength + tris.byteLength + edges.byteLength + fedges.byteLength
    );
    payload.set(new Uint8Array(verts.buffer), 0);
    payload.set(new Uint8Array(tris.buffer), verts.byteLength);
    payload.set(new Uint8Array(edges.buffer), verts.byteLength + tris.byteLength);
    payload.set(
      new Uint8Array(fedges.buffer),
      verts.byteLength + tris.byteLength + edges.byteLength
    );
    const makeHeader = (vOff: number, tOff: number, eOff: number, feOff: number) => ({
      zones: [
        {
          zone_index: 1,
          name: "fe_zone",
          n_verts: 4,
          n_tris: 2,
          n_edges: 4,
          n_feature_edges: 2,
          verts_byte_offset: vOff,
          tris_byte_offset: tOff,
          edges_byte_offset: eOff,
          feature_edges_byte_offset: feOff,
          patches: [{ name: "wall", role: "moving", tri_start: 0, tri_count: 2, edge_start: 0, edge_count: 4 }]
        }
      ]
    });
    let off = alignedPayloadOffset(encoder.encode(JSON.stringify(makeHeader(100, 100, 100, 100))).byteLength);
    const feBase = (b: number) => [b, b + verts.byteLength, b + verts.byteLength + tris.byteLength, b + verts.byteLength + tris.byteLength + edges.byteLength] as const;
    let [vO, tO, eO, fO] = feBase(off);
    let hdr = makeHeader(vO, tO, eO, fO);
    off = alignedPayloadOffset(encoder.encode(JSON.stringify(hdr)).byteLength);
    [vO, tO, eO, fO] = feBase(off);
    hdr = makeHeader(vO, tO, eO, fO);

    const parsed = parseMag2Surface(buildFrame(MAGIC_MAG2, hdr, payload));
    expect(parsed.zones[0].meta.n_feature_edges).toBe(2);
    expect(parsed.zones[0].featureEdgeIndices).toEqual(fedges);
  });
});
