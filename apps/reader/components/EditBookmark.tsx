import {
  type JSX,
  type PressEvent,
  Scroll,
  type Signal,
  signal,
  Text,
  View,
  type ViewRef,
} from "nsh";
import { AlertDialog, Button, Input, Switch } from "nsh/base";
import { isAvailable as desktopMenus, Menu } from "nsh/desktop";
import { systemMenu, systemMenus } from "../lib/actions";
import type { Bookmark } from "../lib/api";
import { feel } from "../lib/haptics";
import { fonts } from "../lib/look";
import { css, curve } from "../lib/motion";
import { sortedCollections } from "../lib/prefs";
import { bookmark as current, updateBookmark } from "../lib/store";
import { SheetHeader } from "./Sheet";
import { normalizeTag, TagField } from "./TagField";
import { ActionButton, ErrorText, fieldClass, focusRing, Icon } from "./ui";

/** The places a bookmark can be: Unsorted, then the collections in the sidebar's order. */
const places = () => [
  { id: null as string | null, label: "Unsorted" },
  ...sortedCollections().map((c) => ({ id: c.id as string | null, label: c.name })),
];
const placeName = (id: string | null) => places().find((p) => p.id === id)?.label ?? "Unsorted";

/**
 * Asks which collection: the system's menu from the control (the Mac, iOS),
 * an action sheet elsewhere. Resolves with the id chosen (null: Unsorted),
 * or undefined when nothing was.
 */
async function chooseCollection(
  now: string | null,
  at?: { x: number; y: number },
): Promise<string | null | undefined> {
  const list = places();
  if (desktopMenus) {
    let chosen: string | null | undefined;
    await Menu.popup(
      list.map((p) => ({
        label: p.label,
        checked: p.id === now,
        onSelect: () => {
          chosen = p.id;
        },
      })),
      at,
    );
    return chosen;
  }
  if (systemMenus) {
    const id = await systemMenu(
      "Collection",
      list.map((p) => ({ id: p.id ?? "", title: p.label, checked: p.id === now })),
      at,
    );
    return id === null ? undefined : id || null;
  }
  const { action } = await AlertDialog.show({
    title: "Collection",
    presentation: "actionSheet",
    closeOnBackdropPress: true,
    actions: [
      ...list.map((p) => ({ id: p.id ?? "", label: p.label })),
      { id: "cancel", label: "Cancel", role: "cancel" as const },
    ],
  });
  return action == null || action === "cancel" ? undefined : action || null;
}

/**
 * A bookmark's title, tags, collection, favorite and note. A small dialog
 * on desktops (labels to the left of the fields), a sheet on phones
 * (`sheet`: grouped cards, Cancel and Save in its header). Saving changes
 * only what changed.
 */
