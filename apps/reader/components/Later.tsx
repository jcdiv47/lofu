import { type JSX, signal } from "nsh";

type Component<P> = (props: P) => JSX.Element;

/**
 * A screen whose code comes in a chunk of its own: `load` is called once,
 * for the first to show or by `preload`. The web's first frame doesn't wait
 * for it, nor for the parts of nsh's runtime only it uses.
 */
export function later<P extends object>(load: () => Promise<Component<P>>) {
  const loaded = signal<{ Screen: Component<P> } | null>(null);
  let asked = false;
  const preload = () => {
    if (asked) return;
    asked = true;
    load().then(
      (Screen) => loaded.set({ Screen }),
      () => {
        // Offline, say: asked again the next time it's shown.
        asked = false;
      },
    );
  };
  const Later: Component<P> = (props) => {
    preload();
    return (
      <If when={loaded()}>
        {(m) => {
          const { Screen } = m();
          return <Screen {...props} />;
        }}
      </If>
    );
  };
  return { Later, preload };
}
