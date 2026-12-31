import {
  appInfo,
  batch,
  cleanup,
  effect,
  Image,
  type InputRef,
  type JSX,
  keyboardFrame,
  type PressEvent,
  platform,
  Scroll,
  signal,
  Text,
  untracked,
  View,
  type ViewRef,
} from "nsh";
import { AlertDialog, Button, Input, Radio, RadioGroup } from "nsh/base";
import { isAvailable as desktopApp, Menu } from "nsh/desktop";
import {
  Item,
  ItemActions,
  ItemContent,
  ItemDescription,
  ItemTitle,
  Tabs,
  TabsContent,
  TabsList,
  TabsTrigger,
  ThemeScope,
  Button as UiButton,
  Input as UiInput,
  type InputRef as UiInputRef,
} from "nsh-ui";
import logo from "../assets/logo.png";
import { SheetHeader } from "../components/Sheet";
import { ActionButton, ErrorText, focusRing, Icon, type IconName, press } from "../components/ui";
import { hasBrowser, openWays, systemMenu, systemMenus } from "../lib/actions";
import { api, loadSettings, normalizeServer, saveSettings } from "../lib/api";
import {
  clearArticles,
  downloading,
  type KeepMode,
  keepMode,
  keepModes,
  keptBytes,
  keptCount,
  prefetchArticles,
  setKeepMode,
} from "../lib/articles";
import { onDisk } from "../lib/files";
import { type TimeFormat, timeOfDay } from "../lib/format";
import { feel } from "../lib/haptics";
import { fonts, look } from "../lib/look";
import { type OpenIn, prefs, setPrefs, timeFormat } from "../lib/prefs";
import { signOut } from "../lib/session";
import { setSites, siteDomain, skipDomains } from "../lib/sites";
import {
  bookmarks,
  collections,
  countFor,
  lastSynced,
  offline,
  outbox,
  sync,
  syncError,
  syncing,
} from "../lib/store";
import { Wordmark } from "./Sidebar";

/**
 * The Mac's system menus: a choice is a pop-up button in its row, as in
 * System Settings. Elsewhere (the web's dialog) the choices are rows of
 * their own, the current one checked.
 */
const popUps = desktopApp;
/** The rows' text: the Mac's is smaller, as its controls are. */
const body = popUps ? 13.5 : 15;

/** Where a token comes from, under the fields that take it. */
const TOKEN_COMMAND = "bun run stack:token create <name>";

/**
 * The server address and token, and connecting with them. Connecting checks
 * both before they're saved, so a typo is caught here rather than as an
 * empty library.
 */
function useConnection(onDone: () => void) {
  const server = signal("");
  const token = signal("");
  const error = signal("");
  /** The field `error` is about, when it's about one. */
  const wrong = signal<"server" | "token" | null>(null);
  const busy = signal(false);
  /** The saved server and token: Connect has something to do once they're edited. */
  const saved = signal({ server: "", token: "" });
  void loadSettings()
    .then((s) =>
      batch(() => {
        server.set(s.server);
        token.set(s.token);
        saved.set(s);
      }),
    )
    .catch((e) => error.set((e as Error).message));

  const connect = async (before?: () => void) => {
    if (busy()) return;
    const s = { server: normalizeServer(server()), token: token().trim() };
    if (!/^https?:\/\//.test(s.server)) {
      feel.failed();
      error.set("The address starts with https:// (or http:// on your own network).");
      wrong.set("server");
      return;
    }
    if (!s.token) {
      feel.failed();
      error.set(`Paste a token from “${TOKEN_COMMAND}” on the server.`);
      wrong.set("token");
      return;
    }
    busy.set(true);
    error.set("");
    wrong.set(null);
    try {
      await api.check(s);
      await saveSettings(s);
      feel.done();
      before?.();
      onDone();
    } catch (e) {
      feel.failed();
      error.set((e as Error).message);
    } finally {
      busy.set(false);
    }
  };
  const edited = () =>
    normalizeServer(server()) !== saved().server || token().trim() !== saved().token;
  /** Typing in a field: what was said about the last try goes. */
  const type = (id: "server" | "token", value: string) =>
    batch(() => {
      (id === "server" ? server : token).set(value);
      error.set("");
      wrong.set(null);
    });
  return { server, token, error, wrong, busy, connect, edited, type };
}

/** The app's icon, the mascot, on its tile. */
function Logo(props: { size: number }) {
  return (
    <Image
      src={logo}
      accessibilityLabel="lofu"
      style={{
        width: props.size,
        height: props.size,
        borderRadius: props.size * 0.225,
        borderCurve: "continuous",
        boxShadow: look().shadow,
      }}
    />
  );
}

/** The Mac's text field: a small bordered box that rings in the stamp when focused. */
const macFieldClass =
  "w-full rounded-md border border-rule bg-card px-2 text-ink placeholder:text-ink-faint focus:border-stamp";

/**
 * Where the server's answer goes when it refuses: two lines kept for it
 * (the longest the form sets), empty or not. The answer comes seconds after
 * Connect is pressed; given room only then, it pushed Connect and the
 * centred form under the pointer.
 */
function ErrorSlot(props: { error: string }) {
  return (
    <View style={{ minHeight: 38 }}>
      <If when={props.error}>
        <ErrorText testID="settings-error" text={props.error} />
      </If>
    </View>
  );
}

/**
 * Connecting to a server: the whole window on first launch (and after Sign
 * Out), and the phone's "Change Server or Token…". The Mac centres the
 * mascot, the name and two fields; a phone has them down its left, the
 * fields on one card.
 */
