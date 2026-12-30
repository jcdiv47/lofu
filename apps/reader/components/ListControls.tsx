import { type JSX, View, type ViewRef } from "nsh";
import { isAvailable, Menu } from "nsh/desktop";
import {
  Button,
  DropdownMenu,
  DropdownMenuCheckboxItem,
  DropdownMenuItem,
  DropdownMenuLabel,
  DropdownMenuRadioGroup,
  DropdownMenuRadioItem,
  DropdownMenuSeparator,
  DropdownMenuSub,
  DropdownMenuSubTrigger,
  Slider,
} from "nsh-ui";
import { type MenuEntry, systemMenu } from "../lib/actions";
import type { Bookmark } from "../lib/api";
import {
  filterCounts,
  filterParts,
  isFiltered,
  type ListFilter,
  NO_FILTER,
  offersType,
  type Toggle,
  toggled,
  togglesFor,
  typeChoices,
  without,
} from "../lib/filters";
import {
  applyViewToAll,
  type BookmarkSort,
  type BookmarkView,
  COVER_SIZES,
  type CoverPosition,
  coverSize,
  hasManualOrder,
  prefs,
  type ShowField,
  setCoverPosition,
  setCoverSize,
  setSortFor,
  setViewFor,
  showFields,
  shows,
  sizedViews,
  sortFor,
  toggleShow,
  viewFor,
} from "../lib/prefs";
import { type BookmarkType, type Source, typeTitles } from "../lib/store";
import { Icon, type IconName, icons } from "./ui";

/*
 * The library's *Sort by* and *View* buttons, beside its title, as
 * Raindrop's: the icon and name of the current choice, and a menu of the
 * choices under the button. The desktop apps open the system's menu there,
 * checked; the web draws one, with a radio mark and an icon per choice. The
 * Mac's are its window toolbar's (`screens/Library.tsx`): the title row lies
 * under that toolbar, which takes its clicks.
 */

type Choice<T> = {
  value: T;
  label: string;
  icon: IconName;
  /** The Mac toolbar's SF Symbol for it. */
  symbol: string;
  /** What the button says, when shorter than the menu's item. */
  short?: string;
};

export const sortChoices: Choice<BookmarkSort>[] = [
  { value: "manual", label: "Manual", icon: "sort", symbol: "arrow.up.arrow.down" },
  { value: "date-desc", label: "By date ↓", icon: "clock", symbol: "clock" },
  { value: "date-asc", label: "By date ↑", icon: "clock", symbol: "clock" },
  { value: "name-asc", label: "By name (A–Z)", icon: "sortAz", symbol: "textformat" },
  { value: "name-desc", label: "By name (Z–A)", icon: "sortZa", symbol: "textformat" },
  { value: "site-asc", label: "Sites (A–Z)", icon: "window", symbol: "macwindow" },
  { value: "site-desc", label: "Sites (Z–A)", icon: "window", symbol: "macwindow" },
];

export const viewChoices: Choice<BookmarkView>[] = [
  { value: "list", label: "List", icon: "list", symbol: "list.bullet" },
  { value: "cards", label: "Cards", icon: "grid", symbol: "square.grid.2x2" },
  { value: "headlines", label: "Headlines", icon: "headlines", symbol: "text.justify.left" },
  { value: "moodboard", label: "Moodboard", icon: "moodboard", symbol: "rectangle.3.group" },
];

/** The sorts a source offers: Manual only where there's a manual order. */
export const sortsFor = (s: Source) =>
  sortChoices.filter((c) => c.value !== "manual" || hasManualOrder(s));
export const currentSort = (s: Source) =>
  sortChoices.find((c) => c.value === sortFor(s)) ?? sortChoices[1];
/** What the sort button says: Manual's short name. */
export const sortLabel = (s: Source) => currentSort(s).short ?? currentSort(s).label;
export const currentView = (s: Source) =>
  viewChoices.find((c) => c.value === viewFor(s)) ?? viewChoices[1];

type NativeItems = Parameters<typeof Menu.popup>[0];

/** *Sort by* as the system's menu (desktop apps), the current one checked. */
export const sortMenu = (s: Source): NativeItems => [
  ...sortsFor(s).map((c) => ({
    label: c.label,
    checked: c.value === currentSort(s).value,
    onSelect: () => setSortFor(s, c.value),
  })),
];

