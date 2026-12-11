import { Clipboard, platform, signal, Text, View } from "nsh";
import { Button, Input } from "nsh/base";
import { extractUrl, isRedirectLink } from "../../../packages/shared/src/links";
import type { Bookmark } from "../lib/api";
import { feel } from "../lib/haptics";
import {
  addBookmark,
  collectionName,
  inTrash,
  type Source,
  savedFor,
  sourceTitle,
} from "../lib/store";
import { SheetHeader } from "./Sheet";
import { ActionButton, ErrorText, fieldClass, focusRing, Icon } from "./ui";

/** Where saving adds something the source shows; the fixed views just save. */
const intoLabel = (s: Source) =>
  s.kind === "collection" || s.kind === "tag" || s.kind === "favorites" ? sourceTitle(s) : "";

/** Says where a link that's saved already is, rather than saving it twice. */
const alreadySaved = (b: Bookmark) => {
  const name = b.title.trim() || b.domain || b.url;
  const where = inTrash(b)
    ? " It's in the Trash."
    : b.collectionId && collectionName(b.collectionId)
      ? ` It's in ${collectionName(b.collectionId)}.`
      : "";
  return `Already saved as “${name}”.${where}`;
};

/**
 * Save a page by its address, or by text with one in it (what a share sheet
 * or a chat copies: the link is found in it). A small dialog on desktops, a
 * sheet on phones (`sheet`: its own header, with Cancel and Save). Saving
 * from a collection or tag puts the bookmark there; the server reads the
 * page afterwards, as it does for the extension and `lofu add`.
 */
export function AddBookmark(props: {
  source: Source;
  initialText?: string;
  onDone: (b: Bookmark) => void;
  onCancel?: () => void;
  /** A phone's sheet: the header holds Cancel and Save, and a Paste button sits under the field. */
  sheet?: boolean;
}) {
  const url = signal(props.initialText ?? "");
  const error = signal("");
  const busy = signal(false);

  // Start from a link on the clipboard. The web would ask for permission
  // first; iOS asks "Allow Paste?" when the app reads it, so check that it
  // holds text before reading.
  const fromClipboard = signal(false);
  if (platform.os !== "web" && !props.initialText) {
    void Clipboard.hasText()
      .then((has) => (has ? Clipboard.readText() : ""))
      .then((t) => {
        const u = extractUrl(t);
        if (u && !url()) {
          url.set(u);
          fromClipboard.set(true);
        }
      })
      .catch(() => {});
  }

  /** The link the field's text saves, when it holds more than the link (shared text). */
  const resolved = () => {
    const raw = url().trim();
    const u = extractUrl(raw);
    return u && u !== raw && u !== `https://${raw}` ? u : "";
  };

  /** What else is worth knowing about saving it. */
  const hint = () => {
    const u = extractUrl(url().trim());
    const parts: string[] = [];
    if (fromClipboard()) parts.push("From the clipboard.");
    if (u && isRedirectLink(u)) parts.push("A short link: the page it leads to is saved.");
    if (intoLabel(props.source)) parts.push(`Into ${intoLabel(props.source)}.`);
    return parts.join(" ");
  };

  const save = async () => {
    if (busy()) return;
    const u = extractUrl(url());
    if (!u) {
      feel.failed();
      error.set("No web address in that text.");
      return;
    }
    const saved = savedFor(u);
    if (saved) {
      feel.warn();
      error.set(alreadySaved(saved));
      return;
    }
    busy.set(true);
    error.set("");
    try {
      const { bookmark, existing } = await addBookmark(u, props.source);
      if (existing) {
        feel.warn();
        error.set(alreadySaved(bookmark));
      } else {
        feel.done();
        props.onDone(bookmark);
      }
    } catch (e) {
      feel.failed();
      error.set((e as Error).message);
    } finally {
      busy.set(false);
    }
  };

  const paste = async () => {
    const t = await Clipboard.readText().catch(() => "");
    if (!t) return;
    url.set(extractUrl(t) ?? t);
    error.set("");
    fromClipboard.set(false);
  };

  const field = (cls: string, height: number, fontSize: number) => (
    <Input
      testID="add-url"
      value={url()}
      placeholder="https://… or shared text"
      autoFocus
      autoCapitalize="none"
      autoCorrect={false}
      keyboardType="url"
      returnKeyType="done"
      multiline
      // Return saves; shared text with line breaks still pastes whole.
      submitBehavior="submit"
      onChange={({ value }) => {
        url.set(value);
        error.set("");
        fromClipboard.set(false);
      }}
      onSubmit={() => void save()}
      class={cls}
      style={{ height, fontSize }}
    />
  );

  /** The link found in shared text, under the field. */
  const link = (size: number) => (
    <If when={resolved()}>
      <View class="flex-row items-center gap-1.5">
        <Icon name="link" size={size} class="tint-ink-faint" />
        <Text testID="add-link" class="flex-1 truncate text-ink-soft" style={{ fontSize: size }}>
          {resolved()}
        </Text>
      </View>
    </If>
  );

  const notes = (size: number) => (
    <>
      <If when={hint()}>
        <Text
          testID="add-hint"
          class="text-ink-faint"
          style={{ fontSize: size, lineHeight: size + 5 }}
        >
          {hint()}
        </Text>
      </If>
      <If when={error()}>
        <ErrorText testID="add-error" text={error()} />
      </If>
    </>
  );

  if (props.sheet)
    return (
      <View class="flex-1 bg-paper">
        <SheetHeader
          title="Add Bookmark"
          onCancel={props.onCancel}
          confirm={{
            label: busy() ? "Saving…" : "Save",
            testID: "add-save",
            busy: busy(),
            disabled: !extractUrl(url().trim()) || busy(),
            onPress: () => void save(),
          }}
        />
        <View class="gap-3 px-4 pt-3">
          <View
            class="gap-3 rounded-[24px] bg-paper-deep px-5 pt-3 pb-3.5"
            style={{ borderCurve: "continuous" }}
          >
            {field("text-ink placeholder:text-ink-faint", 64, 17)}
            <View class="h-px bg-rule-soft" />
            <View class="flex-row">
              <Button
                testID="add-paste"
                accessibilityLabel="Paste"
                onPress={() => void paste()}
                class={`flex-row items-center gap-1.5 rounded-[9px] bg-stamp px-3 py-1.5 active:opacity-70 ${focusRing}`}
              >
                <Icon name="clipboard" size={14} class="tint-on-fill" />
                <Text class="text-on-fill" style={{ fontSize: 15, fontWeight: "500" }}>
                  Paste
                </Text>
              </Button>
            </View>
          </View>
          <View class="gap-1.5 px-5">
            {link(13)}
            {notes(13)}
          </View>
        </View>
      </View>
    );

  return (
    <View class="gap-3">
      <View class="gap-2">
        {field(`${fieldClass} py-2 focus:border-stamp`, 62, 13.5)}
        {link(12.5)}
        {notes(12.5)}
      </View>
      <View class="flex-row items-center justify-end gap-2">
        <If when={props.onCancel}>
          <ActionButton
            compact
            variant="cancel"
            label="Cancel"
            onPress={() => props.onCancel?.()}
          />
        </If>
        <ActionButton
          compact
          testID="add-save"
          busy={busy()}
          label={busy() ? "Saving…" : "Save"}
          onPress={() => void save()}
        />
      </View>
    </View>
  );
}