export function Connect(props: { onDone: () => void; onCancel?: () => void; first?: boolean }) {
  const c = useConnection(props.onDone);
  let tokenInput: InputRef | null = null;
  const touch = !popUps;

  // First launch on a small phone: iOS scrolls the field being typed in
  // above the keyboard, and Connect under it stayed behind the keyboard.
  // It's kept in view while the keyboard is up.
  let connectButton: ViewRef | undefined;
  effect(() => {
    if (keyboardFrame().height > 0) untracked(() => connectButton?.reveal({ vertical: "nearest" }));
  });

  const field = (id: "server" | "token", placeholder: string, cls: string, size: number) => (
    <Input
      testID={id}
      accessibilityLabel={id === "server" ? "Server address" : "API token"}
      value={id === "server" ? c.server() : c.token()}
      placeholder={placeholder}
      autoCapitalize="none"
      autoCorrect={false}
      keyboardType={id === "server" ? "url" : "default"}
      // Return moves from the address to the token, and connects from there.
      returnKeyType={id === "server" ? "next" : "go"}
      ref={(r) => {
        if (id === "token") tokenInput = r;
      }}
      // The token is a password: never shown, on first launch either.
      masked={id === "token"}
      onChange={({ value }) => c.type(id, value)}
      onSubmit={() =>
        id === "server" ? tokenInput?.focus() : void c.connect(() => tokenInput?.blur())
      }
      class={cls}
      style={{ height: size, fontSize: touch ? 17 : 13 }}
    />
  );

  const connectLabel = () => (c.busy() ? "Connecting…" : "Connect");
  const ready = () => !!c.server().trim() && !!c.token().trim();

  const phone = () => (
    <View class="w-full gap-6" style={{ maxWidth: 440 }}>
      <View class="gap-3">
        <Logo size={72} />
        <Wordmark size={44} />
        <Text
          class="text-ink-soft"
          style={{ fontFamily: fonts.serif, fontSize: 19, lineHeight: 26, maxWidth: 270 }}
        >
          Read what you save, on your own server.
        </Text>
      </View>
      <View class="gap-2">
        <Text class="pl-5 text-ink-faint" style={{ fontSize: 15, fontWeight: "600" }}>
          Your Server
        </Text>
        <View class="overflow-hidden rounded-[24px] bg-card" style={{ borderCurve: "continuous" }}>
          <View class="px-5">
            {field("server", "https://lofu.example.com", "text-ink placeholder:text-ink-faint", 52)}
          </View>
          <View class="mx-5 h-px bg-rule-soft" />
          <View class="px-5">
            {field("token", "API token (lofu_…)", "text-ink placeholder:text-ink-faint", 52)}
          </View>
        </View>
        {/* The command on a line of its own: it never breaks inside, and a
            press-and-hold or a drag selects it whole, to copy. (Set inline,
            the web measured the words before it at the command's size and
            drew the command over them.) */}
        <View class="gap-0.5 px-5">
          <Text class="text-ink-faint" style={{ fontSize: 13, lineHeight: 18 }}>
            Make a token on the server with
            {platform.os === "ios" ? " (the share extension uses this login too):" : ":"}
          </Text>
          <Text
            testID="token-command"
            class="text-ink-soft"
            style={{ fontFamily: fonts.mono, fontSize: 12, lineHeight: 18, userSelect: "text" }}
          >
            {TOKEN_COMMAND}
          </Text>
        </View>
        <View class="px-5">
          <ErrorSlot error={c.error()} />
        </View>
      </View>
      <Button
        testID="connect"
        ref={(r) => {
          connectButton = r;
        }}
        accessibilityLabel="Connect"
        busy={c.busy()}
        onPress={() => void c.connect(() => tokenInput?.blur())}
        class={`h-[52px] items-center justify-center rounded-full bg-card active:opacity-60 ${press} ${focusRing}`}
        style={{ borderCurve: "continuous", boxShadow: look().shadow }}
      >
        <Text
          class={ready() && !c.busy() ? "text-stamp" : "text-ink-faint"}
          style={{ fontSize: 17, fontWeight: "600" }}
        >
          {connectLabel()}
        </Text>
      </Button>
    </View>
  );

  const mac = () => (
    <View class="w-full items-center" style={{ maxWidth: 360 }}>
      <Logo size={84} />
      <Text
        class="mt-4 text-ink"
        style={{ fontFamily: fonts.serif, fontSize: 34, fontWeight: "700", lineHeight: 40 }}
      >
        lofu
      </Text>
      <Text class="mt-3 text-center text-ink-soft" style={{ fontSize: 13, lineHeight: 18 }}>
        Connect to your lofu server to read your bookmarks here.
      </Text>
      <View class="mt-4 w-full gap-2.5">
        {field("server", "https://lofu.example.com", macFieldClass, 28)}
        {field("token", "API token (lofu_…)", macFieldClass, 28)}
        <Text class="text-ink-faint" style={{ fontSize: 11.5, lineHeight: 16 }}>
          A token comes from <Text style={{ fontFamily: fonts.mono }}>{TOKEN_COMMAND}</Text> on the
          server.
        </Text>
        <ErrorSlot error={c.error()} />
      </View>
      <View class="mt-5 flex-row items-center gap-2">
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
          testID="connect"
          ref={(r) => {
            connectButton = r;
          }}
          busy={c.busy()}
          label={connectLabel()}
          onPress={() => void c.connect(() => tokenInput?.blur())}
        />
      </View>
    </View>
  );

  return (
    <View desktop={{ windowDrag: true }} class="flex-1 bg-paper">
      {/* Scrolls on phones so Connect stays above the keyboard; a tap
          outside the fields or a drag puts the keyboard away. */}
      <Scroll
        class="flex-1"
        keyboardDismissMode="on-drag"
        keyboardShouldPersistTaps="handled"
        contentStyle={{
          flexGrow: 1,
          alignItems: "center",
          justifyContent: touch && !props.first ? "flex-start" : "center",
          paddingHorizontal: touch ? 16 : 24,
          paddingTop: touch && !props.first ? 40 : 24,
          paddingBottom: keyboardFrame().height + 24,
        }}
      >
        {touch ? phone() : mac()}
      </Scroll>
    </View>
  );
}

