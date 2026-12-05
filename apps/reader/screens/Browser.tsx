import {
  cleanup,
  effect,
  Image,
  reduceMotion,
  safeAreaInsets,
  signal,
  Text,
  untracked,
  View,
  WebView,
  type WebViewRef,
} from "nsh";
import lockIcon from "../assets/icons/lock.svg";
import { BookmarkDropdown } from "../components/BookmarkMenu";
import {
  NativeGlassBar,
  nativeGlassBar,
  nativeScrollEdges,
  ScrollEdge,
} from "../components/native";
import {
  FOOT_H,
  footBottom,
  GlassButton,
  GlassGroup,
  GlassTint,
  Icon,
  IconButton,
  RoundGlassButton,
} from "../components/ui";
import {
  type BookmarkMenuOptions,
  nativeMenus,
  openInBrowser,
  showBookmarkMenu,
} from "../lib/actions";
import type { Bookmark } from "../lib/api";
import { glass } from "../lib/look";
import { bookmark as current } from "../lib/store";
import { contentLeft, nativeToolbar, useToolbar } from "../lib/toolbar";
import { isAppLinkRefusal } from "../lib/web";

/**
 * The room before the page's title that the window toolbar's back pill
 * takes (macOS), from the content's left edge, until the toolbar says where
 * it ends (its `mark`; measured on macOS 26, where AppKit gives the space
 * before it a slot of at least 36 points).
 */
const NAV_ROOM = 120;
/** The window toolbar's items at the trailing end (macOS): back, forward, stop; the compass; •••. */
const ACTIONS_ROOM = 220;

/**
 * Silences the page: its videos and sounds, and those of the frames it can
 * reach. nsh keeps a popped page's web view alive (lent to the image of the
 * screen that leaves) past the pop on the Mac, so a video went on playing
 * after Close.
 */
const PAUSE_MEDIA = `(() => {
  const quiet = (d) => {
    try {
      d.querySelectorAll("video, audio").forEach((m) => { m.pause(); m.muted = true; });
      d.querySelectorAll("iframe").forEach((f) => { try { if (f.contentDocument) quiet(f.contentDocument); } catch {} });
    } catch {}
  };
  quiet(document);
})(); true;`;

const host = (url: string) => {
  try {
    return new URL(url).host.replace(/^www\./, "");
  } catch {
    return url;
  }
};

const secure = (url: string) => url.startsWith("https:");

/**
 * A saved page's original, in a web view: back and forward through what you
 * follow from it, reload, a way out to the system's browser, and the
 * bookmark's menu. Desktops get a toolbar like the reader's, with a thin
 * line in the accent while the page loads; phones round buttons along the
 * bottom, under the system header.
 */
