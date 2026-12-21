import "three";

declare module "three" {
  interface BufferGeometry {
    boundsTree?: {
      refit?: () => void;
    };
    computeBoundsTree?: () => unknown;
    disposeBoundsTree?: () => void;
  }
  interface Raycaster {
    firstHitOnly?: boolean;
  }
}
