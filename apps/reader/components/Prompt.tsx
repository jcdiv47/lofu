import { TextPrompt } from "lofu/native";
import { batch, platform, signal, untracked } from "nsh";
import {
  Button,
  Dialog,
  DialogClose,
  DialogContent,
  DialogDescription,
  DialogFooter,
  DialogHeader,
  DialogTitle,
  Field,
  FieldError,
  Input,
} from "nsh-ui";
import { feel } from "../lib/haptics";
import { look } from "../lib/look";

/**
 * Asks for a line of text (a new name). On iOS, the system's alert with a
 * text field (`src/prompt.rs`, Liquid Glass on iOS 26); elsewhere a small
 * dialog. `run` does the work and may throw: its message shows in the dialog,
 * which stays open (the alert opens again with it); resolves with whether it
 * was done.
 */
interface Ask {
  title: string;
  /** What to know before confirming (a rename that merges), under the title. */
  message?: string;
  value: string;
  placeholder: string;
  confirm: string;
  run: (text: string) => Promise<void>;
  done: (ok: boolean) => void;
}

/** What the dialog asks; it stays until the dialog's exit is over. */
const asking = signal<Ask | null>(null);
/** Whether a prompt is open. */
export const prompting = signal(false);

const close = (ok: boolean) => {
  prompting.set(false);
  untracked(asking)?.done(ok);
};

/** The system's alert asks, rather than the app's dialog. */
export const systemPrompt = TextPrompt.available();

export function promptText(opts: Omit<Ask, "done">): Promise<boolean> {
  if (systemPrompt) return askSystem(opts);
  if (prompting()) close(false);
  return new Promise((done) =>
    batch(() => {
      asking.set({ ...opts, done });
      prompting.set(true);
    }),
  );
}

/** The system's alert, asked again with the error until `run` succeeds or it's cancelled. */
async function askSystem(opts: Omit<Ask, "done">): Promise<boolean> {
  let message = opts.message ?? "";
  let value = opts.value;
  for (;;) {
    const answer = JSON.parse(
      await TextPrompt.ask(
        opts.title,
        message,
        value,
        opts.placeholder,
        opts.confirm,
        look().stamp,
      ),
    ) as { text: string } | null;
    const text = answer?.text.trim();
    if (!answer || !text) return false;
    try {
      await opts.run(text);
      return true;
    } catch (e) {
      feel.failed();
      message = (e as Error).message;
      value = answer.text;
    }
  }
}

/** Mounted once, over everything else (`App.tsx`). */
export function PromptHost() {
  return (
    <Dialog
      open={prompting()}
      onOpenChange={(e) => {
        if (!e.open) close(false);
      }}
      onClose={() => {
        if (!untracked(prompting)) asking.set(null);
      }}
    >
      {/* Android: near the top, clear of the keyboard. */}
      <DialogContent
        testID="prompt-card"
        placement={platform.os === "android" ? "top" : "center"}
        closeButton={false}
        class="max-w-sm"
      >
        <If when={asking()}>{(a) => <PromptForm ask={a()} />}</If>
      </DialogContent>
    </Dialog>
  );
}

/** The title, what to know, the field, then Cancel and what confirms. */
function PromptForm(props: { ask: Ask }) {
  const text = signal(props.ask.value);
  const busy = signal(false);
  const error = signal("");
  const submit = async () => {
    if (!text().trim() || busy()) return;
    batch(() => {
      busy.set(true);
      error.set("");
    });
    try {
      await props.ask.run(text().trim());
      close(true);
    } catch (e) {
      feel.failed();
      batch(() => {
        error.set((e as Error).message);
        busy.set(false);
      });
    }
  };
  return (
    <>
      <DialogHeader>
        <DialogTitle class="leading-snug">{props.ask.title}</DialogTitle>
        <If when={props.ask.message}>
          <DialogDescription>{props.ask.message}</DialogDescription>
        </If>
      </DialogHeader>
      <Field invalid={!!error()}>
        <Input
          testID="prompt-text"
          accessibilityLabel={props.ask.placeholder}
          value={text()}
          placeholder={props.ask.placeholder}
          autoFocus
          autoCorrect={false}
          returnKeyType="done"
          submitBehavior="submit"
          onChange={({ value }) =>
            batch(() => {
              text.set(value);
              error.set("");
            })
          }
          onSubmit={() => void submit()}
        />
        <FieldError>{error() || null}</FieldError>
      </Field>
      <DialogFooter>
        <DialogClose>Cancel</DialogClose>
        <Button
          testID="prompt-confirm"
          loading={busy()}
          disabled={!text().trim()}
          onPress={() => void submit()}
        >
          {busy() ? "Saving…" : props.ask.confirm}
        </Button>
      </DialogFooter>
    </>
  );
}
