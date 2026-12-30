import * as THREE from "three";

export type TrackballEventType = "start" | "change" | "end";
export type NavInputMode = "mouse" | "trackpad";
type TrackballListener = () => void;

export interface WheelGestureSample {
  ctrlKey: boolean;
  deltaY: number;
  timeStamp: number;
}

const GESTURE_GAP_MS = 180;
const PINCH_AFTER_PAN_COOLDOWN_MS = 180;
const PINCH_DEADZONE_AFTER_PAN = 4.0;

/**
 * Deterministic wheel/trackpad gesture router:
 * - "mouse": every wheel event zooms (zero latency, no device heuristics).
 * - "trackpad": two-finger scrolling always pans; pinch (ctrlKey) zooms, with a
 *   small post-pan micro-jitter deadzone to avoid accidental zoom on finger lift.
 */
export class WheelGestureTracker {
  private gestureLock: "none" | "pan" | "zoom" = "none";
  private lastEventTime = -Infinity;
  private lastPanTime = -Infinity;
  private pinchAccum = 0;

  reset(): void {
    this.gestureLock = "none";
    this.lastEventTime = -Infinity;
    this.lastPanTime = -Infinity;
    this.pinchAccum = 0;
  }

  classify(sample: WheelGestureSample, mode: NavInputMode): "pan" | "zoom" | "ignore" {
    if (mode === "mouse") {
      this.gestureLock = "zoom";
      this.pinchAccum = 0;
      this.lastEventTime = sample.timeStamp;
      return "zoom";
    }

    if (sample.timeStamp - this.lastEventTime > GESTURE_GAP_MS) {
      this.gestureLock = "none";
      this.pinchAccum = 0;
    }
    this.lastEventTime = sample.timeStamp;

    if (sample.ctrlKey) {
      if (this.gestureLock === "zoom") {
        return "zoom";
      }
      if (
        this.gestureLock === "pan" ||
        sample.timeStamp - this.lastPanTime <= PINCH_AFTER_PAN_COOLDOWN_MS
      ) {
        this.pinchAccum += Math.abs(sample.deltaY);
        if (this.pinchAccum < PINCH_DEADZONE_AFTER_PAN) {
          return "ignore";
        }
      }
      this.gestureLock = "zoom";
      return "zoom";
    }

    this.gestureLock = "pan";
    this.lastPanTime = sample.timeStamp;
    this.pinchAccum = 0;
    return "pan";
  }
}

/**
 * Quaternion free-orbit CAD controller with separate camera `target`, `orbitPivot`, and
 * cached `zoomAnchor`:
 * - LMB: Orbit around pinned pivot, picked surface point, or `target` (never world origin).
 * - RMB drag (>= 4 px max excursion) or Alt/Option + LMB: Vertical Dolly.
 * - MMB, Shift + LMB, or trackpad 2-finger scroll: Pan.
 * - Wheel / pinch: Cached-anchor Zoom to Cursor.
 */
export class CadTrackballControls {
  object: THREE.Camera;
  readonly domElement: HTMLElement;
  readonly target = new THREE.Vector3();

  /** Optional user-pinned rotation center. When null, drags query `pickPivot` or fall back to `target`. */
  pinnedPivot: THREE.Vector3 | null = null;
  /** Optional callback returning a world-space surface hit under (clientX, clientY). */
  pickPivot: ((clientX: number, clientY: number) => THREE.Vector3 | null) | null = null;
  navInputMode: NavInputMode = "mouse";

  enabled = true;
  enableRotate = true;
  enablePan = true;
  enableZoom = true;
  rotateSpeed = 1.0;
  zoomSpeed = 1.0;
  minDistance = 1e-4;
  maxDistance = Infinity;
  // Kept for drop-in compatibility with OrbitControls callers.
  minPolarAngle = 0;
  maxPolarAngle = Math.PI;
  mouseButtons: { LEFT: number; MIDDLE: number; RIGHT: number } = {
    LEFT: THREE.MOUSE.ROTATE,
    MIDDLE: THREE.MOUSE.PAN,
    RIGHT: THREE.MOUSE.DOLLY
  };

  private readonly listeners: Record<TrackballEventType, Set<TrackballListener>> = {
    start: new Set(),
    change: new Set(),
    end: new Set()
  };

  private dragMode: "none" | "rotate" | "pan" | "dolly" = "none";
  private prevX = 0;
  private prevY = 0;
  private downX = 0;
  private downY = 0;
  private maxExcursion = 0;
  private activePointerId: number | null = null;
  private activePivot = new THREE.Vector3();
  private wheelEndTimer: number | null = null;
  private readonly wheelTracker = new WheelGestureTracker();