// ---------------------------------------------------------------------------
// Desktop: Settings' window (the Mac's, ⌘,), a pane per tab.
// ---------------------------------------------------------------------------

export type SettingsTab = "connection" | "reading" | "offline";

const tabs = (): { id: SettingsTab; label: string; icon: IconName }[] => [
  { id: "connection", label: "Connection", icon: "server" },
  { id: "reading", label: "Reading", icon: "book" },
  ...(onDisk ? [{ id: "offline" as const, label: "Offline", icon: "download" as const }] : []),
];

/** nsh-ui's tabs as tall as an icon over a label. */
const toolbarTabs = {
  "tabs-list": "transparent",
  "tabs-list-padding": "0px",
  "tabs-list-height-md": "46px",
  "tabs-list-height-md-touch": "46px",
  "tabs-trigger-radius": "8px",
};

/** A tab's pane, as tall as its groups: the Mac's window sizes to it. */
const pane = "flex-none gap-5 px-6 pt-5 pb-6";

/** The window's title: the tab shown, as the Mac's Settings windows have it. */
export const tabTitle = (t: SettingsTab) => tabs().find((x) => x.id === t)?.label ?? "Settings";

/**
 * The Mac's Settings, as its apps have them: a row of tabs at the top
 * (Connection, Reading, Offline), each a pane of grouped rows. Also the
 * web's and the iPad's dialog, with Done.
 */
export function SettingsPanes(props: {
  tab: () => SettingsTab;
  onTab: (t: SettingsTab) => void;
  onReconnect: () => void;
  /** It's in a dialog (not a window of its own): Done closes it. */
  onDone?: () => void;
  /**
   * A window of its own whose title bar the app draws: the title, over the
   * tabs, on one band of paper with them (as the design's Settings window).
   */
  title?: () => string;
}) {
  return (
    <View class="bg-paper">
      <If when={props.title}>
        {(title) => (
          <View
            desktop={{ windowDrag: true }}
            class="items-center justify-center"
            style={{ height: 28 }}
          >
            <Text class="text-ink-soft" style={{ fontSize: 13, fontWeight: "600" }}>
              {title()()}
            </Text>
          </View>
        )}
      </If>
      <Tabs
        value={props.tab()}
        onChange={({ value }) => props.onTab(value as SettingsTab)}
        class="gap-0"
      >
        <View
          desktop={{ windowDrag: true }}
          class="flex-row justify-center border-b border-rule-soft px-4 pt-1 pb-2"
        >
          {/* The Mac's toolbar tabs: an icon over its label, on no track. */}
          <ThemeScope tokens={toolbarTabs}>
            <TabsList accessibilityLabel="Settings" class="gap-1">
              <Each of={tabs()} key={(t) => t.id}>
                {(t) => (
                  <TabsTrigger
                    value={t().id}
                    testID={`settings-tab-${t().id}`}
                    accessibilityLabel={t().label}
                  >
                    <View class="items-center gap-0.5" style={{ minWidth: 48 }}>
                      <Icon
                        name={t().icon}
                        size={20}
                        class={props.tab() === t().id ? "tint-ink" : "tint-ink-soft"}
                      />
                      <Text
                        class={props.tab() === t().id ? "text-ink" : "text-ink-soft"}
                        style={{ fontSize: 11.5, lineHeight: 15 }}
                      >
                        {t().label}
                      </Text>
                    </View>
                  </TabsTrigger>
                )}
              </Each>
            </TabsList>
          </ThemeScope>
        </View>
        <TabsContent value="connection" class={pane}>
          <ConnectionPane onReconnect={props.onReconnect} />
        </TabsContent>
        <TabsContent value="reading" class={pane}>
          <OpeningBookmarks />
          <OpenAsPages />
          <DatesAndTimes />
        </TabsContent>
        <If when={onDisk}>
          <TabsContent value="offline" class={pane}>
            <OfflineReading />
          </TabsContent>
        </If>
      </Tabs>
      <If when={props.onDone}>
        <View class="flex-row justify-end px-6 pb-6">
          <UiButton variant="secondary" testID="settings-done" onPress={() => props.onDone?.()}>
            Done
          </UiButton>
        </View>
      </If>
    </View>
  );
}

/** How long ago `t` was, as a sentence ends it: "2 minutes ago". */
export function ago(t: number, now = Date.now()) {
  const s = Math.max(0, Math.round((now - t) / 1000));
  if (s < 45) return "just now";
  const m = Math.round(s / 60);
  if (m < 60) return `${m} minute${m === 1 ? "" : "s"} ago`;
  const h = Math.round(m / 60);
  if (h < 24) return `${h} hour${h === 1 ? "" : "s"} ago`;
  const d = Math.round(h / 24);
  return `${d} day${d === 1 ? "" : "s"} ago`;
}

/** The time now, ticking while shown, so "2 minutes ago" stays true. */
function useNow() {
  const now = signal(Date.now());
  const timer = setInterval(() => now.set(Date.now()), 30_000);
  cleanup(() => clearInterval(timer));
  return now;
}

/** The library's size: "906 bookmarks, 5 collections". */
const librarySize = () => {
  const n = countFor({ kind: "all" });
  const c = collections().length;
  return `${n} bookmark${n === 1 ? "" : "s"}, ${c} collection${c === 1 ? "" : "s"}`;
};

/** The sync's last word, for the rows that report it. */
const lastSyncText = (now: number) => {
  if (syncing()) return "Syncing…";
  if (offline()) return "Offline";
  if (syncError()) return syncError();
  const t = lastSynced();
  return t ? ago(t, now) : "Not yet";
};

