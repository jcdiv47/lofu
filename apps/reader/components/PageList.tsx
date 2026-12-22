import { type JSX, List, platform, View } from "nsh";

/**
 * Rows of one height in a page that scrolls (inside a `Scroll`), of which
 * only those near the view are made: a library's hundreds of tags cost what
 * the few on screen do. Cells are recycled, so a row reads its item where it
 * uses it. Android makes them all: its lists laid out in a scroll view around
 * them left rows out (nsh 0.5.0, as the moodboard's columns).
 */
export function PageList<T>(props: {
  each: T[];
  id: (item: T) => string;
  /** A row's height. */
  size: number;
  /** The room between rows. */
  gap?: number;
  children: (item: () => T, index: () => number) => JSX.Element;
}) {
  if (platform.os === "android")
    return (
      <View style={{ rowGap: props.gap ?? 0 }}>
        <Each of={props.each} key={props.id}>
          {props.children}
        </Each>
      </View>
    );
  return (
    <List
      viewport="parent"
      each={props.each}
      keyExtractor={props.id}
      estimatedItemSize={props.size}
      contentStyle={{ rowGap: props.gap ?? 0 }}
    >
      {props.children}
    </List>
  );
}