  private zoomAnchor: THREE.Vector3 | null = null;
  private zoomAnchorClientX = 0;
  private zoomAnchorClientY = 0;
  private zoomAnchorTime = 0;

  private readonly tmpOffset = new THREE.Vector3();
  private readonly tmpTargetOffset = new THREE.Vector3();
  private readonly tmpViewDir = new THREE.Vector3();
  private readonly tmpQuatYaw = new THREE.Quaternion();
  private readonly tmpQuatPitch = new THREE.Quaternion();
  private readonly tmpQuat = new THREE.Quaternion();
  private readonly tmpRight = new THREE.Vector3();
  private readonly tmpUp = new THREE.Vector3();
  private readonly tmpPan = new THREE.Vector3();
  private readonly tmpScaleVec = new THREE.Vector3();

  private readonly boundPointerDown = (ev: PointerEvent) => this.onPointerDown(ev);
  private readonly boundPointerMove = (ev: PointerEvent) => this.onPointerMove(ev);
  private readonly boundPointerUp = (ev: PointerEvent) => this.onPointerUp(ev);
  private readonly boundCancel = () => this.endDrag();
  private readonly boundWheel = (ev: WheelEvent) => this.onWheel(ev);

  constructor(object: THREE.Camera, domElement: HTMLElement) {
    this.object = object;
    this.domElement = domElement;
    domElement.addEventListener("pointerdown", this.boundPointerDown);
    domElement.addEventListener("wheel", this.boundWheel, { passive: false });
    window.addEventListener("pointermove", this.boundPointerMove);
    window.addEventListener("pointerup", this.boundPointerUp);
    window.addEventListener("pointercancel", this.boundCancel);
    window.addEventListener("blur", this.boundCancel);
  }

  addEventListener(type: TrackballEventType, listener: TrackballListener): void {
    this.listeners[type].add(listener);
  }

  removeEventListener(type: TrackballEventType, listener: TrackballListener): void {
    this.listeners[type].delete(listener);
  }

  getLastMaxExcursion(): number {
    return this.maxExcursion;
  }

  private emit(type: TrackballEventType): void {
    for (const fn of this.listeners[type]) {
      fn();
    }
  }

  update(): void {
    if (this.object.up.lengthSq() < 1e-12) {
      this.object.up.set(0, 1, 0);
    } else {
      this.object.up.normalize();
    }
    this.object.lookAt(this.target);
    this.object.updateMatrixWorld();
  }

  dispose(): void {
    if (this.wheelEndTimer !== null) {
      window.clearTimeout(this.wheelEndTimer);
      this.wheelEndTimer = null;
    }
    this.wheelTracker.reset();
    this.domElement.removeEventListener("pointerdown", this.boundPointerDown);
    this.domElement.removeEventListener("wheel", this.boundWheel);
    window.removeEventListener("pointermove", this.boundPointerMove);
    window.removeEventListener("pointerup", this.boundPointerUp);
    window.removeEventListener("pointercancel", this.boundCancel);
    window.removeEventListener("blur", this.boundCancel);
    this.listeners.start.clear();
    this.listeners.change.clear();
    this.listeners.end.clear();
  }

  private resolvePivot(clientX: number, clientY: number): THREE.Vector3 {
    if (this.pinnedPivot) {
      this.activePivot.copy(this.pinnedPivot);
      return this.activePivot;
    }
    const picked = this.pickPivot?.(clientX, clientY);
    if (picked) {
      this.activePivot.copy(picked);
      return this.activePivot;
    }
    this.activePivot.copy(this.target);
    return this.activePivot;
  }

  private onPointerDown(ev: PointerEvent): void {
    if (!this.enabled) return;
    this.downX = ev.clientX;
    this.downY = ev.clientY;
    this.prevX = ev.clientX;
    this.prevY = ev.clientY;
    this.maxExcursion = 0;

    if (ev.button === 0 && ev.altKey && this.enableZoom) {
      this.dragMode = "dolly";
      this.activePointerId = ev.pointerId;
      this.resolvePivot(ev.clientX, ev.clientY);
      this.emit("start");
      return;
    }
    if (ev.button === 0 && ev.shiftKey && this.enablePan) {
      this.dragMode = "pan";
      this.activePointerId = ev.pointerId;
      this.emit("start");
      return;
    }
    if (ev.button === 0 && this.enableRotate) {
      this.dragMode = "rotate";
      this.activePointerId = ev.pointerId;
      this.resolvePivot(ev.clientX, ev.clientY);
      this.emit("start");
      return;
    }
    if (ev.button === 1 && this.enablePan) {
      this.dragMode = "pan";
      this.activePointerId = ev.pointerId;
      this.emit("start");
      return;
    }
    if (ev.button === 2 && this.enableZoom) {
      this.dragMode = "dolly";
      this.activePointerId = ev.pointerId;
      this.resolvePivot(ev.clientX, ev.clientY);
      this.emit("start");
    }
  }

