import { signal } from "nsh";
import { showAlert } from "../components/Alert";
import { clearSettings } from "./api";
import { flush, outbox, reset } from "./store";

/**
 * What the app shows: nothing while the login loads, the Connect page
 * without one (first launch, after Sign Out), the library with one.
 */
export const screen = signal<"settings" | "app" | null>(null);

/**
 * Signs out: asks first (warning of changes that never reached the server),
 * then forgets the login and everything kept for it on the device (the
 * library, the outbox, the articles kept for offline reading) and goes back
 * to Connect. Resolves with whether it signed out.
 */
export async function signOut(): Promise<boolean> {
  // What's waiting goes first if it can, so nothing is lost needlessly.
  if (outbox().length) await flush().catch(() => {});
  const waiting = outbox().length;
  const { action } = await showAlert({
    title: "Sign out of lofu?",
    description: waiting
      ? `${waiting} change${waiting === 1 ? " hasn't" : "s haven't"} reached the server yet and will be lost. Your library stays on the server.`
      : "Your library stays on the server. What this device keeps for offline reading is removed.",
    actions: [
      { id: "sign-out", label: "Sign Out", role: "destructive" },
      { id: "cancel", label: "Cancel", role: "cancel" },
    ],
  });
  if (action !== "sign-out") return false;
  await reset();
  await clearSettings();
  screen.set("settings");
  return true;
}