/** *View* as the system's menu (desktop apps): the views, *Show in …*, then *Apply to All*. */
export const viewMenu = (s: Source): NativeItems => [
  ...viewChoices.map((c) => ({
    label: c.label,
    icon: icons[c.icon],
    checked: c.value === currentView(s).value,
    onSelect: () => setViewFor(s, c.value),
  })),
  ...viewOptionsMenu(currentView(s)),
  { type: "separator" },
  { label: "Apply to All", onSelect: () => applyViewToAll(currentView(s).value) },
];

/** *Cover Size*'s steps, smallest first. */
const sizeNames = ["1", "2", "3", "4", "5"];
const positions: [CoverPosition, string][] = [
  ["left", "Left"],
  ["right", "Right"],
];

/** *Show in …*, and the covers' size or place, as items of the system's menu. */
function viewOptionsMenu(v: Choice<BookmarkView>): NativeItems {
  return [
    { type: "separator" },
    { label: `Show in ${v.label}`, disabled: true },
    ...showFields.map(([f, label]) => ({
      label,
      checked: shows(v.value, f),
      onSelect: () => toggleShow(v.value, f),
    })),
    ...(sizedViews.includes(v.value)
      ? [
          {
            label: "Cover Size",
            submenu: sizeNames.map((name, k) => ({
              label: name,
              checked: coverSize(v.value) === k + 1,
              onSelect: () => setCoverSize(v.value, k + 1),
            })),
          },
        ]
      : []),
    ...(v.value === "list"
      ? [
          { type: "separator" as const },
          { label: "Cover Position", disabled: true },
          ...positions.map(([p, label]) => ({
            label,
            checked: prefs().coverPosition === p,
            onSelect: () => setCoverPosition(p),
          })),
        ]
      : []),
  ];
}

/** The button: the current choice's icon and name; lit while its menu is open. */
function Trigger(props: {
  icon: IconName;
  label: string;
  accessibilityLabel: string;
  testID: string;
  onPress?: () => void;
  ref?: (r: ViewRef) => void;
}) {
  return (
    <Button
      ref={props.ref}
      variant="ghost"
      accessibilityLabel={props.accessibilityLabel}
      testID={props.testID}
      onPress={() => props.onPress?.()}
      class="px-2.5"
      labelClass="text-muted-foreground"
    >
      <Icon name={props.icon} size={16} />
      {props.label}
    </Button>
  );
}

/** The drawn menus' width: the view's settings and the sorts line up. */
const menuClass = "min-w-52";

/** *Show in …*, then the cover's size (cards, moodboard) or place (list), in the drawn menu. */
function ViewOptions(props: { view: Choice<BookmarkView> }) {
  const v = () => props.view.value;
  return (
    <>
      <DropdownMenuSeparator />
      <DropdownMenuLabel>{`Show in ${props.view.label}`}</DropdownMenuLabel>
      <Each of={showFields} key={([f]) => f}>
        {(field) => (
          <DropdownMenuCheckboxItem
            checked={shows(v(), field()[0])}
            closeOnSelect={false}
            testID={`show-${field()[0]}`}
            onChange={() => toggleShow(v(), field()[0])}
          >
            {field()[1]}
          </DropdownMenuCheckboxItem>
        )}
      </Each>
      <If when={sizedViews.includes(v())}>
        <DropdownMenuSeparator />
        <DropdownMenuLabel>Cover Size</DropdownMenuLabel>
        <View class="px-2 pt-1 pb-2">
          <Slider
            testID="cover-size"
            accessibilityLabel="Cover size"
            min={1}
            max={COVER_SIZES}
            step={1}
            value={coverSize(v())}
            onChange={(e) => setCoverSize(v(), e.value as number)}
          />
        </View>
      </If>
      <If when={v() === "list"}>
        <DropdownMenuSeparator />
        <DropdownMenuLabel>Cover position</DropdownMenuLabel>
        <DropdownMenuRadioGroup
          value={prefs().coverPosition}
          onChange={({ value }) => setCoverPosition(value as CoverPosition)}
        >
          {positions.map(([p, label]) => (
            <DropdownMenuRadioItem value={p} closeOnSelect={false} testID={`cover-${p}`}>
              {label}
            </DropdownMenuRadioItem>
          ))}
        </DropdownMenuRadioGroup>
      </If>
    </>
  );
}

