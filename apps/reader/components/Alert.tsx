import { batch, platform, Scroll, signal, untracked } from "nsh";
import { AlertDialog as SystemAlert } from "nsh/base";
import {
  AlertDialog,
  AlertDialogAction,
  AlertDialogCancel,
  AlertDialogContent,
  AlertDialogDescription,
  AlertDialogFooter,
  AlertDialogHeader,
  AlertDialogTitle,
  Button,
  Dialog,
  DialogContent,
  DialogHeader,
  DialogTitle,
} from "nsh-ui";

/*
 * Questions the app asks from anywhere: a confirmation, what went wrong, or
 * one of a list. The platforms' own alerts and action sheets ask where there
 * are any; the web has none, so the app draws them there (`AlertHost`).
 */

type Action = { id: string; label: string; role?: "destructive" | "cancel" };
interface Question {
  title: string;
  description?: string;
  actions: Action[];
}
/** The id of the action chosen; null when it was dismissed. */
type Answer = { action: string | null };

const asking = signal<(Question & { list: boolean; done: (action: string | null) => void }) | null>(
  null,
);
const open = signal(false);

const answer = (action: string | null) => {
  const a = untracked(asking);
  open.set(false);
  a?.done(action);
};

const ask = (q: Question, list: boolean) =>
  new Promise<Answer>((resolve) => {
    // One at a time: another question answers the one it takes the place of.
    if (untracked(open)) answer(null);
    batch(() => {
      asking.set({ ...q, list, done: (action) => resolve({ action }) });
      open.set(true);
    });
  });

/** Asks a question that must be answered, or says what went wrong. */
export async function showAlert(q: Question): Promise<Answer> {
  if (platform.os === "web") return ask(q, false);
  const { action } = await SystemAlert.show(q);
  return { action: action ?? null };
}

/** Asks for one of `actions`, with a Cancel. Resolves with its id, or null. */
export async function chooseAction(title: string, actions: Action[]): Promise<string | null> {
  if (platform.os === "web") return (await ask({ title, actions }, true)).action;
  const { action } = await SystemAlert.show({
    title,
    presentation: "actionSheet",
    closeOnBackdropPress: true,
    closeOnEscape: true,
    actions: [...actions, { id: "cancel", label: "Cancel", role: "cancel" }],
  });
  return action == null || action === "cancel" ? null : action;
}

/** Mounted once, over everything else (`App.tsx`). */
export function AlertHost() {
  const cancel = () => asking()?.actions.find((a) => a.role === "cancel");
  const choices = () => asking()?.actions.filter((a) => a.role !== "cancel") ?? [];
  return (
    <>
      <AlertDialog
        open={open() && !asking()?.list}
        onOpenChange={(e) => {
          // A choice answers for itself, in its `onPress`.
          if (!e.open && e.reason !== "select") answer(null);
        }}
      >
        <AlertDialogContent class="max-w-sm" testID="alert">
          <AlertDialogHeader>
            <AlertDialogTitle class="leading-snug">{asking()?.title}</AlertDialogTitle>
            <AlertDialogDescription>{asking()?.description}</AlertDialogDescription>
          </AlertDialogHeader>
          <AlertDialogFooter>
            <If when={cancel()}>{(c) => <AlertDialogCancel>{c().label}</AlertDialogCancel>}</If>
            <Each of={choices()} key={(a) => a.id}>
              {(a) => (
                <AlertDialogAction
                  variant={a().role === "destructive" ? "destructive" : "default"}
                  onPress={() => answer(a().id)}
                >
                  {a().label}
                </AlertDialogAction>
              )}
            </Each>
          </AlertDialogFooter>
        </AlertDialogContent>
      </AlertDialog>
      <Dialog
        open={open() && !!asking()?.list}
        onOpenChange={(e) => {
          if (!e.open) answer(null);
        }}
      >
        <DialogContent class="max-w-sm" testID="choices">
          <DialogHeader>
            <DialogTitle class="leading-snug">{asking()?.title}</DialogTitle>
          </DialogHeader>
          <Scroll class="flex-auto" contentClass="gap-1">
            <Each of={choices()} key={(a) => a.id}>
              {(a) => (
                <Button
                  variant="ghost"
                  class="w-full justify-start rounded-lg"
                  labelClass={a().role === "destructive" ? "truncate text-destructive" : "truncate"}
                  onPress={() => answer(a().id)}
                >
                  {a().label}
                </Button>
              )}
            </Each>
          </Scroll>
        </DialogContent>
      </Dialog>
    </>
  );
}
