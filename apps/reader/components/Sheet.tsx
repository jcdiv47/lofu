import { type JSX, platform, safeArea, Text, View, windowSize } from "nsh";
import { Dialog as PageSheet, type SheetDetent } from "nsh/base";
import { Button, Sheet, SheetContent } from "nsh-ui";
import { fonts } from "../lib/look";
import { Icon } from "./ui";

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
  if (platform.os === "ios")
    return (
      <PageSheet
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
        class="flex-1 bg-background"
      >
        {props.children}
      </PageSheet>
    );
  return (
    <Sheet
      open={props.open}
      accessibilityLabel={props.label}
      closeOnSwipe
      onOpenChange={(e) => {
        if (!e.open) props.onClose();
      }}
      onClose={() => props.onGone?.()}
    >
      <SheetContent
        side="bottom"
        closeButton={false}
        testID={props.testID}
        class="gap-0 overflow-hidden rounded-t-[28px] p-0"
        style={{ height: windowSize().height - safeArea().top - 10 }}
      >
        {props.children}
      </SheetContent>
    </Sheet>
  );
}

/**
 * A sheet's header: Cancel (or a round Back) on the left, the title in the
 * serif in the middle, and what confirms on the right.
 */
export function SheetHeader(props: {
  title: string;
  onCancel?: () => void;
  onBack?: () => void;
  confirm?: {
    label: string;
    onPress: () => void;
    disabled?: boolean;
    busy?: boolean;
    testID?: string;
  };
}) {
  return (
    <View class="flex-row items-center px-4 pt-4 pb-2" style={{ minHeight: 64 }}>
      <View
        class="absolute right-0 left-0 items-center justify-center px-28"
        style={{ top: 16, height: 40 }}
      >
        <Text
          class="truncate text-foreground"
          style={{ fontFamily: fonts.serif, fontSize: 17, fontWeight: "600" }}
        >
          {props.title}
        </Text>
      </View>
      <If when={props.onBack}>
        <Button
          variant="outline"
          iconOnly
          testID="sheet-back"
          accessibilityLabel="Back"
          onPress={() => props.onBack?.()}
        >
          <Icon name="back" size={18} class="tint-primary" />
        </Button>
      </If>
      <If when={props.onCancel}>
        <Button variant="outline" testID="sheet-cancel" onPress={() => props.onCancel?.()}>
          Cancel
        </Button>
      </If>
      <View class="flex-1" />
      <If when={props.confirm}>
        {(c) => (
          <Button
            testID={c().testID}
            disabled={!!c().disabled}
            loading={!!c().busy}
            onPress={() => c().onPress()}
          >
            {c().label}
          </Button>
        )}
      </If>
    </View>
  );
}