export function EditBookmark(props: {
  b: Bookmark;
  onDone: () => void;
  onCancel?: () => void;
  sheet?: boolean;
}) {
  const b = () => current(props.b.id) ?? props.b;
  const title = signal(b().title);
  const tags = signal([...b().tags]);
  /** A tag typed but not yet added: saving adds it. */
  const tagQuery = signal("");
  const note = signal(b().note ?? "");
  /** Where it is: a trashed bookmark is nowhere, until moved (out of the Trash). */
  const collection = signal<string | null>(b().collectionId);
  const favorite = signal(b().favorite);
  const error = signal("");
  const busy = signal(false);

  const save = async () => {
    if (busy()) return;
    const patch: Parameters<typeof updateBookmark>[1] = {};
    const t = title().trim();
    if (t && t !== b().title) patch.title = t;
    const typed = normalizeTag(tagQuery());
    const tg = typed && !tags().includes(typed) ? [...tags(), typed] : tags();
    if (tg.join("\n") !== b().tags.join("\n")) patch.tags = tg;
    const n = note().trim();
    if (n !== (b().note ?? "").trim()) patch.note = n || null;
    if (collection() !== b().collectionId) {
      patch.collectionId = collection();
      // Moved somewhere: out of the Trash too, as Move to does.
      if (b().trashed) patch.trashed = false;
    }
    if (favorite() !== b().favorite) patch.favorite = favorite();
    if (!Object.keys(patch).length) {
      props.onDone();
      return;
    }
    busy.set(true);
    error.set("");
    try {
      await updateBookmark(b().id, patch);
      props.onDone();
    } catch (e) {
      feel.failed();
      error.set((e as Error).message);
    } finally {
      busy.set(false);
    }
  };

  const pickCollection = async (at?: { x: number; y: number }) => {
    const id = await chooseCollection(collection(), at);
    if (id !== undefined) collection.set(id);
  };

  const titleField = (cls: string, height: number, size: number, serif = false) => (
    <Input
      testID="edit-title"
      value={title()}
      placeholder={b().url}
      returnKeyType="next"
      onChange={({ value }) => title.set(value)}
      class={cls}
      style={{ height, fontSize: size, fontFamily: serif ? fonts.serif : undefined }}
    />
  );
  const noteField = (cls: string, height: number, size: number) => (
    <Input
      testID="edit-note"
      value={note()}
      placeholder="Why you saved it, what to look for…"
      multiline
      onChange={({ value }) => note.set(value)}
      class={cls}
      style={{ height, fontSize: size }}
    />
  );

  if (props.sheet) return phone();
  return desktop();

  function phone() {
    const label = (text: string) => (
      <Text class="pl-5 text-ink-faint" style={{ fontSize: 15, fontWeight: "600" }}>
        {text}
      </Text>
    );
    const card = (children: JSX.Element) => (
      <View
        class="overflow-hidden rounded-[24px] bg-card px-5"
        style={{ borderCurve: "continuous" }}
      >
        {children}
      </View>
    );
    return (
      <View class="flex-1 bg-paper">
        <SheetHeader
          title="Edit Bookmark"
          onCancel={props.onCancel}
          confirm={{
            label: busy() ? "Saving…" : "Save",
            testID: "edit-save",
            busy: busy(),
            disabled: busy(),
            onPress: () => void save(),
          }}
        />
        <Scroll
          class="flex-1"
          keyboardDismissMode="on-drag"
          keyboardShouldPersistTaps="handled"
          contentStyle={{ paddingHorizontal: 16, paddingBottom: 40 }}
        >
          <View class="gap-5 pt-2">
            <View class="gap-2">
              {label("Title")}
              {card(titleField("text-ink placeholder:text-ink-faint", 52, 17, true))}
            </View>
            <View class="gap-2">
              {label("Tags")}
              {card(
                <TagField
                  testID="edit-tags"
                  value={tags}
                  query={tagQuery}
                  rows
                  onSubmit={() => void save()}
                />,
              )}
            </View>
            {card(
              <>
                <View
                  role="button"
                  testID="edit-collection"
                  accessibilityLabel={`Collection: ${placeName(collection())}`}
                  onPress={(e?: PressEvent) => void pickCollection(e?.pagePosition)}
                  class={`flex-row items-center gap-1.5 active:opacity-60 ${focusRing}`}
                  style={{ minHeight: 53 }}
                >
                  <Text class="flex-1 text-ink" style={{ fontSize: 17 }}>
                    Collection
                  </Text>
                  <Text class="shrink truncate text-stamp" style={{ fontSize: 17 }}>
                    {placeName(collection())}
                  </Text>
                  <Icon name="upDown" size={12} class="tint-stamp" />
                </View>
                <View
                  class="flex-row items-center border-t border-rule-soft"
                  style={{ minHeight: 53 }}
                >
                  <Text class="flex-1 text-ink" style={{ fontSize: 17 }}>
                    Favorite
                  </Text>
                  <Toggle value={favorite} label="Favorite" size="large" />
                </View>
              </>,
            )}
            <View class="gap-2">
              {label("Note")}
              {card(noteField("py-3 text-ink placeholder:text-ink-faint", 92, 17))}
            </View>
            <If when={error()}>
              <View class="px-5">
                <ErrorText testID="edit-error" text={error()} />
              </View>
            </If>
          </View>
        </Scroll>
      </View>
    );
  }

  function desktop() {
    let popUp: ViewRef | undefined;
    /** A row of the form: its label right-aligned in a column of its own. */
    const row = (text: string, control: JSX.Element, top = false) => (
      <View class={`flex-row gap-2.5 ${top ? "items-start" : "items-center"}`}>
        <Text
          class="text-ink"
          style={{ width: 70, textAlign: "right", fontSize: 13, paddingTop: top ? 6 : 0 }}
        >
          {text}
        </Text>
        <View class="flex-1">{control}</View>
      </View>
    );
    const field = `${fieldClass} focus:border-stamp`;
    return (
      <View class="gap-3">
        {row("Title", titleField(`${field} px-2.5`, 28, 13))}
        {row(
          "Tags",
          <TagField
            testID="edit-tags"
            value={tags}
            query={tagQuery}
            onSubmit={() => void save()}
          />,
          true,
        )}
        {row(
          "Collection",
          <View class="flex-row">
            <Button
              ref={(r) => {
                popUp = r;
              }}
              testID="edit-collection"
              accessibilityLabel={`Collection: ${placeName(collection())}`}
              onPress={async () => {
                const m = await popUp?.measure();
                await pickCollection(
                  m
                    ? { x: m.pagePosition.x, y: m.pagePosition.y + m.bounds.size.height + 4 }
                    : undefined,
                );
              }}
              class={`flex-row items-center gap-1.5 rounded-[7px] border border-rule bg-card py-1 pr-1.5 pl-2.5 active:opacity-60 ${focusRing}`}
            >
              <Text class="text-ink" style={{ fontSize: 13 }}>
                {placeName(collection())}
              </Text>
              <Icon name="upDown" size={11} />
            </Button>
          </View>,
        )}
        {row(
          "",
          <View class="flex-row items-center gap-2">
            <Toggle value={favorite} label="Favorite" size="small" />
            <Text class="text-ink" style={{ fontSize: 13 }}>
              Favorite
            </Text>
          </View>,
        )}
        <View class="gap-1.5" style={{ paddingLeft: 80 }}>
          <Text class="text-ink" style={{ fontSize: 13 }}>
            Note
          </Text>
          {noteField(`${field} px-2.5 py-2`, 90, 13)}
        </View>
        <If when={error()}>
          <View style={{ paddingLeft: 80 }}>
            <ErrorText testID="edit-error" text={error()} />
          </View>
        </If>
        <View class="flex-row items-center justify-end gap-2 pt-1">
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
            testID="edit-save"
            busy={busy()}
            label={busy() ? "Saving…" : "Save"}
            onPress={() => void save()}
          />
        </View>
      </View>
    );
  }
}

/** The Favorite switch: a track that fills green when on, a white thumb that slides. */
function Toggle(props: { value: Signal<boolean>; label: string; size: "small" | "large" }) {
  const large = props.size === "large";
  return (
    <Switch
      testID="edit-favorite"
      accessibilityLabel={props.label}
      checked={props.value()}
      onChange={({ checked }) => props.value.set(checked)}
      trackClass={`rounded-full bg-field checked:bg-ok transition-colors duration-150 ${focusRing}`}
      trackStyle={{ width: large ? 51 : 32, height: large ? 31 : 18, padding: 2 }}
      thumbClass={`rounded-full bg-white transition-transform duration-150 ease-[${css(curve.out)}] ${
        large ? "checked:translate-x-5" : "checked:translate-x-3.5"
      }`}
      thumbStyle={{
        width: large ? 27 : 14,
        height: large ? 27 : 14,
        boxShadow: "0px 1px 3px rgb(0 0 0 / 0.2)",
      }}
    />
  );
}