  private applyPan(dx: number, dy: number): void {
    const h = Math.max(1, this.domElement.clientHeight);
    let worldPerPx: number;
    if ((this.object as THREE.PerspectiveCamera).isPerspectiveCamera) {
      const pCam = this.object as THREE.PerspectiveCamera;
      const dist = Math.max(1e-4, pCam.position.distanceTo(this.target));
      worldPerPx = (2 * dist * Math.tan(THREE.MathUtils.degToRad(pCam.fov * 0.5))) / h;
    } else {
      const oCam = this.object as THREE.OrthographicCamera;
      worldPerPx = (oCam.top - oCam.bottom) / (Math.max(1e-5, oCam.zoom) * h);
    }
    this.object.updateMatrixWorld();
    this.tmpRight.setFromMatrixColumn(this.object.matrixWorld, 0).normalize();
    this.tmpUp.setFromMatrixColumn(this.object.matrixWorld, 1).normalize();
    this.tmpPan.set(0, 0, 0);
    this.tmpPan.addScaledVector(this.tmpRight, -dx * worldPerPx);
    this.tmpPan.addScaledVector(this.tmpUp, dy * worldPerPx);
    this.object.position.add(this.tmpPan);
    this.target.add(this.tmpPan);
    this.object.updateMatrixWorld();
  }

  private applyZoomAroundAnchor(factor: number, anchor: THREE.Vector3): void {
    const clampedFactor = Math.max(0.65, Math.min(1.5, factor));
    if ((this.object as THREE.PerspectiveCamera).isPerspectiveCamera) {
      this.tmpOffset.copy(this.object.position).sub(anchor);
      const len = this.tmpOffset.length();
      if (len <= 1e-12) return;
      const nextLen = Math.max(this.minDistance, Math.min(this.maxDistance, len * clampedFactor));
      const ratio = nextLen / len;
      this.tmpScaleVec.copy(anchor).addScaledVector(this.tmpOffset, ratio);
      this.object.position.copy(this.tmpScaleVec);
      // Scale target relative to anchor so view orientation never shifts during zoom-to-cursor.
      this.tmpTargetOffset.copy(this.target).sub(anchor);
      this.target.copy(anchor).addScaledVector(this.tmpTargetOffset, ratio);
    } else {
      const oCam = this.object as THREE.OrthographicCamera;
      const prevZoom = Math.max(1e-5, oCam.zoom);
      const nextZoom = Math.max(0.01, Math.min(500, prevZoom / clampedFactor));
      const ratio = prevZoom / nextZoom;
      oCam.zoom = nextZoom;
      oCam.updateProjectionMatrix();
      // Translate along screen-plane offset only so camera-to-target distance stays invariant.
      oCam.updateMatrixWorld();
      this.tmpRight.setFromMatrixColumn(oCam.matrixWorld, 0).normalize();
      this.tmpUp.setFromMatrixColumn(oCam.matrixWorld, 1).normalize();
      this.tmpOffset.copy(anchor).sub(this.target);
      const dRight = this.tmpOffset.dot(this.tmpRight);
      const dUp = this.tmpOffset.dot(this.tmpUp);
      this.tmpPan.set(0, 0, 0);
      this.tmpPan.addScaledVector(this.tmpRight, (1 - ratio) * dRight);
      this.tmpPan.addScaledVector(this.tmpUp, (1 - ratio) * dUp);
      oCam.position.add(this.tmpPan);
      this.target.add(this.tmpPan);
    }
    this.object.updateMatrixWorld();
  }

