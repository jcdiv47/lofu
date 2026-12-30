import {
  appInfo,
  batch,
  cleanup,
  effect,
  Image,
  type JSX,
  keyboardFrame,
  platform,
  Scroll,
  signal,
  Text,
  untracked,
  View,
  type ViewRef,
} from "nsh";
import { isAvailable as desktopApp } from "nsh/desktop";
import {
  Button,
  Card,
  Field,
  FieldDescription,
  FieldError,
  FieldGroup,
  FieldLabel,
  FieldTitle,
  Input,
  type InputRef,
  RadioGroup,
  RadioGroupItem,
  Select,
  Tabs,
  TabsContent,
  TabsList,
  TabsTrigger,
} from "nsh-ui";
import logo from "../assets/logo.png";
import { showAlert } from "../components/Alert";
import { SheetHeader } from "../components/Sheet";
import { Icon, type IconName } from "../components/ui";
import { hasBrowser, openWays } from "../lib/actions";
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

  /** The token's field: it lets go of the keyboard before the form goes. */
  const tokenField = signal<InputRef | undefined>(undefined);
  const connect = async () => {
    if (busy()) return;
    const s = { server: normalizeServer(server()), token: token().trim() };
    if (!/^https?:\/\//.test(s.server)) {
      feel.failed();
      error.set("The address starts with https:// (or http:// on your own network).");
      return;
    }
    if (!s.token) {
      feel.failed();
      error.set(`Paste a token from “${TOKEN_COMMAND}” on the server.`);
      return;
    }
    busy.set(true);
    error.set("");
    try {
      await api.check(s);
      await saveSettings(s);
      feel.done();
      untracked(tokenField)?.blur();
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
  return { server, token, tokenField, error, busy, connect, edited };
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

/** The server address and the token, as fields that connect on Return. */
function ConnectionFields(props: { c: ReturnType<typeof useConnection> }) {
  const c = props.c;
  return (
    <FieldGroup>
      <Field>
        <FieldLabel>Server address</FieldLabel>
        <Input
          testID="server"
          accessibilityLabel="Server address"
          value={c.server()}
          placeholder="https://lofu.example.com"
          autoCapitalize="none"
          autoCorrect={false}
          keyboardType="url"
          // Return moves from the address to the token, and connects from there.
          returnKeyType="next"
          onChange={({ value }) => {
            c.server.set(value);
            c.error.set("");
          }}
          onSubmit={() => c.tokenField()?.focus()}
        />
      </Field>
      <Field>
        <FieldLabel>API token</FieldLabel>
        <Input
          testID="token"
          accessibilityLabel="API token"
          ref={(r) => c.tokenField.set(r)}
          // The token is a password: never shown, on first launch either.
          masked
          value={c.token()}
          placeholder="lofu_…"
          autoCapitalize="none"
          autoCorrect={false}
          returnKeyType="go"
          onChange={({ value }) => {
            c.token.set(value);
            c.error.set("");
          }}
          onSubmit={() => void c.connect()}
        />
        {/* The command on a line of its own: a press-and-hold or a drag selects it whole, to copy. */}
        <FieldDescription>
          {`Make a token on the server with${
            platform.os === "ios" ? " (the share extension uses this login too):" : ":"
          }`}
        </FieldDescription>
        <Text
          testID="token-command"
          class="text-muted-foreground"
          style={{ fontFamily: fonts.mono, fontSize: 12, lineHeight: 18, userSelect: "text" }}
        >
          {TOKEN_COMMAND}
        </Text>
      </Field>
    </FieldGroup>
  );
}

/**
 * Connecting to a server: the whole window on first launch (and after Sign
 * Out), and the phone's "Change Server or Token…". The Mac centres the
 * mascot and the name over the form; a phone has them down its left.
 */
export function Connect(props: { onDone: () => void; first?: boolean }) {
  const c = useConnection(props.onDone);
  const touch = !desktopApp;

  // First launch on a small phone: iOS scrolls the field being typed in
  // above the keyboard, and Connect under it stayed behind the keyboard.
  // It's kept in view while the keyboard is up.
  let connectButton: ViewRef | undefined;
  effect(() => {
    if (keyboardFrame().height > 0) untracked(() => connectButton?.reveal({ vertical: "nearest" }));
  });

  const heading = () =>
    touch ? (
      <View class="gap-3">
        <Logo size={72} />
        <Wordmark size={44} />
        <Text
          class="text-muted-foreground"
          style={{ fontFamily: fonts.serif, fontSize: 19, lineHeight: 26, maxWidth: 270 }}
        >
          Read what you save, on your own server.
        </Text>
      </View>
    ) : (
      <View class="items-center">
        <Logo size={84} />
        <Text
          class="mt-4 text-foreground"
          style={{ fontFamily: fonts.serif, fontSize: 34, fontWeight: "700", lineHeight: 40 }}
        >
          lofu
        </Text>
        <Text
          class="mt-3 text-center text-muted-foreground"
          style={{ fontSize: 13, lineHeight: 18 }}
        >
          Connect to your lofu server to read your bookmarks here.
        </Text>
      </View>
    );

  return (
    <View desktop={{ windowDrag: true }} class="flex-1 bg-background">
      {/* Scrolls on phones so Connect stays above the keyboard; a tap
          outside the fields or a drag puts the keyboard away. */}
      <Scroll
        class="flex-1"
        keyboardDismissMode="on-drag"
        keyboardShouldPersistTaps="handled"
        contentStyle={{
          flexGrow: 1,
          alignItems: "center",
          justifyContent: props.first ? "center" : "flex-start",
          paddingHorizontal: touch ? 20 : 24,
          paddingTop: 24,
          paddingBottom: keyboardFrame().height + 24,
        }}
      >
        <View class="w-full gap-6" style={{ maxWidth: touch ? 440 : 360 }}>
          <If when={props.first}>{heading()}</If>
          <ConnectionFields c={c} />
          {/*
            Where the server's answer goes when it refuses: two lines kept for
            it (the longest the form sets), empty or not. The answer comes
            seconds after Connect is pressed; given room only then, it pushed
            Connect and the centred form under the pointer.
          */}
          <View style={{ minHeight: 38 }}>
            <FieldError testID="settings-error">{c.error() || null}</FieldError>
          </View>
          <Button
            testID="connect"
            size="lg"
            ref={(r) => {
              connectButton = r;
            }}
            loading={c.busy()}
            onPress={() => void c.connect()}
          >
            {c.busy() ? "Connecting…" : "Connect"}
          </Button>
        </View>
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
    <View class="min-h-0 shrink bg-background">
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
        class="shrink gap-0"
      >
        <View
          desktop={{ windowDrag: true }}
          class="items-center border-b border-border px-4 pt-3 pb-3"
        >
          <TabsList accessibilityLabel="Settings">
            <Each of={tabs()} key={(t) => t.id}>
              {(t) => (
                <TabsTrigger value={t().id} testID={`settings-tab-${t().id}`} class="px-3">
                  <Icon name={t().icon} size={16} />
                  {t().label}
                </TabsTrigger>
              )}
            </Each>
          </TabsList>
        </View>
        {/* Taller than a short window: the pane scrolls under its tabs. */}
        <Scroll class="shrink" keyboardShouldPersistTaps="handled" contentClass="px-6 pt-5 pb-6">
          <TabsContent value="connection" class="gap-5">
            <ConnectionPane onReconnect={props.onReconnect} />
          </TabsContent>
          <TabsContent value="reading" class="gap-5">
            <OpeningBookmarks rows={!desktopApp} />
            <OpenAsPages title="Open as web pages" />
            <DatesAndTimes rows={!desktopApp} />
          </TabsContent>
          <TabsContent value="offline" class="gap-5">
            <OfflineReading rows={!desktopApp} />
          </TabsContent>
          <If when={props.onDone}>
            <View class="flex-row justify-end pt-5">
              <Button testID="settings-done" onPress={() => props.onDone?.()}>
                Done
              </Button>
            </View>
          </If>
        </Scroll>
      </Tabs>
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

/** The library's size and how its sync goes, which both layouts report. */
function LibraryRows() {
  const now = useNow();
  return (
    <>
      <Row label="Library">
        <Value testID="settings-library">{librarySize()}</Value>
      </Row>
      <Row label="Waiting to send">
        <Value testID="settings-waiting">{String(outbox().length)}</Value>
      </Row>
      <Row label="Last synced">
        <Value testID="settings-synced">{lastSyncText(now())}</Value>
      </Row>
    </>
  );
}

function SyncButton() {
  return (
    <Button
      variant="outline"
      testID="settings-sync"
      disabled={syncing()}
      onPress={() => void sync()}
    >
      Sync Now
    </Button>
  );
}

function SignOutButton(props: { onSignedOut?: () => void }) {
  return (
    <Button
      variant="outline"
      testID="settings-sign-out"
      labelClass="text-destructive"
      onPress={() =>
        void signOut().then((out) => {
          if (out) props.onSignedOut?.();
        })
      }
    >
      Sign Out…
    </Button>
  );
}

/** The Connection pane: the server and token, then the library and its sync. */
function ConnectionPane(props: { onReconnect: () => void }) {
  const c = useConnection(props.onReconnect);
  return (
    <>
      <Group title="Server">
        <View class="gap-4 p-4">
          <ConnectionFields c={c} />
          <FieldError testID="settings-error">{c.error() || null}</FieldError>
          <View class="flex-row justify-end">
            <Button
              testID="connect"
              loading={c.busy()}
              disabled={!c.edited()}
              onPress={() => void c.connect()}
            >
              {c.busy() ? "Connecting…" : "Connect"}
            </Button>
          </View>
        </View>
      </Group>
      <Group>
        <LibraryRows />
        <Actions>
          <SyncButton />
          <SignOutButton />
        </Actions>
      </Group>
    </>
  );
}

/** A titled group of rows on a card, with a note under it. */
function Group(props: { title?: string; footer?: JSX.Element; children: JSX.Element }) {
  return (
    <View class="gap-2">
      <If when={props.title}>
        <Text class="px-4 text-foreground" style={{ fontSize: 13, fontWeight: "600" }}>
          {props.title}
        </Text>
      </If>
      <Card class="gap-0 overflow-hidden rounded-[18px] p-0">{props.children}</Card>
      <If when={props.footer}>
        <View class="px-4">{props.footer}</View>
      </If>
    </View>
  );
}

/** A row's value: plain, muted text on its right. */
function Value(props: { children: string; testID?: string }) {
  return (
    <FieldTitle testID={props.testID} class="min-w-0 truncate font-normal text-muted-foreground">
      {props.children}
    </FieldTitle>
  );
}

/** A row of a group, ruled off from the next: its name on the left, its control on the right. */
function Row(props: { label: string; children: JSX.Element }) {
  return (
    <Field
      orientation="horizontal"
      class="min-h-11 border-b border-border px-4 py-1.5 last:border-b-0"
    >
      <FieldLabel class="flex-none">{props.label}</FieldLabel>
      <View class="min-w-0 flex-1 flex-row items-center justify-end gap-2">{props.children}</View>
    </Field>
  );
}

/** A group's buttons, its last row. */
function Actions(props: { children: JSX.Element }) {
  return (
    <View class="flex-row flex-wrap items-center justify-between gap-2 px-4 py-3">
      {props.children}
    </View>
  );
}

/** `short`: what the select shows of it, when its list says more. */
type Option<T extends string> = { value: T; label: string; short?: string };

/**
 * One of a few choices: a row whose list opens over it (the Mac's Settings
 * window, phones), or a row each (`rows`: the web's dialog, which has the room).
 */
function Choice<T extends string>(props: {
  testID: string;
  label: string;
  rows?: boolean;
  options: () => Option<T>[];
  value: () => T;
  onChange: (v: T) => void;
}) {
  if (props.rows)
    return (
      <RadioGroup
        accessibilityLabel={props.label}
        value={props.value()}
        onChange={({ value }) => props.onChange(value as T)}
        class="gap-0"
      >
        <Each of={props.options()} key={(o) => o.value}>
          {(o) => (
            <RadioGroupItem
              value={o().value}
              testID={`${props.testID}-${o().value}`}
              class="min-h-11 items-center border-b border-border px-4 last:border-b-0"
            >
              {o().label}
            </RadioGroupItem>
          )}
        </Each>
      </RadioGroup>
    );
  return (
    <Row label={props.label}>
      <Select
        triggerTestID={props.testID}
        accessibilityLabel={props.label}
        items={props.options().map((o) => ({ value: o.value, title: o.label }))}
        value={props.value()}
        // Its list is wider than what it shows: over it, as the Mac's opens, it ran off the window.
        cover={false}
        align="end"
        onChange={({ value }) => value && props.onChange(value as T)}
        renderValue={(e) => (
          <Text class="truncate">
            {props.options().find((o) => o.value === e.value)?.short ?? e.title}
          </Text>
        )}
        class="min-w-0 shrink"
      />
    </Row>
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
function OpeningBookmarks(props: { rows?: boolean }) {
  return (
    <Group
      title="Opening bookmarks"
      footer={
        <FieldDescription>
          What a tap on a bookmark opens. Its menu has the others.
        </FieldDescription>
      }
    >
      <Choice
        testID="open-in"
        label="Open bookmarks in"
        rows={props.rows}
        options={openInOptions}
        value={() => prefs().openIn}
        onChange={setOpenIn}
      />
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

/**
 * Sites whose bookmarks open as the page itself, with no reader: the server
 * doesn't read them. A row each, with a button that takes it off, and a last
 * row that adds one.
 */
function OpenAsPages(props: { title?: string }) {
  const s = useSites();
  return (
    <Group
      title={props.title}
      footer={
        <If
          when={s.error()}
          else={
            <FieldDescription>
              Bookmarks from these sites open as the page itself. The server doesn't read them.
            </FieldDescription>
          }
        >
          <FieldError testID="sites-error">{s.error()}</FieldError>
        </If>
      }
    >
      <Each of={skipDomains()} key={(d) => d}>
        {(site) => (
          <Row label={site()}>
            <Button
              variant="ghost"
              size="sm"
              iconOnly
              testID={`sites-remove-${site()}`}
              accessibilityLabel={`Remove ${site()}`}
              disabled={s.busy()}
              onPress={() => s.remove(site())}
            >
              <Icon name="minus" size={14} />
            </Button>
          </Row>
        )}
      </Each>
      <View class="flex-row items-center gap-2 px-4 py-3">
        <Input
          testID="sites-new"
          accessibilityLabel="Add a site"
          value={s.draft()}
          invalid={!!s.error()}
          placeholder="example.com"
          autoCapitalize="none"
          autoCorrect={false}
          keyboardType="url"
          returnKeyType="done"
          submitBehavior="submit"
          onChange={({ value }) => {
            s.draft.set(value);
            s.error.set("");
          }}
          onSubmit={() => void s.add()}
          class="min-w-0 flex-1"
        />
        <Button
          variant="outline"
          testID="sites-add"
          disabled={s.busy() || !s.draft().trim()}
          onPress={() => void s.add()}
        >
          Add
        </Button>
      </View>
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
function DatesAndTimes(props: { rows?: boolean }) {
  return (
    <Group title="Dates and times">
      <Choice
        testID="time-format"
        label="Time format"
        rows={props.rows}
        options={timeOptions}
        value={timeFormat}
        onChange={setTimeFormat}
      />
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
  const here = platform.os === "macos" ? "this Mac" : "this device";
  const status = () => {
    const d = downloading();
    if (d) return `Downloading ${d.done} of ${d.total}…`;
    const n = keptCount();
    if (!n) return "No articles yet";
    return `${n} article${n === 1 ? "" : "s"}, ${megabytes(bytes())}`;
  };
  const remove = async () => {
    const n = keptCount();
    const { action } = await showAlert({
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
    if (action === "remove") await clearArticles();
  };
  const options = (): Option<KeepMode>[] =>
    keepModes.map((m) => ({ value: m.mode, label: m.label }));
  const set = (mode: KeepMode) => {
    setKeepMode(mode);
    void prefetchArticles(bookmarks());
  };
  const canDownload = () => !downloading() && !offline() && keepMode() !== "opened";
  const download = () => void prefetchArticles(bookmarks(), true);
  return { bytes, here, status, remove, options, set, canDownload, download };
}

function OfflineReading(props: { rows?: boolean }) {
  const o = useOffline();
  return (
    <Group
      title="Reading offline"
      footer={
        <FieldDescription>
          Articles you open are kept too, with their pictures, so they open without the server.
        </FieldDescription>
      }
    >
      <Choice
        testID="keep"
        label="Download ahead"
        rows={props.rows}
        options={o.options}
        value={keepMode}
        onChange={o.set}
      />
      <Row label={`On ${o.here}`}>
        <Value testID="offline-status">{o.status()}</Value>
      </Row>
      <Actions>
        <Button
          variant="outline"
          testID="offline-download"
          disabled={!o.canDownload()}
          onPress={o.download}
        >
          Download Now
        </Button>
        <Button
          variant="outline"
          testID="offline-remove"
          labelClass="text-destructive"
          disabled={!!downloading() || keptCount() === 0}
          onPress={() => void o.remove()}
        >
          Remove All…
        </Button>
      </Actions>
    </Group>
  );
}

// ---------------------------------------------------------------------------
// Phones: Settings as a sheet, with Done, and pages of its own.
// ---------------------------------------------------------------------------

type PhonePage = "main" | "sites" | "connection";

/**
 * A phone's Settings, in a sheet: the connection (the server, Sync Now, Sign
 * Out), how bookmarks open, the clock, reading offline and the app's version.
 * Changing the server or token, and the sites opened as pages, are pages of
 * the sheet's own.
 */
export function PhoneSettings(props: { onClose: () => void; onReconnect: () => void }) {
  const page = signal<PhonePage>("main");
  return (
    <View class="flex-1">
      {() => {
        switch (page()) {
          case "connection":
            return (
              <>
                <SheetHeader title="Connection" onBack={() => page.set("main")} />
                <Connect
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
                <Scroll
                  class="flex-1"
                  keyboardShouldPersistTaps="handled"
                  contentClass="px-4 pt-2 pb-10"
                >
                  <OpenAsPages />
                </Scroll>
              </>
            );
          default:
            return (
              <>
                <SheetHeader
                  title="Settings"
                  confirm={{ label: "Done", testID: "settings-done", onPress: props.onClose }}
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
  return (
    <Scroll class="flex-1" contentClass="gap-6 px-4 pt-2 pb-10">
      <Group title="Connection">
        <Row label="Server">
          <Value>{login().server.replace(/^https?:\/\//, "")}</Value>
        </Row>
        <Row label="Token">
          <Value>{login().token ? `${login().token.slice(0, 9)}…` : ""}</Value>
        </Row>
        <LibraryRows />
        <Actions>
          <Button
            variant="outline"
            testID="settings-change-connection"
            onPress={() => props.onPage("connection")}
          >
            Change Server or Token…
          </Button>
          <SyncButton />
          <SignOutButton onSignedOut={props.onSignedOut} />
        </Actions>
      </Group>
      <OpeningBookmarks />
      <Group title="Open as web pages">
        <Button
          variant="ghost"
          testID="settings-sites"
          onPress={() => props.onPage("sites")}
          class="w-full justify-between rounded-none px-4"
        >
          {skipDomains().length === 1 ? "1 site" : `${skipDomains().length} sites`}
          <Icon name="chevron" size={14} />
        </Button>
      </Group>
      <DatesAndTimes />
      <If when={onDisk}>
        <OfflineReading />
      </If>
      <Group>
        <Row label="Version">
          <Value>{appInfo().version ?? ""}</Value>
        </Row>
      </Group>
    </Scroll>
  );
}
