import { cleanup, computed, effect, keymap, Scroll, type Signal, signal, Text, View } from "nsh";
import { Badge, Button, Input, InputGroup, type InputRef } from "nsh-ui";
import { tags as allTags } from "../lib/store";
import { Icon } from "./ui";

/** What separates tags as they're typed or pasted (a tag may have spaces). */
const SEPARATOR = /[,，\n]/;

/** A tag as stored: trimmed and lowercased. */
export const normalizeTag = (t: string) => t.trim().toLowerCase();

type Pill = { key: string; name: string; label: string; count?: number; create?: boolean };

/** Pills shown before "+N more": about two lines in the dialog. */
const FOLDED = 12;

/**
 * Tags as chips with an input after them, and under it the tags in use as
 * pills, most used first, that a press adds. Typing narrows the pills (those
 * that start with what's typed first, then those that contain it) and offers
 * to create a new tag; Return or a comma adds it, Backspace in the empty
 * input takes the last chip off, and a chip's × removes it. The arrow keys
 * move through the pills. Return with nothing typed is `onSubmit`. A long
 * list folds after a dozen behind "+N more", and scrolls once unfolded.
 */
export function TagField(props: {
  value: Signal<string[]>;
  /** What hasn't been made a chip yet (the owner adds it when saving). */
  query: Signal<string>;
  onSubmit?: () => void;
  testID?: string;
  placeholder?: string;
}) {
  const focused = signal(false);
  const active = signal(-1);
  const unfolded = signal(false);
  let input: InputRef | undefined;

  const add = (names: string[]) => {
    const next = [...props.value()];
    for (const n of names.map(normalizeTag)) if (n && !next.includes(n)) next.push(n);
    props.value.set(next);
  };
  const remove = (name: string) => props.value.set(props.value().filter((t) => t !== name));

  /** The tags in use that aren't chips yet and match what's typed. */
  // Computed: the pills, their count and the "+N more" read them on every change.
  const matches = computed(() => {
    const typed = normalizeTag(props.query());
    const have = new Set(props.value());
    const unused = allTags().filter((t) => !have.has(t.name));
    if (!typed) return unused;
    return [
      ...unused.filter((t) => t.name.startsWith(typed)),
      ...unused.filter((t) => !t.name.startsWith(typed) && t.name.includes(typed)),
    ];
  });
  const hidden = () => (unfolded() ? 0 : Math.max(0, matches().length - FOLDED));

  const pills = computed((): Pill[] => {
    const all = matches();
    const out: Pill[] = (unfolded() ? all : all.slice(0, FOLDED)).map((t) => ({
      key: t.name,
      name: t.name,
      label: `#${t.name}`,
      count: t.count,
    }));
    const typed = normalizeTag(props.query());
    if (typed && !props.value().includes(typed) && !all.some((t) => t.name === typed)) {
      out.push({ key: "+new", name: typed, label: `Create “${typed}”`, create: true });
    }
    return out;
  });

  // Typing lights the first suggestion, so Return takes it; with nothing
  // typed, Return saves unless an arrow key picked a row.
  effect(() => {
    active.set(props.query().trim() ? 0 : -1);
  });

  const pick = (pill: Pill) => {
    add([pill.name]);
    props.query.set("");
    input?.focus();
  };

  // A press on a pill takes the keyboard from the input first; wait for it
  // before taking the field's focus look off. Typing counts as focus too: the Mac reports
  // a blur when a chip goes while the input keeps the keyboard.
  let blurTimer: ReturnType<typeof setTimeout> | undefined;
  const onFocus = () => {
    if (blurTimer) clearTimeout(blurTimer);
    focused.set(true);
  };
  const onBlur = () => {
    if (blurTimer) clearTimeout(blurTimer);
    blurTimer = setTimeout(() => focused.set(false), 200);
  };
  cleanup(() => blurTimer && clearTimeout(blurTimer));

  const onChange = (v: string) => {
    onFocus();
    if (!SEPARATOR.test(v)) {
      props.query.set(v);
      return;
    }
    const parts = v.split(SEPARATOR);
    const rest = parts.pop() ?? "";
    add(parts);
    props.query.set(rest.trimStart());
  };

  const onSubmit = () => {
    const pill = pills()[active()];
    if (pill) return pick(pill);
    if (props.query().trim()) {
      add([props.query()]);
      props.query.set("");
      return;
    }
    props.onSubmit?.();
  };

  const move = (by: number) => {
    const n = pills().length;
    if (!n) return;
    const i = active();
    active.set(i < 0 ? (by > 0 ? 0 : n - 1) : (i + by + n) % n);
  };

  effect(() => {
    if (!focused() || !pills().length) return;
    const off = keymap.bind(
      {
        up: () => move(-1),
        down: () => move(1),
        escape: () => {
          if (props.query()) props.query.set("");
          else input?.blur();
        },
      },
      { when: "always", repeat: true },
    );
    cleanup(off);
  });

  return (
    <View class="gap-2">
      <InputGroup class="h-auto min-h-10 flex-wrap gap-1.5 px-1.5 py-1.5">
        <Each of={props.value()}>
          {(t) => (
            <Badge
              testID={`tag-chip-${t()}`}
              variant="secondary"
              class="max-w-65 bg-tag/15 pr-0.5"
              labelClass="text-tag"
            >
              {`#${t()}`}
              <Button
                variant="ghost"
                size="xs"
                iconOnly
                accessibilityLabel={`Remove tag ${t()}`}
                focusable={false}
                onPress={() => remove(t())}
                class="size-5"
              >
                <Icon name="close" size={10} class="tint-tag" />
              </Button>
            </Badge>
          )}
        </Each>
        <Input
          testID={props.testID}
          accessibilityLabel="Tags"
          ref={(r) => {
            input = r;
          }}
          value={props.query()}
          placeholder={props.placeholder ?? "Add a tag…"}
          autoCapitalize="none"
          autoCorrect={false}
          submitBehavior="submit"
          returnKeyType="done"
          onChange={({ value }) => onChange(value)}
          onSubmit={onSubmit}
          onKeyPress={({ key }) => {
            onFocus();
            const last = props.value().at(-1);
            if (key === "Backspace" && !props.query() && last) remove(last);
          }}
          onFocus={onFocus}
          onBlur={onBlur}
          class="min-w-30 flex-1"
        />
      </InputGroup>
      <If when={pills().length || hidden()}>
        <Scroll
          testID="tag-suggestions"
          keyboardShouldPersistTaps="handled"
          style={{ maxHeight: unfolded() ? 168 : undefined }}
          contentClass="flex-row flex-wrap gap-1.5"
        >
          <Each of={pills()} key={(p) => p.key}>
            {(pill, i) => (
              <Button
                variant="outline"
                size="xs"
                testID={`tag-suggest-${pill().key}`}
                accessibilityLabel={
                  pill().count ? `Add ${pill().label}, ${pill().count}` : pill().label
                }
                selected={i() === active()}
                focusable={false}
                onPress={() => pick(pill())}
                class={pill().create ? "max-w-65 border-dashed" : "max-w-65"}
                labelClass="truncate"
              >
                <If when={pill().create}>
                  <Icon name="plus" size={10} />
                </If>
                {pill().label}
                <If when={pill().count}>
                  <Text class="text-ink-faint" style={{ fontVariant: ["tabular-nums"] }}>
                    {pill().count}
                  </Text>
                </If>
              </Button>
            )}
          </Each>
          <If when={hidden() || (unfolded() && matches().length > FOLDED)}>
            <Button
              variant="ghost"
              size="xs"
              testID="tag-suggest-more"
              focusable={false}
              onPress={() => unfolded.set(!unfolded())}
            >
              {unfolded() ? "Show fewer" : `+${hidden()} more`}
            </Button>
          </If>
        </Scroll>
      </If>
    </View>
  );
}