export function Browser(props: {
  url: string;
  onClose: () => void;
  wide: boolean;
  /** The bookmark the page is the original of: its menu is the •••. */
  bookmark?: Bookmark;
  /** The desktops: what the back pill returns to ("Library"). */
  backLabel?: string;
  /** Leading room for the window's controls when the sidebar is hidden. */
  toolbarInset?: number;
  /** The page's title changed (the phone's bar shows it). */
  onTitle?: (title: string) => void;
}) {
  const at = signal({
    url: props.url,
    title: "",
    loading: true,
    canGoBack: false,
    canGoForward: false,
  });
  const failed = signal<string | null>(null);
  const insets = safeAreaInsets();
  let web: WebViewRef | null = null;
  let quiet = false;
  /** Stops what the page plays: before it goes, however it goes. */
  const silence = () => {
    if (quiet) return;
    quiet = true;
    web?.injectJavaScript(PAUSE_MEDIA);
  };
  const leave = () => {
    silence();
    props.onClose();
  };
  // Back from the menu (⌘[) or the system pops the page without Close.
  cleanup(silence);

  effect(() => {
    const title = at().title;
    untracked(() => props.onTitle?.(title));
  });

  const b = () => (props.bookmark ? (current(props.bookmark.id) ?? props.bookmark) : null);
  /** The bookmark's menu; it's the original already. Deleting it closes the page. */
  const menuOptions = { omit: ["open-app"], onGone: leave } satisfies BookmarkMenuOptions;
  const more = (point?: { x: number; y: number }) => {
    const bm = b();
    if (bm) void showBookmarkMenu(bm, { ...menuOptions, at: point });
  };

  /**
   * How far the page has loaded, as a line under the toolbar (the desktops):
   * no web view says, so it creeps most of the way while the page loads and
   * fills when it's done. `null`: hidden.
   */
  const progress = signal<number | null>(null);
  let progressTimer: ReturnType<typeof setTimeout> | undefined;
  cleanup(() => clearTimeout(progressTimer));
  effect(() => {
    const loading = at().loading;
    untracked(() => {
      clearTimeout(progressTimer);
      if (loading) {
        progress.set(0.08);
        progressTimer = setTimeout(() => progress.set(0.8), 16);
      } else if (progress() !== null) {
        progress.set(1);
        progressTimer = setTimeout(() => progress.set(null), 260);
      }
    });
  });

  const reloadOrStop = () => {
    if (at().loading) web?.stopLoading();
    else {
      failed.set(null);
      web?.reload();
    }
  };

  const back = () => (
    <IconButton
      name="back"
      label="Back"
      testID="web-back"
      disabled={!at().canGoBack}
      onPress={() => web?.goBack()}
    />
  );
  const forward = () => (
    <IconButton
      name="forward"
      label="Forward"
      testID="web-forward"
      disabled={!at().canGoForward}
      onPress={() => web?.goForward()}
    />
  );
  const reload = () => (
    <IconButton
      name={at().loading ? "close" : "refresh"}
      label={at().loading ? "Stop loading" : "Reload"}
      testID="web-reload"
      onPress={reloadOrStop}
    />
  );

  const external = () => (
    <IconButton
      name="compass"
      label="Open in browser"
      testID="web-external"
      onPress={() => openInBrowser(at().url)}
    />
  );
  /** A press on the phone's native bar (`NativeGlassBar`), by its button's id. */
  const barTap = (id: string) => {
    if (id === "web-back") web?.goBack();
    else if (id === "web-forward") web?.goForward();
    else if (id === "web-reload") reloadOrStop();
    else if (id === "web-external") openInBrowser(at().url);
  };

  /** The Mac's window toolbar has the page's controls (`lib/toolbar.ts`). */
  const native = props.wide && nativeToolbar;
  /** Where the window toolbar's back pill ends, from the window's left edge, once it says. */
  const navEnd = signal<number | null>(null);
  /** The page's title starts after the pill, from the content's left edge. */
  const navRoom = () => {
    const end = navEnd();
    return end == null ? 16 + NAV_ROOM : Math.max(16, end - contentLeft() + 10);
  };
  if (native) {
    useToolbar(() => [
      { kind: "space", id: "lead", x: contentLeft() + 16 },
      {
        kind: "button",
        id: "close",
        symbol: "chevron.left",
        title: `‹ ${props.backLabel ?? "Library"}`,
        label: `Back to the ${(props.backLabel ?? "Library").toLowerCase()}`,
        onPress: leave,
      },
      { kind: "mark", id: "nav-end", onPlace: (_right, left) => navEnd.set(left) },
      { kind: "flex" },
      {
        kind: "button",
        id: "web-back",
        symbol: "chevron.left",
        label: "Back",
        disabled: !at().canGoBack,
        onPress: () => web?.goBack(),
      },
      {
        kind: "button",
        id: "web-forward",
        symbol: "chevron.right",
        label: "Forward",
        disabled: !at().canGoForward,
        onPress: () => web?.goForward(),
      },
      {
        kind: "button",
        id: "web-reload",
        symbol: at().loading ? "xmark" : "arrow.clockwise",
        label: at().loading ? "Stop loading" : "Reload",
        onPress: reloadOrStop,
      },
      { kind: "gap" },
      {
        kind: "button",
        id: "web-external",
        symbol: "safari",
        label: "Open in browser",
        onPress: () => openInBrowser(at().url),
      },
      ...(props.bookmark
        ? [
            { kind: "gap" as const },
            {
              kind: "button" as const,
              id: "web-more",
              symbol: "ellipsis",
              label: "More",
              onPress: (point: { x: number; y: number }) => more(point),
            },
          ]
        : []),
    ]);
  }

  return (
    <View class="flex-1 bg-paper">
      <If when={props.wide}>
        <View
          desktop={{ windowDrag: true }}
          class="flex-row items-center gap-2.5"
          style={{
            // With the window's toolbar, the controls are its items: the row
            // keeps the page's title, between them.
            height: native ? 52 : 60,
            paddingTop: native ? 0 : 8,
            paddingLeft: (props.toolbarInset ?? 0) + (native ? navRoom() : 16),
            paddingRight: native ? ACTIONS_ROOM : 16,
          }}
        >
          <If when={!native}>
            <View
              role="button"
              accessibilityLabel={`Back to the ${(props.backLabel ?? "Library").toLowerCase()}`}
              testID="web-close"
              onPress={leave}
              class="h-8 flex-row items-center gap-1 rounded-full pr-3.5 pl-2.5 active:opacity-60"
              style={{ ...glass(), borderCurve: "continuous" }}
            >
              <GlassTint />
              <Icon name="back" size={14} class="tint-ink" />
              <Text class="text-ink" style={{ fontSize: 13, fontWeight: "500" }}>
                {props.backLabel ?? "Library"}
              </Text>
            </View>
          </If>
          <View class="flex-1 px-1">
            <Text
              testID="web-title"
              class="truncate text-ink"
              style={{ fontSize: 13, fontWeight: "600" }}
            >
              {at().title || host(at().url)}
            </Text>
            <View class="flex-row items-center gap-1">
              <If when={secure(at().url)}>
                <Image
                  src={lockIcon}
                  class="tint-ink-faint"
                  accessibilityLabel="Secure"
                  style={{ width: 10, height: 10 }}
                />
              </If>
              <Text class="shrink truncate text-ink-faint" style={{ fontSize: 11.5 }}>
                {host(at().url)}
              </Text>
            </View>
          </View>
          <If when={!native}>
            <GlassGroup>
              {back()}
              {forward()}
              {reload()}
            </GlassGroup>
            <RoundGlassButton
              name="compass"
              label="Open in browser"
              testID="web-external"
              onPress={() => openInBrowser(at().url)}
            />
            <If when={b()}>
              {(bm) => (
                <GlassGroup round>
                  <If
                    when={nativeMenus}
                    else={
                      <BookmarkDropdown
                        b={bm()}
                        options={menuOptions}
                        trigger={<IconButton name="more" label="More" testID="web-more" />}
                      />
                    }
                  >
                    <IconButton
                      name="more"
                      label="More"
                      testID="web-more"
                      onPress={(e) => more(e?.pagePosition)}
                    />
                  </If>
                </GlassGroup>
              )}
            </If>
          </If>
        </View>
        {/* The page loading: a line in the accent under the toolbar. */}
        <View class="h-0.5" style={{ marginTop: -2 }}>
          <If when={progress() !== null}>
            <View
              testID="web-progress"
              class="h-0.5 w-full bg-stamp"
              style={{
                // Uncovered from the left as it loads.
                clipPath: `inset(0 ${100 - Math.round((progress() ?? 0) * 100)}% 0 0)`,
                opacity: progress() === 1 ? 0 : 1,
                transitionProperty: "clip-path, opacity",
                // The last stretch creeps (pages stall there), but once
                // loaded the bar fills and fades at once, not over the creep.
                transitionDuration: reduceMotion()
                  ? 0
                  : progress() === 1
                    ? 200
                    : (progress() ?? 0) >= 0.8
                      ? 4000
                      : 200,
                transitionTimingFunction: "ease-out",
              }}
            />
          </If>
        </View>
      </If>
      <View class="flex-1">
        <WebView
          src={props.url}
          testID="web"
          accessibilityLabel="Original page"
          class="flex-1"
          ref={(r) => {
            // Kept through unmount, for `silence`.
            if (r) web = r;
          }}
          desktop={{ allowsBackForwardNavigationGestures: true }}
          onNavigationStateChange={(e) => at.set(e)}
          onLoadStart={() => failed.set(null)}
          onError={(e) => {
            // A page sending the reader to its app (`zhihu://…`) stays put.
            if (isAppLinkRefusal(e)) return;
            failed.set(e.message || "The page didn't load.");
          }}
        />
        <If when={failed()}>
          {(message) => (
            <View class="absolute inset-0 items-center gap-2 px-8 pt-24 bg-paper">
              <Text class="text-center text-ink-soft" style={{ fontSize: 15, lineHeight: 21 }}>
                {`This page didn't load: ${message()}`}
              </Text>
              <View class="mt-2">
                <GlassButton
                  label="Open in browser"
                  prominent
                  onPress={() => openInBrowser(at().url)}
                />
              </View>
            </View>
          )}
        </If>
      </View>
      <If when={!props.wide}>
        {/* One capsule of glass along the foot of the page, as Safari's on
            iOS 26: back, forward, reload and the browser. It sits level with
            the search bar on the pages before it, and is as tall. */}
        <View
          class="absolute right-0 left-0 items-center"
          style={{ bottom: footBottom(insets().bottom), pointerEvents: "box-none" }}
        >
          {nativeScrollEdges && <ScrollEdge edge="bottom" />}
          <If
            when={nativeGlassBar}
            else={
              <View
                testID="web-bar"
                class="flex-row items-center gap-4 rounded-full px-3"
                style={{ ...glass(), borderCurve: "continuous", height: FOOT_H }}
              >
                <GlassTint />
                {back()}
                {forward()}
                {reload()}
                {external()}
              </View>
            }
          >
            {/* The system's glass: it answers the touch as Safari's bar does. */}
            <NativeGlassBar
              testID="web-bar"
              items={[
                {
                  id: "web-back",
                  symbol: "chevron.left",
                  label: "Back",
                  disabled: !at().canGoBack,
                },
                {
                  id: "web-forward",
                  symbol: "chevron.right",
                  label: "Forward",
                  disabled: !at().canGoForward,
                },
                {
                  id: "web-reload",
                  symbol: at().loading ? "xmark" : "arrow.clockwise",
                  label: at().loading ? "Stop loading" : "Reload",
                },
                { id: "web-external", symbol: "safari", label: "Open in browser" },
              ]}
              height={FOOT_H}
              onTap={(e) => barTap(e.id)}
            />
          </If>
        </View>
      </If>
    </View>
  );
}