/**
 * A button whose menu opens under it: the system's on the desktop apps
 * (at the button's bottom left), the app's on the web.
 */
function ChoiceButton(props: {
  icon: IconName;
  label: string;
  accessibilityLabel: string;
  testID: string;
  /** The system's menu (desktop apps). */
  native: () => NativeItems;
  /** The drawn menu's items (web). */
  drawn: () => JSX.Element;
}) {
  if (isAvailable) {
    let ref: ViewRef | undefined;
    return (
      <Trigger
        {...props}
        ref={(r) => {
          ref = r;
        }}
        onPress={async () => {
          const m = await ref?.measure();
          await Menu.popup(
            props.native(),
            m ? { x: m.pagePosition.x, y: m.pagePosition.y + m.bounds.size.height + 4 } : undefined,
          );
        }}
      />
    );
  }
  return (
    <DropdownMenu trigger={<Trigger {...props} />} contentClass={menuClass}>
      {props.drawn()}
    </DropdownMenu>
  );
}

/** *Sort by*: date, name or site, each either way; the source keeps its own. */
export function SortButton(props: { source: Source }) {
  const now = () => currentSort(props.source);
  return (
    <ChoiceButton
      icon={now().icon}
      label={sortLabel(props.source)}
      accessibilityLabel={`Sort by: ${sortLabel(props.source)}`}
      testID="sort-button"
      native={() => sortMenu(props.source)}
      drawn={() => (
        <>
          <DropdownMenuLabel>Sort by</DropdownMenuLabel>
          <DropdownMenuRadioGroup
            value={now().value}
            onChange={({ value }) => setSortFor(props.source, value as BookmarkSort)}
          >
            {sortsFor(props.source).map((c) => (
              <DropdownMenuRadioItem value={c.value} testID={`sort-${c.value}`}>
                <Icon name={c.icon} size={16} />
                {c.label}
              </DropdownMenuRadioItem>
            ))}
          </DropdownMenuRadioGroup>
        </>
      )}
    />
  );
}

/** *View*: list, cards, headlines or moodboard for this source, or *Apply to All*. */
export function ViewButton(props: { source: Source }) {
  const now = () => currentView(props.source);
  return (
    <ChoiceButton
      icon={now().icon}
      label={now().label}
      accessibilityLabel={`View: ${now().label}`}
      testID="view-button"
      native={() => viewMenu(props.source)}
      drawn={() => (
        <>
          <DropdownMenuLabel>View</DropdownMenuLabel>
          <DropdownMenuRadioGroup
            value={now().value}
            onChange={({ value }) => setViewFor(props.source, value as BookmarkView)}
          >
            {viewChoices.map((c) => (
              <DropdownMenuRadioItem value={c.value} testID={`view-${c.value}`}>
                <Icon name={c.icon} size={16} />
                {c.label}
              </DropdownMenuRadioItem>
            ))}
          </DropdownMenuRadioGroup>
          <DropdownMenuSeparator />
          <DropdownMenuItem testID="view-apply-all" onSelect={() => applyViewToAll(now().value)}>
            Apply to All
          </DropdownMenuItem>
          <ViewOptions view={now()} />
        </>
      )}
    />
  );
}

/*
 * Phones: the bar's ••• opens one menu of the list's View, Sort by, Filter
 * and Show in …, as Files' and Mail's do: the system's (iOS, `UIMenu`), the
 * views inline at the top with the current one checked, the rest as
 * submenus that name their current choice under them. Each pick closes it.
 */

/** How a filter reads under *Filter*: its parts, or *Off*. */
export const filterSummary = (f: ListFilter) => {
  const parts = filterParts(f).map((p) => p.label);
  return parts.length ? parts.join(", ") : "Off";
};

export type ListMenuOptions = {
  source: Source;
  filter: ListFilter;
  setFilter: (f: ListFilter) => void;
  /** The bookmarks the filter's counts are of: the source's. */
  list: Bookmark[];
  /** A search keeps the server's order: no *Sort by*. */
  searching: boolean;
};