/** The Mac's Connection pane: the server and token, then the library and its sync. */
function ConnectionPane(props: { onReconnect: () => void }) {
  const c = useConnection(props.onReconnect);
  const now = useNow();
  let tokenInput: UiInputRef | null = null;
  const rowField = (id: "server" | "token", placeholder: string) => (
    <UiInput
      size="sm"
      invalid={c.wrong() === id}
      testID={id}
      accessibilityLabel={id === "server" ? "Address" : "Token"}
      value={id === "server" ? c.server() : c.token()}
      placeholder={placeholder}
      autoCapitalize="none"
      autoCorrect={false}
      keyboardType={id === "server" ? "url" : "default"}
      returnKeyType={id === "server" ? "next" : "go"}
      ref={(r) => {
        if (id === "token") tokenInput = r;
      }}
      masked={id === "token"}
      onChange={({ value }) => c.type(id, value)}
      onSubmit={() =>
        id === "server" ? tokenInput?.focus() : void c.connect(() => tokenInput?.blur())
      }
      class="my-1.5 flex-1"
    />
  );
  return (
    <>
      <Group title="Server">
        <Row label="Address" first>
          {rowField("server", "https://lofu.example.com")}
        </Row>
        <Row label="Token">{rowField("token", "lofu_…")}</Row>
        <View class="flex-row items-center gap-3 border-t border-group-edge px-3.5 py-2">
          <Text
            testID={c.error() ? "settings-error" : undefined}
            class={c.error() ? "flex-1 text-stamp" : "flex-1 text-ink-soft"}
            style={{ fontSize: 12.5, lineHeight: 17 }}
          >
            {c.error() || "The lofu server on your network or tailnet."}
          </Text>
          <UiButton
            variant="outline"
            size="sm"
            testID="connect"
            loading={c.busy()}
            disabled={!c.edited()}
            onPress={() => void c.connect(() => tokenInput?.blur())}
          >
            {c.busy() ? "Connecting…" : "Connect"}
          </UiButton>
        </View>
      </Group>
      <Group>
        <Row label="Library" first>
          <Value testID="settings-library">{librarySize()}</Value>
        </Row>
        <Row label="Waiting to send">
          <Value testID="settings-waiting">{String(outbox().length)}</Value>
        </Row>
        <ActionItem title="Last synced" note={lastSyncText(now())} noteTestID="settings-synced">
          <SyncButton />
        </ActionItem>
      </Group>
      <Group>
        <SignOutItem first />
      </Group>
    </>
  );
}

/**
 * A setting that is something to do: what it is, a line about it, and its
 * button at the end. The Mac's groups and the phone's cards both have it,
 * each in its own type and rules. Red is the destructive buttons' alone.
 */
function ActionItem(props: {
  title: string;
  note: string;
  noteTestID?: string;
  first?: boolean;
  /** In a phone's card, which pads its rows itself. */
  phone?: boolean;
  children: JSX.Element;
}) {
  return (
    <>
      <If when={!props.first}>
        <View class={props.phone ? "h-px bg-rule-soft" : "h-px bg-group-edge"} />
      </If>
      {/* Its edge, drawn by none of its looks here, takes a point: the text
          keeps to the other rows' line. */}
      <Item size="sm" class={props.phone ? "-mx-px px-0 py-3" : "px-[13px] py-2"}>
        <ItemContent class="gap-0.5">
          <ItemTitle>
            <Text class="text-ink" style={{ fontSize: props.phone ? 17 : body, fontWeight: "400" }}>
              {props.title}
            </Text>
          </ItemTitle>
          <ItemDescription>
            <Text
              testID={props.noteTestID}
              class="text-ink-soft"
              style={
                props.phone ? { fontSize: 13, lineHeight: 18 } : { fontSize: 12, lineHeight: 16 }
              }
            >
              {props.note}
            </Text>
          </ItemDescription>
        </ItemContent>
        <ItemActions>{props.children}</ItemActions>
      </Item>
    </>
  );
}

function SyncButton() {
  return (
    <UiButton
      variant="outline"
      size="sm"
      testID="settings-sync"
      disabled={syncing()}
      onPress={() => void sync()}
    >
      Sync Now
    </UiButton>
  );
}

/** This device, in the words of its settings. */
const here = platform.os === "macos" ? "this Mac" : "this device";

/**
 * Signing out, apart from the rows that change nothing for good. Its button
 * spins while what's waiting is sent, which comes before the question.
 */
function SignOutItem(props: { first?: boolean; phone?: boolean; onSignedOut?: () => void }) {
  const leaving = signal(false);
  const leave = async () => {
    if (leaving()) return;
    leaving.set(true);
    try {
      if (await signOut()) props.onSignedOut?.();
    } finally {
      leaving.set(false);
    }
  };
  return (
    <ActionItem
      title="Sign out"
      note={`Removes your library from ${here}. It stays on the server.`}
      first={props.first}
      phone={props.phone}
    >
      <UiButton
        variant="destructive"
        size="sm"
        icon="log-out"
        testID="settings-sign-out"
        loading={leaving()}
        onPress={() => void leave()}
      >
        Sign Out…
      </UiButton>
    </ActionItem>
  );
}

/** A titled group of rows on a rounded panel, with a note under it. */
function Group(props: { title?: string; footer?: JSX.Element; children: JSX.Element }) {
  return (
    <View class="gap-1.5">
      <If when={props.title}>
        <Text class="pl-2.5 text-ink" style={{ fontSize: 13, fontWeight: "600" }}>
          {props.title}
        </Text>
      </If>
      <View
        class="overflow-hidden rounded-[10px] border border-group-edge bg-group-fill"
        style={{ borderCurve: "continuous" }}
      >
        {props.children}
      </View>
      <If when={props.footer}>
        <View style={{ paddingHorizontal: 10, paddingTop: 2 }}>{props.footer}</View>
      </If>
    </View>
  );
}

/** A note under a group. */
function Note(props: { children: string }) {
  return (
    <Text class="text-ink-soft" style={{ fontSize: 12, lineHeight: 16 }}>
      {props.children}
    </Text>
  );
}

