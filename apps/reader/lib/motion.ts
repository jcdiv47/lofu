import { LayoutAnimation, reduceMotion } from "nsh";

/** Durations, in milliseconds. */
export const motion = {
  fast: 180,
  base: 240,
} as const;

/**
 * The app's curves, as cubic Béziers: `out` for what enters, leaves or
 * answers a press (it starts at speed, so the eye sees it begin at once);
 * `inOut` for what moves from one place on screen to another. The built-in
 * `ease-out` and `ease-in-out` are too soft to read as either.
 */
export const curve = {
  out: [0.23, 1, 0.32, 1],
  inOut: [0.77, 0, 0.175, 1],
} as const;
/** `curve` as CSS, for `transitionTimingFunction` and `ease-[…]` classes. */
export const css = (c: readonly number[]) => `cubic-bezier(${c.join(",")})`;

/**
 * Animates the next update's layout. Call it just before a change that takes
 * a bookmark out of the list in view (deleted, restored, moved elsewhere).
 * The rows below glide up into the gap, and the row that leaves fades out a
 * little faster than they move, so the gap opens before they arrive. With
 * reduced motion the rows jump.
 */
export function glideNext() {
  if (reduceMotion()) return;
  LayoutAnimation.configureNext({
    duration: motion.base,
    update: { type: "bezier", bezier: [...curve.inOut] },
    delete: { type: "bezier", bezier: [...curve.out], property: "opacity", duration: motion.fast },
  });
}