/** The Mac filter menu's icons. */
const toggleIcons: Record<Toggle, IconName> = {
  favorite: "star",
  highlights: "highlighter",
  note: "note",
  notag: "hash",
};
const typeIcons: Record<BookmarkType, IconName> = {
  article: "article",
  video: "video",
  image: "image",
  audio: "audio",
  document: "document",
  link: "link",
};

/**
 * *Filter* as the system's menu (the Mac's toolbar): the toggles and the kind
 * of page, each with how many it leaves, checked when on, the tags and date
 * the search box put in the filter, then *Clear Filter*.
 */
export function filterMenu(o: ListMenuOptions): NativeItems {
  const s = o.source;
  const f = o.filter;
  const n = filterCounts(f, o.list);
  const counted = (label: string, k: number | undefined) => `${label} ${(k ?? 0).toLocaleString()}`;
  const types = typeChoices.filter((t) => (n.types.get(t.value) ?? 0) > 0 || f.type === t.value);
  return [
    ...togglesFor(s).map((c) => ({
      label: counted(c.label, n.toggles.get(c.value)),
      icon: icons[toggleIcons[c.value]],
      checked: f.toggles.includes(c.value),
      onSelect: () => o.setFilter(toggled(f, c.value)),
    })),
    ...(offersType(s) && types.length > 1
      ? [
          { type: "separator" as const },
          { label: "Type", disabled: true },
          {
            label: "Any type",
            checked: f.type === null,
            onSelect: () => o.setFilter({ ...f, type: null }),
          },
          ...types.map((t) => ({
            label: counted(typeTitles[t.value], n.types.get(t.value)),
            icon: icons[typeIcons[t.value]],
            checked: f.type === t.value,
            onSelect: () => o.setFilter({ ...f, type: t.value }),
          })),
        ]
      : []),
    // Tags and a date come from the search box: on, so checked, and a click drops them.
    ...(f.tags.length || f.created
      ? [
          { type: "separator" as const },
          ...filterParts({ ...NO_FILTER, tags: f.tags, created: f.created }).map((p) => ({
            label: p.label,
            checked: true,
            onSelect: () => o.setFilter(without(f, p.key)),
          })),
        ]
      : []),
    ...(isFiltered(f)
      ? [
          { type: "separator" as const },
          { label: "Clear Filter", onSelect: () => o.setFilter(NO_FILTER) },
        ]
      : []),
  ];
}

/** The phone list's menu (iOS): what's picked is applied here, the filter through `setFilter`. */
export async function phoneListMenu(o: ListMenuOptions) {
  applyListChoice(o, await systemMenu("", listMenuEntries(o)));
}

