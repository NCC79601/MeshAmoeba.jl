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
          patches: [{ name: "wall", role: "moving", tri_start: 0, tri_count: 1 }]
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
    expect(parsed.zones[0].meta.patches[0].role).toBe("moving");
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
});