  private onPointerMove(ev: PointerEvent): void {
    if (this.dragMode === "none") return;
    if (!this.enabled) {
      this.endDrag();
      return;
    }
    if (this.activePointerId !== null && ev.pointerId !== this.activePointerId) return;

    const exc = Math.hypot(ev.clientX - this.downX, ev.clientY - this.downY);
    if (exc > this.maxExcursion) this.maxExcursion = exc;

    const dx = ev.clientX - this.prevX;
    const dy = ev.clientY - this.prevY;
    this.prevX = ev.clientX;
    this.prevY = ev.clientY;
    if (dx === 0 && dy === 0) return;

    if (this.dragMode === "rotate") {
      if (!this.enableRotate) {
        this.endDrag();
        return;
      }
      const h = Math.max(1, this.domElement.clientHeight);
      const angleScale = (2 * Math.PI * this.rotateSpeed) / h;
      this.object.updateMatrixWorld();
      this.tmpRight.setFromMatrixColumn(this.object.matrixWorld, 0).normalize();
      this.tmpUp.setFromMatrixColumn(this.object.matrixWorld, 1).normalize();

      this.tmpQuatYaw.setFromAxisAngle(this.tmpUp, -dx * angleScale);
      this.tmpQuatPitch.setFromAxisAngle(this.tmpRight, -dy * angleScale);
      this.tmpQuat.multiplyQuaternions(this.tmpQuatYaw, this.tmpQuatPitch);

      this.tmpOffset.copy(this.object.position).sub(this.activePivot).applyQuaternion(this.tmpQuat);
      this.object.position.copy(this.activePivot).add(this.tmpOffset);
      this.tmpTargetOffset.copy(this.target).sub(this.activePivot).applyQuaternion(this.tmpQuat);
      this.target.copy(this.activePivot).add(this.tmpTargetOffset);

      this.object.up.applyQuaternion(this.tmpQuat);
      this.tmpViewDir.copy(this.object.position).sub(this.target);
      if (this.tmpViewDir.lengthSq() > 1e-12) {
        this.tmpViewDir.normalize();
        const upDot = this.object.up.dot(this.tmpViewDir);
        this.object.up.addScaledVector(this.tmpViewDir, -upDot);
      }
      if (this.object.up.lengthSq() < 1e-12) {
        this.object.up.copy(this.tmpUp);
      } else {
        this.object.up.normalize();
      }
      this.object.lookAt(this.target);
      this.object.updateMatrixWorld();
      this.emit("change");
      return;
    }

    if (this.dragMode === "pan") {
      this.applyPan(dx, dy);
      this.emit("change");
      return;
    }

    if (this.dragMode === "dolly") {
      if (this.maxExcursion < 4) return;
      const factor = Math.exp(dy * 0.008 * this.zoomSpeed);
      this.applyZoomAroundAnchor(factor, this.activePivot);
      this.emit("change");
    }
  }

  private onPointerUp(ev: PointerEvent): void {
    if (this.dragMode === "none") return;
    if (this.activePointerId !== null && ev.pointerId !== this.activePointerId) return;
    this.endDrag();
  }

  private endDrag(): void {
    if (this.dragMode === "none") return;
    this.dragMode = "none";
    this.activePointerId = null;
    this.emit("end");
  }

  private applyWheelZoom(
    dy: number,
    clientX: number,
    clientY: number,
    isPinch: boolean
  ): void {
    if (!this.enableZoom) return;
    const now = performance.now();
    const moved = Math.hypot(clientX - this.zoomAnchorClientX, clientY - this.zoomAnchorClientY);
    if (!this.zoomAnchor || moved > 4 || now - this.zoomAnchorTime > 350) {
      const picked = this.pickPivot?.(clientX, clientY);
      this.zoomAnchor = picked ? picked.clone() : this.target.clone();
      this.zoomAnchorClientX = clientX;
      this.zoomAnchorClientY = clientY;
    }
    this.zoomAnchorTime = now;
    const factor = Math.exp(dy * (isPinch ? 0.008 : 0.0018) * this.zoomSpeed);
    this.applyZoomAroundAnchor(factor, this.zoomAnchor);
  }

  private scheduleWheelEnd(): void {
    if (this.wheelEndTimer !== null) window.clearTimeout(this.wheelEndTimer);
    this.wheelEndTimer = window.setTimeout(() => {
      this.wheelEndTimer = null;
      this.emit("end");
    }, 150);
  }

  private onWheel(ev: WheelEvent): void {
    if (!this.enabled) return;
    ev.preventDefault();
    if (!Number.isFinite(ev.deltaY)) return;
    const h = Math.max(1, this.domElement.clientHeight);
    const scale = ev.deltaMode === 1 ? 16 : ev.deltaMode === 2 ? Math.max(100, h) : 1;
    const dx = Math.max(-240, Math.min(240, (ev.deltaX || 0) * scale));
    const dy = Math.max(-240, Math.min(240, ev.deltaY * scale));
    if (Math.abs(dx) < 1e-6 && Math.abs(dy) < 1e-6) return;

    const isPinch = ev.ctrlKey;
    const action = this.wheelTracker.classify(
      {
        ctrlKey: isPinch,
        deltaY: ev.deltaY,
        timeStamp: performance.now()
      },
      this.navInputMode
    );
    if (action === "ignore") return;

    this.emit("start");
    if (action === "pan" && this.enablePan) {
      this.applyPan(-dx * 0.9, -dy * 0.9);
    } else if (action === "zoom" && this.enableZoom) {
      this.applyWheelZoom(dy, ev.clientX, ev.clientY, isPinch);
    }
    this.emit("change");
    this.scheduleWheelEnd();
  }
}