/** The phone list's menu as entries: the system's menu (iOS) or `EntryMenu` (Android, the web) draws them. */
export function listMenuEntries(o: ListMenuOptions): MenuEntry[] {
  const s = o.source;
  const view = currentView(s);
  const f = o.filter;
  const n = filterCounts(f, o.list);
  const counted = (label: string, k: number | undefined) =>
    `${label} (${(k ?? 0).toLocaleString()})`;
  const sorted: MenuEntry[] = o.searching
    ? []
    : [
        {
          title: "Sort by",
          subtitle: currentSort(s).label,
          symbol: "arrow.up.arrow.down",
          children: sortsFor(s).map((c) => ({
            id: `sort:${c.value}`,
            title: c.label,
            checked: c.value === currentSort(s).value,
          })),
        },
      ];
  const types = typeChoices.filter((t) => (n.types.get(t.value) ?? 0) > 0 || f.type === t.value);
  const filterMenu: MenuEntry = {
    title: "Filter",
    symbol: isFiltered(f)
      ? "line.3.horizontal.decrease.circle.fill"
      : "line.3.horizontal.decrease.circle",
    children: [
      ...togglesFor(s).map((c) => ({
        id: `filter:${c.value}`,
        title: counted(c.label, n.toggles.get(c.value)),
        symbol: c.symbol,
        checked: f.toggles.includes(c.value),
      })),
      ...(offersType(s) && types.length > 1
        ? [
            { separator: true as const },
            {
              title: "Type",
              subtitle: f.type ? typeTitles[f.type] : "Any",
              symbol: "square.stack",
              children: [
                { id: "type:", title: "Any type", checked: f.type === null },
                { separator: true as const },
                ...types.map((t) => ({
                  id: `type:${t.value}`,
                  title: counted(typeTitles[t.value], n.types.get(t.value)),
                  symbol: t.symbol,
                  checked: f.type === t.value,
                })),
              ],
            },
          ]
        : []),
      ...(isFiltered(f)
        ? [
            { separator: true as const },
            { id: "clear", title: "Clear Filter", symbol: "xmark.circle" },
          ]
        : []),
    ],
  };
  const sizeMenu: MenuEntry[] = sizedViews.includes(view.value)
    ? [
        {
          title: "Cover Size",
          symbol: "photo",
          children: sizeNames.map((name, k) => ({
            id: `size:${k + 1}`,
            title: name,
            checked: coverSize(view.value) === k + 1,
          })),
        },
      ]
    : view.value === "list"
      ? [
          {
            title: "Cover Position",
            symbol: "photo",
            children: positions.map(([p, label]) => ({
              id: `position:${p}`,
              title: label,
              checked: prefs().coverPosition === p,
            })),
          },
        ]
      : [];
  return [
    ...viewChoices.map((c) => ({
      id: `view:${c.value}`,
      title: c.label,
      symbol: c.symbol,
      checked: c.value === view.value,
    })),
    { separator: true },
    ...sorted,
    filterMenu,
    {
      title: `Show in ${view.label}`,
      symbol: "eye",
      children: showFields.map(([field, label]) => ({
        id: `show:${field}`,
        title: label,
        checked: shows(view.value, field),
      })),
    },
    ...sizeMenu,
    { separator: true },
    { id: "apply-all", title: "Apply to All", symbol: "square.on.square" },
  ];
}

/** Applies what was picked from the phone list's menu (an entry's id), if anything. */
export function applyListChoice(o: ListMenuOptions, id: string | null) {
  if (!id) return;
  const s = o.source;
  const view = currentView(s);
  const f = o.filter;
  const [kind, value = ""] = id.split(/:(.*)/s);
  switch (kind) {
    case "view":
      return setViewFor(s, value as BookmarkView);
    case "sort":
      return setSortFor(s, value as BookmarkSort);
    case "filter":
      return o.setFilter(toggled(f, value as Toggle));
    case "type":
      return o.setFilter({ ...f, type: (value || null) as BookmarkType | null });
    case "clear":
      return o.setFilter(NO_FILTER);
    case "show":
      return toggleShow(view.value, value as ShowField);
    case "size":
      return setCoverSize(view.value, Number(value));
    case "position":
      return setCoverPosition(value as CoverPosition);
    case "apply-all":
      return applyViewToAll(view.value);
  }
}

/** *Filter* as the app's own menu (phone-sized windows without the system's: the web, Android). */
export function FilterButton(props: {
  source: Source;
  filter: ListFilter;
  setFilter: (f: ListFilter) => void;
  list: Bookmark[];
}) {
  const f = () => props.filter;
  const n = () => filterCounts(f(), props.list);
  const types = () =>
    typeChoices.filter((t) => (n().types.get(t.value) ?? 0) > 0 || f().type === t.value);
  const trigger = (
    <Trigger
      icon="filter"
      label={isFiltered(f()) ? `Filter (${filterParts(f()).length})` : "Filter"}
      accessibilityLabel={`Filter: ${filterSummary(f())}`}
      testID="filter-button"
    />
  );
  return (
    <DropdownMenu trigger={trigger} contentClass={menuClass}>
      <DropdownMenuLabel>Filter</DropdownMenuLabel>
      {togglesFor(props.source).map((c) => (
        <DropdownMenuCheckboxItem
          checked={f().toggles.includes(c.value)}
          closeOnSelect={false}
          testID={`filter-${c.value}`}
          onChange={() => props.setFilter(toggled(f(), c.value))}
        >
          {`${c.label}  ${n().toggles.get(c.value) ?? 0}`}
        </DropdownMenuCheckboxItem>
      ))}
      <If when={offersType(props.source) && types().length > 1}>
        <DropdownMenuSeparator />
        <DropdownMenuLabel>Type</DropdownMenuLabel>
        <DropdownMenuRadioGroup
          value={f().type ?? "any"}
          onChange={({ value }) =>
            props.setFilter({ ...f(), type: value === "any" ? null : (value as BookmarkType) })
          }
        >
          <DropdownMenuRadioItem value="any" closeOnSelect={false} testID="filter-type-any">
            Any type
          </DropdownMenuRadioItem>
          {types().map((t) => (
            <DropdownMenuRadioItem
              value={t.value}
              closeOnSelect={false}
              testID={`filter-type-${t.value}`}
            >
              {`${typeTitles[t.value]}  ${n().types.get(t.value) ?? 0}`}
            </DropdownMenuRadioItem>
          ))}
        </DropdownMenuRadioGroup>
      </If>
    </DropdownMenu>
  );
}