/** A row's value: plain, muted text on its right. */
function Value(props: { children: string; testID?: string }) {
  return (
    <Text testID={props.testID} class="truncate text-ink-soft" style={{ fontSize: body }}>
      {props.children}
    </Text>
  );
}

/** A row of a group: its name on the left, its control on the right. */
function Row(props: { label: string; first?: boolean; children: JSX.Element }) {
  return (
    <View
      class={`flex-row items-center gap-3 border-group-edge px-3.5 ${props.first ? "" : "border-t"}`}
      style={{ minHeight: 37 }}
    >
      <Text class="text-ink" style={{ fontSize: body, minWidth: 72 }}>
        {props.label}
      </Text>
      <View class="flex-1 flex-row items-center justify-end">{props.children}</View>
    </View>
  );
}

/** `short`: what the pop-up button shows of it, when its menu item says more. */
type Option<T extends string> = { value: T; label: string; short?: string };

/**
 * One of a few choices: a pop-up button whose system menu has them all, the
 * current one checked (the Mac); the web's dialog has a row each (`Choices`).
 */
function PopUp<T extends string>(props: {
  testID: string;
  label: string;
  options: () => Option<T>[];
  value: () => T;
  onChange: (v: T) => void;
}) {
  let ref: ViewRef | undefined;
  const current = () => props.options().find((o) => o.value === props.value());
  return (
    <Button
      ref={(r) => {
        ref = r;
      }}
      testID={props.testID}
      accessibilityLabel={`${props.label}: ${current()?.short ?? current()?.label ?? ""}`}
      onPress={async () => {
        const m = await ref?.measure();
        await Menu.popup(
          props.options().map((o) => ({
            label: o.label,
            checked: o.value === props.value(),
            onSelect: () => props.onChange(o.value),
          })),
          m ? { x: m.pagePosition.x, y: m.pagePosition.y + m.bounds.size.height + 4 } : undefined,
        );
      }}
      class={`flex-row items-center gap-1.5 rounded-[7px] bg-control py-1 pr-1.5 pl-2.5 active:opacity-60 ${focusRing}`}
    >
      <Text class="text-ink" style={{ fontSize: 13.5 }}>
        {current()?.short ?? current()?.label ?? ""}
      </Text>
      <Icon name="upDown" size={11} />
    </Button>
  );
}

/** The choices as rows of their group, the current one checked (the web's dialog). */
function Choices<T extends string>(props: {
  /** What screen readers call the set. */
  label: string;
  id: (v: T) => string;
  options: () => Option<T>[];
  value: () => T;
  onChange: (v: T) => void;
}) {
  return (
    <RadioGroup accessibilityLabel={props.label}>
      <Each of={props.options()} key={(o) => o.value}>
        {(o, i) => (
          <Radio
            testID={props.id(o().value)}
            accessibilityLabel={o().label}
            checked={props.value() === o().value}
            onChange={() => props.onChange(o().value)}
            class={`flex-row items-center gap-3 border-group-edge px-3.5 active:opacity-60 ${focusRing} ${
              i() === 0 ? "" : "border-t"
            }`}
            style={{ minHeight: 44 }}
          >
            <Text class="flex-1 text-ink" style={{ fontSize: body }}>
              {o().label}
            </Text>
            <If when={props.value() === o().value}>
              <Icon name="check" size={15} class="tint-stamp" />
            </If>
          </Radio>
        )}
      </Each>
    </RadioGroup>
  );
}

/** What a tap on a bookmark opens: the long names (the Mac's menu) and the short (a phone's row). */
const openInOptions = (): Option<OpenIn>[] => {
  const label: Record<OpenIn, string> = {
    reader: "Reader, with highlights",
    app: hasBrowser ? "Original page, in lofu" : "Original page, in a new tab",
    browser: "Original page, in your browser",
  };
  return openWays().map((w) => ({ value: w.id, label: label[w.id], short: w.short }));
};
const setOpenIn = (v: OpenIn) => setPrefs({ openIn: v });

/** What a tap on a bookmark opens (`openBookmark`); its menu offers the others. */
function OpeningBookmarks() {
  const value = () => prefs().openIn;
  const options = () => openInOptions().map((o) => ({ ...o, short: undefined }));
  return (
    <Group
      title="Opening bookmarks"
      footer={
        popUps ? undefined : <Note>What a tap on a bookmark opens. Its menu has the others.</Note>
      }
    >
      <If
        when={popUps}
        else={
          <Choices
            label="Open bookmarks in"
            id={(v) => `open-in-${v}`}
            options={options}
            value={value}
            onChange={setOpenIn}
          />
        }
      >
        <Row label="Open bookmarks in" first>
          <PopUp
            testID="open-in"
            label="Open bookmarks in"
            options={options}
            value={value}
            onChange={setOpenIn}
          />
        </Row>
      </If>
    </Group>
  );
}

/** Adding and taking off the sites whose bookmarks open as the page itself (`lib/sites.ts`). */
function useSites() {
  const draft = signal("");
  const error = signal("");
  const busy = signal(false);
  const save = async (list: string[]) => {
    busy.set(true);
    error.set("");
    try {
      await setSites(list);
      return true;
    } catch (e) {
      error.set((e as Error).message);
      return false;
    } finally {
      busy.set(false);
    }
  };
  const add = async () => {
    if (busy() || !draft().trim()) return;
    const site = siteDomain(draft());
    if (!site) {
      error.set("Type a site as example.com, or paste an address on it.");
      return;
    }
    if (skipDomains().includes(site) || (await save([...skipDomains(), site]))) draft.set("");
  };
  const remove = (site: string) => void save(skipDomains().filter((d) => d !== site));
  return { draft, error, busy, add, remove };
}

