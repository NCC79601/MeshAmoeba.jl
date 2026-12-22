import * as THREE from "three";

export type TrackballEventType = "start" | "change" | "end";
type TrackballListener = () => void;

/**
 * Pure Three.js quaternion free-orbit controller.
 * Rotates incrementally around the camera's local up (yaw) and right (pitch) axes using
 * quaternions — delivering natural orbit feel with zero spurious screen-plane roll, no
 * Euler gimbal lock, and unrestricted 360-degree pitch over the vertical poles.
 */
export class CadTrackballControls {
  object: THREE.Camera;
  readonly domElement: HTMLElement;
  readonly target = new THREE.Vector3();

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
    RIGHT: THREE.MOUSE.PAN
  };

  private readonly listeners: Record<TrackballEventType, Set<TrackballListener>> = {
    start: new Set(),
    change: new Set(),
    end: new Set()
  };

  private dragMode: "none" | "rotate" | "pan" = "none";
  private prevX = 0;
  private prevY = 0;
  private activePointerId: number | null = null;
  private wheelEndTimer: number | null = null;

  private readonly tmpOffset = new THREE.Vector3();
  private readonly tmpViewDir = new THREE.Vector3();
  private readonly tmpQuatYaw = new THREE.Quaternion();
  private readonly tmpQuatPitch = new THREE.Quaternion();
  private readonly tmpQuat = new THREE.Quaternion();
  private readonly tmpRight = new THREE.Vector3();
  private readonly tmpUp = new THREE.Vector3();
  private readonly tmpPan = new THREE.Vector3();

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

  private onPointerDown(ev: PointerEvent): void {
    if (!this.enabled) return;
    if (ev.button === 0 && this.enableRotate && !ev.shiftKey) {
      this.dragMode = "rotate";
      this.activePointerId = ev.pointerId;
      this.prevX = ev.clientX;
      this.prevY = ev.clientY;
      this.emit("start");
      return;
    }
    if ((ev.button === 1 || ev.button === 2 || (ev.button === 0 && ev.shiftKey && this.enableRotate)) && this.enablePan) {
      this.dragMode = "pan";
      this.activePointerId = ev.pointerId;
      this.prevX = ev.clientX;
      this.prevY = ev.clientY;
      this.emit("start");
    }
  }

  private onPointerMove(ev: PointerEvent): void {
    if (this.dragMode === "none") return;
    if (!this.enabled) {
      this.endDrag();
      return;
    }
    if (this.activePointerId !== null && ev.pointerId !== this.activePointerId) return;

    if (this.dragMode === "rotate") {
      if (!this.enableRotate) {
        this.endDrag();
        return;
      }
      const dx = ev.clientX - this.prevX;
      const dy = ev.clientY - this.prevY;
      this.prevX = ev.clientX;
      this.prevY = ev.clientY;
      if (dx === 0 && dy === 0) return;

      const h = Math.max(1, this.domElement.clientHeight);
      const angleScale = (2 * Math.PI * this.rotateSpeed) / h;
      this.object.updateMatrixWorld();
      this.tmpRight.setFromMatrixColumn(this.object.matrixWorld, 0).normalize();
      this.tmpUp.setFromMatrixColumn(this.object.matrixWorld, 1).normalize();

      this.tmpQuatYaw.setFromAxisAngle(this.tmpUp, -dx * angleScale);
      this.tmpQuatPitch.setFromAxisAngle(this.tmpRight, -dy * angleScale);
      this.tmpQuat.multiplyQuaternions(this.tmpQuatYaw, this.tmpQuatPitch);

      this.tmpOffset.copy(this.object.position).sub(this.target).applyQuaternion(this.tmpQuat);
      this.object.position.copy(this.target).add(this.tmpOffset);

      this.object.up.applyQuaternion(this.tmpQuat);
      if (this.tmpOffset.lengthSq() > 1e-12) {
        this.tmpViewDir.copy(this.tmpOffset).normalize();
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
      const dx = ev.clientX - this.prevX;
      const dy = ev.clientY - this.prevY;
      this.prevX = ev.clientX;
      this.prevY = ev.clientY;
      if (dx === 0 && dy === 0) return;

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

  private onWheel(ev: WheelEvent): void {
    if (!this.enabled || !this.enableZoom) return;
    ev.preventDefault();
    if (!Number.isFinite(ev.deltaY)) return;
    const h = Math.max(1, this.domElement.clientHeight);
    const scale = ev.deltaMode === 1 ? 16 : ev.deltaMode === 2 ? Math.max(100, h) : 1;
    const dy = Math.max(-240, Math.min(240, ev.deltaY * scale));
    if (Math.abs(dy) < 1e-6) return;

    const factor = Math.max(0.7, Math.min(1.4, Math.exp(dy * 0.0018 * this.zoomSpeed)));
    this.emit("start");
    if ((this.object as THREE.PerspectiveCamera).isPerspectiveCamera) {
      this.tmpOffset.copy(this.object.position).sub(this.target);
      const len = this.tmpOffset.length();
      if (len <= 1e-12) return;
      const nextLen = Math.max(this.minDistance, Math.min(this.maxDistance, len * factor));
      this.tmpOffset.setLength(nextLen);
      this.object.position.copy(this.target).add(this.tmpOffset);
    } else {
      const oCam = this.object as THREE.OrthographicCamera;
      oCam.zoom = Math.max(0.01, Math.min(500, oCam.zoom / factor));
      oCam.updateProjectionMatrix();
    }
    this.object.updateMatrixWorld();
    this.emit("change");

    if (this.wheelEndTimer !== null) window.clearTimeout(this.wheelEndTimer);
    this.wheelEndTimer = window.setTimeout(() => {
      this.wheelEndTimer = null;
      this.emit("end");
    }, 150);
  }
}
