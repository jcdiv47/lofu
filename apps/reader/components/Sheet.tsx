import { type JSX, platform, safeArea, Text, View, windowSize } from "nsh";
import { Button, Dialog, type SheetDetent } from "nsh/base";
import { fonts, glass } from "../lib/look";
import { focusRing, GlassTint, Icon } from "./ui";

/**
 * A phone's form over the page it came from (Add, Edit, Settings): iOS's
 * own page sheet, which the user swipes down to cancel; elsewhere a panel
 * of paper rising from the bottom, over a dimmed page.
 */
export function PhoneSheet(props: {
  open: boolean;
  onClose: () => void;
  /** It has gone, its slide out over. */
  onGone?: () => void;
  /** iOS's grabber, with the heights it rests at (the full height without). */
  detents?: SheetDetent[];
  testID?: string;
  label: string;
  children: JSX.Element;
}) {
  const ios = platform.os === "ios";
  return (
    <Dialog
      open={props.open}
      testID={props.testID}
      accessibilityLabel={props.label}
      presentation="pageSheet"
      detents={props.detents}
      grabber={!!props.detents}
      onOpenChange={(e) => {
        if (!e.open) props.onClose();
      }}
      onClose={() => props.onGone?.()}
      backdropClass={ios ? undefined : "bg-black/30"}
      class={ios ? "flex-1 bg-paper" : "mt-auto w-full overflow-hidden rounded-t-[28px] bg-paper"}
      style={
        ios
          ? undefined
          : {
              borderCurve: "continuous",
              height: windowSize().height - safeArea().top - 10,
            }
      }
    >
      {props.children}
    </Dialog>
  );
}

/** A capsule of glass in a sheet's header: Cancel, Save, Done. */
function HeaderButton(props: {
  label: string;
  onPress: () => void;
  /** The action it confirms: the title bold. */
  strong?: boolean;
  /** Done: the capsule tinted with the stamp. */
  tinted?: boolean;
  disabled?: boolean;
  busy?: boolean;
  testID?: string;
}) {
  return (
    <Button
      testID={props.testID}
      accessibilityLabel={props.label}
      busy={props.busy}
      disabled={props.disabled}
      onPress={props.onPress}
      class={`h-11 items-center justify-center rounded-full px-4 active:opacity-60 ${focusRing} ${
        props.tinted ? "bg-stamp-soft" : ""
      }`}
      style={
        props.tinted ? { borderCurve: "continuous" } : { ...glass(), borderCurve: "continuous" }
      }
    >
      <If when={!props.tinted}>
        <GlassTint />
      </If>
      <Text
        class={props.disabled ? "text-ink-faint" : "text-stamp"}
        style={{ fontSize: 17, fontWeight: props.strong ? "600" : "400" }}
      >
        {props.label}
      </Text>
    </Button>
  );
}

/**
 * A sheet's header: Cancel (or a round Back) on the left, the title in the
 * serif in the middle, and what confirms on the right.
 */
export function SheetHeader(props: {
  title: string;
  onCancel?: () => void;
  cancelLabel?: string;
  onBack?: () => void;
  confirm?: {
    label: string;
    onPress: () => void;
    disabled?: boolean;
    busy?: boolean;
    testID?: string;
    /** Done: tinted rather than glass. */
    tinted?: boolean;
  };
}) {
  return (
    <View class="flex-row items-center px-4 pt-4 pb-2" style={{ minHeight: 64 }}>
      <View class="absolute right-0 left-0 items-center px-28" style={{ top: 16, height: 44 }}>
        <View class="h-11 justify-center">
          <Text
            class="truncate text-ink"
            style={{ fontFamily: fonts.serif, fontSize: 17, fontWeight: "600" }}
          >
            {props.title}
          </Text>
        </View>
      </View>
      <If when={props.onBack}>
        <Button
          testID="sheet-back"
          accessibilityLabel="Back"
          onPress={() => props.onBack?.()}
          class={`h-11 w-11 items-center justify-center rounded-full active:opacity-60 ${focusRing}`}
          style={{ ...glass(), borderCurve: "continuous" }}
        >
          <GlassTint />
          <Icon name="back" size={18} class="tint-stamp" />
        </Button>
      </If>
      <If when={props.onCancel}>
        <HeaderButton
          label={props.cancelLabel ?? "Cancel"}
          testID="sheet-cancel"
          onPress={() => props.onCancel?.()}
        />
      </If>
      <View class="flex-1" />
      <If when={props.confirm}>
        {(c) => (
          <HeaderButton
            label={c().label}
            testID={c().testID}
            strong
            tinted={c().tinted}
            disabled={c().disabled}
            busy={c().busy}
            onPress={c().onPress}
          />
        )}
      </If>
    </View>
  );
}
