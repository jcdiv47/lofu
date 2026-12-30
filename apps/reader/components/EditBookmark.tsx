import { Scroll, signal, View } from "nsh";
import {
  Button,
  DialogFooter,
  Field,
  FieldError,
  FieldGroup,
  FieldLabel,
  Input,
  Select,
  Switch,
  Textarea,
} from "nsh-ui";
import type { Bookmark } from "../lib/api";
import { feel } from "../lib/haptics";
import { sortedCollections } from "../lib/prefs";
import { bookmark as current, updateBookmark } from "../lib/store";
import { SheetHeader } from "./Sheet";
import { normalizeTag, TagField } from "./TagField";

/** No collection, in the list of places: a `Select`'s values are strings. */
const UNSORTED = "unsorted";
/** The places a bookmark can be: Unsorted, then the collections in the sidebar's order. */
const places = () => [
  { value: UNSORTED, title: "Unsorted" },
  ...sortedCollections().map((c) => ({ value: c.id, title: c.name })),
];

/**
 * A bookmark's title, tags, collection, favorite and note. A small dialog
 * on desktops, a sheet on phones (`sheet`: Cancel and Save in its header).
 * Saving changes only what changed.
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

  const form = () => (
    <FieldGroup>
      <Field>
        <FieldLabel>Title</FieldLabel>
        <Input
          testID="edit-title"
          accessibilityLabel="Title"
          value={title()}
          placeholder={b().url}
          returnKeyType="next"
          onChange={({ value }) => title.set(value)}
        />
      </Field>
      <Field>
        <FieldLabel>Tags</FieldLabel>
        <TagField testID="edit-tags" value={tags} query={tagQuery} onSubmit={() => void save()} />
      </Field>
      <Field orientation="horizontal">
        <FieldLabel>Collection</FieldLabel>
        <Select
          triggerTestID="edit-collection"
          accessibilityLabel="Collection"
          items={places()}
          value={collection() ?? UNSORTED}
          onChange={({ value }) => collection.set(value === UNSORTED ? null : value)}
          // A long name stops at the list's width, rather than running across the window.
          cover={false}
          align="end"
          contentStyle={{ maxWidth: 320 }}
          class="ml-auto max-w-60"
        />
      </Field>
      <Field orientation="horizontal">
        <FieldLabel>Favorite</FieldLabel>
        <Switch
          testID="edit-favorite"
          accessibilityLabel="Favorite"
          checked={favorite()}
          onChange={({ checked }) => favorite.set(checked)}
          class="ml-auto"
        />
      </Field>
      <Field>
        <FieldLabel>Note</FieldLabel>
        <Textarea
          testID="edit-note"
          accessibilityLabel="Note"
          value={note()}
          placeholder="Why you saved it, what to look for…"
          onChange={({ value }) => note.set(value)}
          class="min-h-22"
        />
      </Field>
      <FieldError testID="edit-error">{error() || null}</FieldError>
    </FieldGroup>
  );

  if (props.sheet)
    return (
      <View class="flex-1">
        <SheetHeader
          title="Edit Bookmark"
          onCancel={props.onCancel}
          confirm={{
            label: busy() ? "Saving…" : "Save",
            testID: "edit-save",
            busy: busy(),
            onPress: () => void save(),
          }}
        />
        <Scroll
          class="flex-1"
          keyboardDismissMode="on-drag"
          keyboardShouldPersistTaps="handled"
          contentClass="px-4 pt-2 pb-10"
        >
          {form()}
        </Scroll>
      </View>
    );

  return (
    <>
      {/* Taller than a short window: the fields scroll. The margin leaves the focus rings room. */}
      <Scroll class="-mx-1 flex-auto" contentClass="p-1" keyboardShouldPersistTaps="handled">
        {form()}
      </Scroll>
      <DialogFooter>
        <If when={props.onCancel}>
          <Button variant="outline" onPress={() => props.onCancel?.()}>
            Cancel
          </Button>
        </If>
        <Button testID="edit-save" loading={busy()} onPress={() => void save()}>
          {busy() ? "Saving…" : "Save"}
        </Button>
      </DialogFooter>
    </>
  );
}