/** The drawn menu's icons for the system menu's SF Symbols; the rest go without. */
const symbolIcons: Record<string, IconName> = {
  "list.bullet": "list",
  "square.grid.2x2": "grid",
  "text.justify.left": "headlines",
  "rectangle.3.group": "moodboard",
  "arrow.up.arrow.down": "sort",
  "line.3.horizontal.decrease.circle": "filter",
  "line.3.horizontal.decrease.circle.fill": "filter",
  clock: "clock",
  textformat: "sortAz",
  macwindow: "window",
  star: "star",
  highlighter: "highlighter",
  "note.text": "note",
  number: "hash",
  photo: "image",
  "play.rectangle": "video",
  link: "link",
  "xmark.circle": "close",
  eye: "sliders",
  "square.on.square": "all",
  "square.stack": "document",
  "doc.richtext": "document",
  waveform: "audio",
  "folder.badge.plus": "plus",
  "chevron.up": "collapse",
  "chevron.down": "expand",
  folder: "folder",
};

/**
 * The system's menu (`MenuEntry`), drawn by `DropdownMenu` where there is none
 * (Android, the web): a sheet at the bottom on phones, a popup at `trigger`
 * elsewhere; a submenu takes the sheet's place with a way back, and the
 * system's back button and a press outside close it. A pick closes it
 * (`onPick`). Without a trigger it opens as `open` says (a button of the
 * navigation bar's, outside it).
 */
export function EntryMenu(props: {
  entries: () => MenuEntry[];
  onPick: (id: string) => void;
  trigger?: JSX.Element;
  open?: boolean;
  onOpenChange?: (open: boolean) => void;
  testID?: string;
}) {
  const icon = (symbol?: string) => {
    const name = symbol ? symbolIcons[symbol] : undefined;
    return name ? <Icon name={name} size={16} /> : null;
  };
  const rows = (entries: MenuEntry[]): JSX.Element =>
    entries.map((e) => {
      if ("separator" in e) return <DropdownMenuSeparator />;
      if ("children" in e)
        return (
          <DropdownMenuSub
            backLabel={e.title}
            trigger={
              <DropdownMenuSubTrigger
                testID={`menu-${e.title.toLowerCase().replace(/\W+/g, "-")}`}
                description={e.subtitle}
              >
                {icon(e.symbol)}
                {e.title}
              </DropdownMenuSubTrigger>
            }
          >
            {rows(e.children)}
          </DropdownMenuSub>
        );
      if (e.checked === undefined)
        return (
          <DropdownMenuItem
            testID={`menu-${e.id}`}
            description={e.subtitle}
            onSelect={() => props.onPick(e.id)}
          >
            {icon(e.symbol)}
            {e.title}
          </DropdownMenuItem>
        );
      return (
        <DropdownMenuCheckboxItem
          testID={`menu-${e.id}`}
          checked={e.checked}
          description={e.subtitle}
          onChange={() => props.onPick(e.id)}
        >
          {icon(e.symbol)}
          {e.title}
        </DropdownMenuCheckboxItem>
      );
    });
  return (
    <DropdownMenu
      testID={props.testID}
      trigger={props.trigger}
      open={props.open}
      onOpenChange={(e) => props.onOpenChange?.(e.open)}
      align="end"
      contentClass="min-w-60"
    >
      {rows(props.entries())}
    </DropdownMenu>
  );
}