/** Takes a site off the list: at once, since adding it again undoes it. */
function RemoveSite(props: { site: string; disabled: boolean; onPress: () => void }) {
  return (
    <UiButton
      variant="outline"
      size="xs"
      iconOnly
      icon="minus"
      testID={`sites-remove-${props.site}`}
      accessibilityLabel={`Remove ${props.site}`}
      disabled={props.disabled}
      onPress={props.onPress}
    />
  );
}

/**
 * Sites whose bookmarks open as the page itself, with no reader: the server
 * doesn't read them. A row each, with a button that takes it off, and a last
 * row that adds one.
 */
function OpenAsPages() {
  const s = useSites();
  return (
    <Group
      title="Open as web pages"
      footer={
        <Text
          testID={s.error() ? "sites-error" : undefined}
          class={s.error() ? "text-stamp" : "text-ink-soft"}
          style={{ fontSize: 12, lineHeight: 16 }}
        >
          {s.error() ||
            "Bookmarks from these sites open as the page itself. The server doesn't read them."}
        </Text>
      }
    >
      <Each of={skipDomains()} key={(d) => d}>
        {(site, i) => (
          <Row label={site()} first={i() === 0}>
            <RemoveSite site={site()} disabled={s.busy()} onPress={() => s.remove(site())} />
          </Row>
        )}
      </Each>
      <Row label="Add a site" first={!skipDomains().length}>
        <View class="flex-1 flex-row items-center justify-end gap-2">
          <UiInput
            size="sm"
            invalid={!!s.error()}
            testID="sites-new"
            accessibilityLabel="Add a site"
            value={s.draft()}
            placeholder="example.com"
            autoCapitalize="none"
            autoCorrect={false}
            keyboardType="url"
            returnKeyType="done"
            onChange={({ value }) => {
              s.draft.set(value);
              s.error.set("");
            }}
            onSubmit={() => void s.add()}
            class="my-1.5 flex-1"
          />
          <UiButton
            variant="outline"
            size="sm"
            testID="sites-add"
            disabled={s.busy() || !s.draft().trim()}
            onPress={() => void s.add()}
          >
            Add
          </UiButton>
        </View>
      </Row>
    </Group>
  );
}

/** The clock of the times shown, each choice with a time on it. */
const timeOptions = (): Option<TimeFormat>[] => {
  const sample = new Date(2000, 0, 1, 15, 43);
  const names: [TimeFormat, string][] = [
    ["system", "System"],
    ["12h", "12-hour"],
    ["24h", "24-hour"],
  ];
  return names.map(([value, name]) => ({
    value,
    label: `${name} (${timeOfDay(sample, value)})`,
    short: name,
  }));
};
const setTimeFormat = (v: TimeFormat) => setPrefs({ timeFormat: v });

/**
 * The clock of the times shown (a bookmark saved today, a recent search):
 * the system's, or one of its own.
 */
function DatesAndTimes() {
  return (
    <Group title="Dates and times">
      <If
        when={popUps}
        else={
          <Choices
            label="Time format"
            id={(v) => `time-format-${v}`}
            options={timeOptions}
            value={timeFormat}
            onChange={setTimeFormat}
          />
        }
      >
        <Row label="Time format" first>
          <PopUp
            testID="time-format"
            label="Time format"
            options={timeOptions}
            value={timeFormat}
            onChange={setTimeFormat}
          />
        </Row>
      </If>
    </Group>
  );
}

const megabytes = (n: number) =>
  n < 1 << 20 ? `${Math.max(1, Math.round(n / 1024))} KB` : `${(n / (1 << 20)).toFixed(1)} MB`;

/**
 * What is kept on the device for reading offline (`lib/articles.ts`): which
 * articles are fetched ahead, how many are here and the room they take,
 * and fetching them now (before a flight) or letting them go.
 */
function useOffline() {
  const bytes = signal(0);
  // Measured again as articles come and go.
  effect(() => {
    keptCount();
    if (downloading()) return;
    untracked(() => void keptBytes().then((n) => bytes.set(n)));
  });
  const removing = signal(false);
  const status = () => {
    const d = downloading();
    if (d) return `Downloading ${d.done} of ${d.total}…`;
    const n = keptCount();
    if (!n) return "No articles yet";
    return `${n} article${n === 1 ? "" : "s"}, ${megabytes(bytes())}`;
  };
  const remove = async () => {
    const n = keptCount();
    const { action } = await AlertDialog.show({
      title: `Remove ${n} article${n === 1 ? "" : "s"} from ${here}?`,
      description:
        keepMode() === "opened"
          ? "They're downloaded again when you open them."
          : "They're downloaded again when you open them, and as you chose after the next sync.",
      actions: [
        { id: "remove", label: "Remove", role: "destructive" },
        { id: "cancel", label: "Cancel", role: "cancel" },
      ],
    });
    if (action !== "remove" || removing()) return;
    removing.set(true);
    try {
      await clearArticles();
      feel.remove();
    } finally {
      removing.set(false);
    }
  };
  const options = (): Option<KeepMode>[] =>
    keepModes.map((m) => ({ value: m.mode, label: m.label }));
  const set = (mode: KeepMode) => {
    setKeepMode(mode);
    void prefetchArticles(bookmarks());
  };
  const canDownload = () => !downloading() && !offline() && keepMode() !== "opened";
  const download = () => void prefetchArticles(bookmarks(), true);
  return { status, remove, removing, options, set, canDownload, download };
}

function OfflineReading() {
  const o = useOffline();
  return (
    <>
      <Group
        title="Reading offline"
        footer={
          <Note>
            Articles you open are kept too, with their pictures, so they open without the server.
          </Note>
        }
      >
        <If
          when={popUps}
          else={
            <Choices
              label="Download ahead"
              id={(v) => `keep-${v}`}
              options={o.options}
              value={keepMode}
              onChange={o.set}
            />
          }
        >
          <Row label="Download ahead" first>
            <PopUp
              testID="keep"
              label="Download ahead"
              options={o.options}
              value={keepMode}
              onChange={o.set}
            />
          </Row>
        </If>
        <DownloadItem o={o} />
      </Group>
      <Group>
        <RemoveDownloadsItem o={o} first />
      </Group>
    </>
  );
}

type Offline = ReturnType<typeof useOffline>;

/** What is kept here, how far a download is, and fetching the rest now. */
function DownloadItem(props: { o: Offline; phone?: boolean }) {
  return (
    <ActionItem
      title={`On ${here}`}
      note={props.o.status()}
      noteTestID="offline-status"
      phone={props.phone}
    >
      <UiButton
        variant="outline"
        size="sm"
        icon="download"
        testID="offline-download"
        loading={!!downloading()}
        disabled={!downloading() && !props.o.canDownload()}
        onPress={props.o.download}
      >
        Download Now
      </UiButton>
    </ActionItem>
  );
}

/** Letting go of everything kept for reading offline, once confirmed. */
function RemoveDownloadsItem(props: { o: Offline; first?: boolean; phone?: boolean }) {
  return (
    <ActionItem
      title="Remove downloads"
      note="Articles download again when you open them."
      first={props.first}
      phone={props.phone}
    >
      <UiButton
        variant="destructive"
        size="sm"
        icon="trash-2"
        testID="offline-remove"
        loading={props.o.removing()}
        disabled={!!downloading() || keptCount() === 0}
        onPress={() => void props.o.remove()}
      >
        Remove…
      </UiButton>
    </ActionItem>
  );
}

// ---------------------------------------------------------------------------
// Phones: Settings as a sheet, with Done, and pages of its own.
// ---------------------------------------------------------------------------

/**
 * Asks for one of a few choices: the system's menu from the row on iOS, an
 * action sheet elsewhere. Resolves with the one chosen, or null.
 */
async function choose<T extends string>(
  title: string,
  options: Option<T>[],
  value: T,
  at?: { x: number; y: number },
): Promise<T | null> {
  if (systemMenus) {
    const id = await systemMenu(
      title,
      options.map((o) => ({ id: o.value, title: o.label, checked: o.value === value })),
      at,
    );
    return (id as T | null) ?? null;
  }
  const { action } = await AlertDialog.show({
    title,
    presentation: platform.os === "web" ? "alert" : "actionSheet",
    closeOnBackdropPress: true,
    closeOnEscape: true,
    actions: [
      ...options.map((o) => ({ id: o.value as string, label: o.label })),
      { id: "cancel", label: "Cancel", role: "cancel" as const },
    ],
  });
  return action == null || action === "cancel" ? null : (action as T);
}

/** A section of the phone's Settings: its heading, its card of rows and a note. */
function Section(props: { title?: string; note?: string; children: JSX.Element }) {
  return (
    <View class="gap-2">
      <If when={props.title}>
        <Text class="pl-5 text-ink-faint" style={{ fontSize: 15, fontWeight: "600" }}>
          {props.title}
        </Text>
      </If>
      <View
        class="overflow-hidden rounded-[24px] bg-card px-5"
        style={{ borderCurve: "continuous" }}
      >
        {props.children}
      </View>
      <If when={props.note}>
        <Text class="px-5 text-ink-faint" style={{ fontSize: 13, lineHeight: 18 }}>
          {props.note}
        </Text>
      </If>
    </View>
  );
}

/** A row of the phone's card: a name, a value, a choice or an action. */
function PhoneRow(props: {
  label: string;
  first?: boolean;
  value?: string;
  /** A pop-up: the value with its arrows, a menu on press. */
  popUp?: boolean;
  /** Goes to a page of its own: a chevron. */
  chevron?: boolean;
  testID?: string;
  onPress?: (e?: PressEvent) => void;
}) {
  const content = () => (
    <>
      <Text class="flex-1 text-ink" style={{ fontSize: 17 }}>
        {props.label}
      </Text>
      <If when={props.value !== undefined}>
        <Text
          class={`shrink truncate ${props.popUp ? "text-ink-soft" : "text-ink-faint"}`}
          style={{ fontSize: 17, maxWidth: 230 }}
        >
          {props.value}
        </Text>
      </If>
      <If when={props.popUp}>
        <Icon name="upDown" size={12} class="tint-ink-soft" />
      </If>
      <If when={props.chevron}>
        <Icon name="chevron" size={13} class="tint-ink-faint" />
      </If>
    </>
  );
  const cls = () =>
    `flex-row items-center gap-1.5 ${props.first ? "" : "border-t border-rule-soft"}`;
  return (
    <If
      when={props.onPress}
      else={
        <View class={cls()} style={{ minHeight: 53 }}>
          {content()}
        </View>
      }
    >
      <View
        role="button"
        testID={props.testID}
        accessibilityLabel={props.value ? `${props.label}: ${props.value}` : props.label}
        onPress={(e) => props.onPress?.(e)}
        class={`${cls()} active:opacity-60 ${focusRing}`}
        style={{ minHeight: 53 }}
      >
        {content()}
      </View>
    </If>
  );
}

type PhonePage = "main" | "sites" | "connection";

/**
 * A phone's Settings, in a sheet: Connection (the server, Sync Now, Sign
 * Out), Reading (how bookmarks open, the clock, the sites opened as pages),
 * Offline Reading and the app's version. Changing the server or token, and
 * the sites, are pages of the sheet's own.
 */
export function PhoneSettings(props: { onClose: () => void; onReconnect: () => void }) {
  const page = signal<PhonePage>("main");
  return (
    <View class="flex-1 bg-paper">
      {() => {
        switch (page()) {
          case "connection":
            return (
              <>
                <SheetHeader title="Connection" onCancel={() => page.set("main")} />
                <Connect
                  onCancel={() => page.set("main")}
                  onDone={() => {
                    props.onClose();
                    props.onReconnect();
                  }}
                />
              </>
            );
          case "sites":
            return (
              <>
                <SheetHeader title="Open as Web Pages" onBack={() => page.set("main")} />
                <PhoneSites />
              </>
            );
          default:
            return (
              <>
                <SheetHeader
                  title="Settings"
                  confirm={{
                    label: "Done",
                    tinted: true,
                    testID: "settings-done",
                    onPress: props.onClose,
                  }}
                />
                <PhoneSettingsMain onPage={(p) => page.set(p)} onSignedOut={props.onClose} />
              </>
            );
        }
      }}
    </View>
  );
}

function PhoneSettingsMain(props: { onPage: (p: PhonePage) => void; onSignedOut: () => void }) {
  const login = signal({ server: "", token: "" });
  void loadSettings()
    .then((s) => login.set(s))
    .catch(() => {});
  const now = useNow();
  const off = onDisk ? useOffline() : null;
  const at = (e?: PressEvent) => e?.pagePosition;
  const shown = <T extends string>(opts: Option<T>[], v: T) => {
    const o = opts.find((x) => x.value === v);
    return o?.short ?? o?.label ?? "";
  };
  return (
    <Scroll class="flex-1" contentStyle={{ paddingHorizontal: 16, paddingBottom: 40 }}>
      <View class="gap-6 pt-2">
        <Section title="Connection">
          <PhoneRow first label="Server" value={login().server.replace(/^https?:\/\//, "")} />
          <PhoneRow label="Token" value={login().token ? `${login().token.slice(0, 9)}…` : ""} />
          <PhoneRow
            chevron
            label="Change Server or Token…"
            testID="settings-change-connection"
            onPress={() => props.onPage("connection")}
          />
          <ActionItem phone title="Last synced" note={lastSyncText(now())}>
            <SyncButton />
          </ActionItem>
        </Section>
        <Section title="Reading">
          <PhoneRow
            first
            popUp
            label="Open bookmarks in"
            testID="open-in"
            value={shown(openInOptions(), prefs().openIn)}
            onPress={(e) =>
              void choose("Open bookmarks in", openInOptions(), prefs().openIn, at(e)).then(
                (v) => v && setOpenIn(v),
              )
            }
          />
          <PhoneRow
            popUp
            label="Time format"
            testID="time-format"
            value={shown(timeOptions(), timeFormat())}
            onPress={(e) =>
              void choose("Time format", timeOptions(), timeFormat(), at(e)).then(
                (v) => v && setTimeFormat(v),
              )
            }
          />
          <PhoneRow
            chevron
            label="Open as web pages"
            testID="settings-sites"
            value={String(skipDomains().length)}
            onPress={() => props.onPage("sites")}
          />
        </Section>
        <If when={off}>
          {(o) => (
            <Section
              title="Offline Reading"
              note="Articles you open are always kept. Pictures are kept beside them."
            >
              <PhoneRow
                first
                popUp
                label="Keep"
                testID="keep"
                value={shown(o().options(), keepMode())}
                onPress={(e) =>
                  void choose("Keep", o().options(), keepMode(), at(e)).then((v) => v && o().set(v))
                }
              />
              <DownloadItem phone o={o()} />
              <RemoveDownloadsItem phone o={o()} />
            </Section>
          )}
        </If>
        <Section>
          <SignOutItem first phone onSignedOut={props.onSignedOut} />
        </Section>
        <Section>
          <PhoneRow first label="Version" value={appInfo().version ?? ""} />
        </Section>
      </View>
    </Scroll>
  );
}

/** The phone's page of sites opened as pages: a field that adds one, then the list. */
function PhoneSites() {
  const s = useSites();
  return (
    <Scroll
      class="flex-1"
      keyboardShouldPersistTaps="handled"
      contentStyle={{ paddingHorizontal: 16, paddingBottom: 40 }}
    >
      <View class="gap-6 pt-2">
        <View class="gap-2">
          <View
            class="flex-row items-center rounded-[24px] bg-card px-5"
            style={{ borderCurve: "continuous", minHeight: 52 }}
          >
            <Input
              testID="sites-new"
              value={s.draft()}
              placeholder="example.com"
              autoCapitalize="none"
              autoCorrect={false}
              keyboardType="url"
              returnKeyType="done"
              onChange={({ value }) => {
                s.draft.set(value);
                s.error.set("");
              }}
              onSubmit={() => void s.add()}
              class="flex-1 text-ink placeholder:text-ink-faint"
              style={{ height: 52, fontSize: 17 }}
            />
            <UiButton
              variant="outline"
              size="sm"
              testID="sites-add"
              disabled={s.busy() || !s.draft().trim()}
              onPress={() => void s.add()}
            >
              Add
            </UiButton>
          </View>
          <Text
            testID={s.error() ? "sites-error" : undefined}
            class={`px-5 ${s.error() ? "text-stamp" : "text-ink-faint"}`}
            style={{ fontSize: 13, lineHeight: 18 }}
          >
            {s.error() ||
              "Their bookmarks open as the page in the app, and the server doesn't read them. A site taken off the list is read again."}
          </Text>
        </View>
        <If when={skipDomains().length}>
          <View
            class="overflow-hidden rounded-[24px] bg-card px-5"
            style={{ borderCurve: "continuous" }}
          >
            <Each of={skipDomains()} key={(d) => d}>
              {(site, i) => (
                <View
                  class={`flex-row items-center gap-3 ${i() === 0 ? "" : "border-t border-rule-soft"}`}
                  style={{ minHeight: 53 }}
                >
                  <Text class="flex-1 truncate text-ink" style={{ fontSize: 17 }}>
                    {site()}
                  </Text>
                  <RemoveSite site={site()} disabled={s.busy()} onPress={() => s.remove(site())} />
                </View>
              )}
            </Each>
          </View>
        </If>
      </View>
    </Scroll>
  );
}
